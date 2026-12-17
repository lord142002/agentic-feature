import Foundation

enum LocalDevServer {
    static let port = 4173
    static let maxHTMLBytes = 48 * 1024
    static let lifetime = 600

    struct Page: Equatable {
        let id: UUID
        let revision: String
        let html: String
    }

    struct Input {
        let id = UUID()
        let revision: String
        let payload: Data

        init(snapshot: WorkspaceExecutionSnapshot) throws {
            guard let manifest = snapshot.files.first(where: { $0.path == "package.json" }),
                  let package = try? JSONDecoder().decode(Manifest.self, from: manifest.bytes),
                  let script = package.scripts["dev"], !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Issue.missingScript
            }
            revision = snapshot.revisionLabel
            payload = try JSONEncoder().encode(snapshot.files.map {
                SourceFile(path: $0.path, bytes: $0.bytes)
            })
        }
    }

    enum Issue: LocalizedError {
        case missingScript

        var errorDescription: String? {
            "Add a dev script to the root package.json. The server needs to serve HTML on port \(LocalDevServer.port)."
        }
    }

    private struct Manifest: Decodable {
        let scripts: [String: String]
    }

    private struct SourceFile: Encodable {
        let path: String
        let bytes: Data
    }

    // The wrapper owns stdout framing. The project command gets pipes and
    // receives only the staged workspace and the container's own loopback.
    static let program = #"""
    import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
    import { dirname, join } from 'node:path';
    import { spawn } from 'node:child_process';
    import { setTimeout as wait } from 'node:timers/promises';
    import { StringDecoder } from 'node:string_decoder';

    const emit = (key, value) => process.stdout.write(JSON.stringify({ [key]: value }) + '\n');
    const port = process.env.PORT;
    const root = join(process.cwd(), 'workspace');
    const files = JSON.parse(readFileSync(0, 'utf8'));
    for (const { path, bytes } of files) {
      if (path.split('/').some(part => !part || part === '.' || part === '..')) throw Error('Invalid path');
      const target = join(root, path);
      mkdirSync(dirname(target), { recursive: true });
      writeFileSync(target, Buffer.from(bytes, 'base64'), { flag: 'wx' });
    }
    const child = spawn('npm', ['--ignore-scripts', 'run', 'dev'], { cwd: root, stdio: ['ignore', 'pipe', 'pipe'] });
    for (const stream of [child.stdout, child.stderr]) {
      const decoder = new StringDecoder('utf8');
      stream.on('data', bytes => {
        const string = decoder.write(bytes);
        for (let i = 0; i < string.length; i += 1024) emit('log', string.slice(i, i + 1024));
      });
      stream.on('end', () => { const tail = decoder.end(); if (tail) emit('log', tail); });
    }
    let exited = false;
    const completion = new Promise(resolve => {
      child.once('close', code => { exited = true; resolve(code ?? 1); });
      child.once('error', error => { exited = true; emit('log', error.message); resolve(1); });
    });
    const deadline = Date.now() + 20000;
    let ready = false;
    while (!exited && Date.now() < deadline) {
      try {
        const response = await fetch('http://127.0.0.1:' + port + '/', {
          redirect: 'error', signal: AbortSignal.timeout(1200),
        });
        const mime = response.headers.get('content-type')?.split(';')[0].trim().toLowerCase();
        if (!response.ok || mime !== 'text/html' || !response.body) {
          await response.body?.cancel();
          throw Error('Expected a successful HTML response');
        }
        const chunks = [];
        let size = 0;
        for await (const chunk of response.body) {
          size += chunk.byteLength;
          if (size > 49152) throw Error('Preview is larger than 48 KB');
          chunks.push(chunk);
        }
        const html = new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(chunks));
        if (!html.trim()) throw Error('Empty HTML');
        if (!exited) {
          emit('html', Buffer.from(html).toString('base64'));
          ready = true;
        }
        break;
      } catch {
        await wait(250);
      }
    }
    if (!ready) {
      emit('log', '\nNo HTML response from / on port ' + port + ' within the startup window.\n');
      child.kill();
      process.exitCode = 1;
      // Exiting the container also reaps any descendants of npm.
      setTimeout(() => process.exit(1), 500).unref();
    }
    const code = await completion;
    process.exitCode = ready ? code : 1;
    """#
}

/// Keeps the ready response separate from the bounded, untrusted terminal text.
final class DevServerOutput: @unchecked Sendable {
    struct Update: Equatable {
        let log: String
        let page: LocalDevServer.Page?
    }

    private struct Frame: Decodable {
        let log: String?
        let html: Data?
    }

    private let lock = NSLock()
    private let id: UUID
    private let revision: String
    private var line = Data()
    private var discardingLine = false
    private var log = Data()
    private var truncated = false
    private var page: LocalDevServer.Page?

    init(input: LocalDevServer.Input) {
        id = input.id
        revision = input.revision
    }

    func append(_ bytes: Data) {
        lock.withLock {
            var remainder = bytes[...]
            while let newline = remainder.firstIndex(of: 10) {
                appendLineFragment(remainder[..<newline])
                if !discardingLine { consumeLine() }
                line.removeAll(keepingCapacity: true)
                discardingLine = false
                remainder = remainder[remainder.index(after: newline)...]
            }
            appendLineFragment(remainder)
        }
    }

    func snapshot() -> Update {
        lock.withLock {
            Update(log: LocalJavaScriptRuntime.displayOutput(log, truncated: truncated), page: page)
        }
    }

    private func appendLineFragment(_ bytes: Data.SubSequence) {
        guard !discardingLine else { return }
        guard line.count + bytes.count <= 72 * 1024 else {
            discardingLine = true
            line.removeAll()
            return
        }
        line.append(bytes)
    }

    private func consumeLine() {
        guard let frame = try? JSONDecoder().decode(Frame.self, from: line) else { return }
        if let text = frame.log {
            let available = 32 * 1024 - log.count
            log.append(contentsOf: text.utf8.prefix(available))
            truncated = truncated || text.utf8.count > available
        } else if page == nil, let bytes = frame.html, bytes.count <= LocalDevServer.maxHTMLBytes,
                  let html = String(data: bytes, encoding: .utf8), !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            page = .init(id: id, revision: revision, html: html)
        }
    }
}

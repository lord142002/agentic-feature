import Foundation

struct LocalTypeScriptPage: Equatable {
    let id: UUID
    let revision: String
    let html: String

    enum Issue: LocalizedError {
        case unsupported
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .unsupported: return "Choose a standalone page.ts or page.mts file."
            case .invalidResponse: return "Render did not return an HTML page. Export a render() function that returns HTML under 16 KB."
            }
        }
    }

    struct Request {
        let source: Data
        let revision: String
        let id = UUID()

        init(snapshot: WorkspaceExecutionSnapshot) throws {
            guard snapshot.files.count == 1, let file = snapshot.files.first,
                  ["page.ts", "page.mts"].contains((file.path as NSString).lastPathComponent) else {
                throw Issue.unsupported
            }
            source = file.bytes
            revision = snapshot.revisionLabel
        }

        private var marker: String { "BIBBLES_PAGE_" + id.uuidString + ":" }

        var program: Data {
            Data("""
            import { stripTypeScriptTypes } from 'node:module';
            import { createServer } from 'node:http';
            import { once } from 'node:events';

            const source = Buffer.from('\(source.base64EncodedString())', 'base64').toString('utf8');
            const moduleURL = 'data:text/javascript;base64,' + Buffer.from(stripTypeScriptTypes(source)).toString('base64');
            const page = await import(moduleURL);
            if (typeof page.render !== 'function') throw new Error('Export a render() function.');
            const server = createServer(async (_request, response) => {
              try {
                const html = await page.render();
                if (typeof html !== 'string' || Buffer.byteLength(html) > 16384) {
                  throw new Error('Render must return HTML under 16 KB.');
                }
                response.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
                response.end(html);
              } catch (error) {
                console.error(String(error));
                response.writeHead(500).end();
              }
            });
            const listening = once(server, 'listening');
            server.listen(0, '127.0.0.1');
            await listening;
            try {
              const response = await fetch('http://127.0.0.1:' + server.address().port, { redirect: 'error' });
              if (!response.ok) throw new Error('Local renderer returned HTTP ' + response.status);
              const html = Buffer.from(await response.arrayBuffer());
              process.stdout.write('\\n\(marker)' + html.toString('base64') + '\\n');
            } finally {
              server.close();
              server.closeAllConnections();
            }
            """.utf8)
        }

        func parse(_ result: LocalJavaScriptRuntime.Result) throws -> (LocalTypeScriptPage, String) {
            let lines = result.output.split(separator: "\n", omittingEmptySubsequences: false)
            let frames = lines.filter { $0.hasPrefix(marker) }
            guard result.ending == .exited(0), frames.count == 1,
                  let frame = frames.first, let bytes = Data(base64Encoded: String(frame.dropFirst(marker.count))),
                  bytes.count <= 16 * 1024, let html = String(data: bytes, encoding: .utf8),
                  !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Issue.invalidResponse
            }
            let logs = lines.filter { !$0.hasPrefix(marker) }.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (LocalTypeScriptPage(id: id, revision: revision, html: html), logs)
        }

        func sanitizedLogs(_ output: String) -> String {
            output.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.hasPrefix(marker) }.joined(separator: "\n")
        }
    }
}

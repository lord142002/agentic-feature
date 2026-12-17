import SwiftUI
import WebKit

struct LocalCodingPreviewSource: Equatable {
    static let scheme = "bibbles-preview"
    private static let host = "project"
    let project: LocalCodingProject
    let entry: LocalCodingProject.File
    let drafts: [LocalCodingProject.File: String]
    let refresh: UUID
    var renderedPage: LocalTypeScriptPage? = nil
    var serverPage: LocalDevServer.Page? = nil
    var site: WorkspaceExecutionSnapshot? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry == rhs.entry && lhs.drafts == rhs.drafts && lhs.refresh == rhs.refresh
            && lhs.renderedPage?.id == rhs.renderedPage?.id && lhs.serverPage?.id == rhs.serverPage?.id
            && lhs.site?.revision == rhs.site?.revision
    }

    var url: URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.host
        components.path = "/" + entry.relativePath
        return components.url
    }

    func response(for request: URLRequest) throws -> (mimeType: String, data: Data) {
        guard request.httpMethod == "GET", let url = request.url,
              url.scheme == Self.scheme, url.host == Self.host, url.port == nil,
              url.user == nil, url.password == nil else {
            throw URLError(.fileDoesNotExist)
        }
        if let site {
            guard let file = site.files.first(where: { "/" + $0.path == url.path }) else {
                throw URLError(.fileDoesNotExist)
            }
            switch (file.path as NSString).pathExtension.lowercased() {
            case "html": return Self.pageResponse(html: String(decoding: file.bytes, as: UTF8.self))
            case "css": return ("text/css", file.bytes)
            default: throw URLError(.noPermissionsToReadFile)
            }
        }
        guard let file = project.files.first(where: { "/" + $0.relativePath == url.path }) else {
            throw URLError(.fileDoesNotExist)
        }
        if let html = serverPage?.html ?? renderedPage?.html {
            guard file == entry else { throw URLError(.noPermissionsToReadFile) }
            return Self.pageResponse(html: html)
        }
        let isEntry = file == entry && file.isHTML
        guard isEntry || file.isStyleSheet else { throw URLError(.noPermissionsToReadFile) }

        // Revalidate discovery before serving even when the editor holds a draft.
        try project.validate(file)
        let source = try drafts[file] ?? project.open(file).text
        guard source.utf8.count <= LocalCodingProject.maxFileBytes else { throw URLError(.dataLengthExceedsMaximum) }
        if isEntry { return Self.pageResponse(html: source) }
        return ("text/css", Data(source.utf8))
    }

    func allowsSiteNavigation(_ url: URL) -> Bool {
        site != nil && (try? response(for: URLRequest(url: url)).mimeType) == "text/html"
    }

    private static func pageResponse(html: String) -> (String, Data) {
        let policy = """
        <!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline' bibbles-preview:; base-uri 'none'; form-action 'none'">
        """
        return ("text/html", Data((policy + html).utf8))
    }
}

struct LocalCodingPreview: NSViewRepresentable {
    let source: LocalCodingPreviewSource
    let onFailure: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        context.coordinator.makeWebView()
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onFailure = onFailure
        context.coordinator.update(source, on: view)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.reload?.cancel()
        view.stopLoading()
        view.navigationDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let loader = SchemeLoader()
        var onFailure: ((String?) -> Void)?
        var reload: Task<Void, Never>?
        private var requested: LocalCodingPreviewSource?
        private var rulesInstalled = false
        private var rulesFailed = false
        private var allowedNavigation: URL?
        private var displayedSource: LocalCodingPreviewSource?

        func makeWebView() -> WKWebView {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.defaultWebpagePreferences.allowsContentJavaScript = false
            configuration.setURLSchemeHandler(loader, forURLScheme: LocalCodingPreviewSource.scheme)
            let view = WKWebView(frame: .zero, configuration: configuration)
            view.navigationDelegate = self
            view.setAccessibilityLabel("Local HTML preview")
            installRules(on: view)
            return view
        }

        private func installRules(on view: WKWebView) {
            // CSP restricts the document. This separate rule list also blocks
            // external loads initiated by markup before it is fully parsed.
            let rules = #"""
            [
              {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
              {"trigger":{"url-filter":"^bibbles-preview://project/"},"action":{"type":"ignore-previous-rules"}}
            ]
            """#
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "bibbles-static-preview-v1", encodedContentRuleList: rules
            ) { [weak self, weak view] list, _ in
                Task { @MainActor in
                    guard let self, let view else { return }
                    guard let list else {
                        self.rulesFailed = true
                        self.onFailure?("Couldn’t set up the preview’s network restrictions.")
                        return
                    }
                    view.configuration.userContentController.add(list)
                    self.rulesInstalled = true
                    self.schedule(on: view)
                }
            }
        }

        func update(_ source: LocalCodingPreviewSource, on view: WKWebView) {
            guard requested != source else { return }
            requested = source
            if rulesFailed { return }
            schedule(on: view)
        }

        private func schedule(on view: WKWebView) {
            reload?.cancel()
            guard rulesInstalled, let source = requested, let entryURL = source.url else { return }
            reload = Task { [weak self, weak view] in
                if source.site == nil {
                    do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                }
                guard !Task.isCancelled else { return }
                guard let self, let view else { return }
                let url: URL
                if self.displayedSource?.entry == source.entry,
                   let current = view.url, source.allowsSiteNavigation(current) {
                    url = current
                } else {
                    url = entryURL
                }
                view.stopLoading()
                self.loader.replace(with: source)
                self.displayedSource = source
                self.allowedNavigation = url
                self.onFailure?(nil)
                view.load(URLRequest(url: url))
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard action.targetFrame?.isMainFrame == true, let url = action.request.url else {
                decisionHandler(.cancel)
                return
            }
            if url == allowedNavigation {
                allowedNavigation = nil
                decisionHandler(.allow)
            } else if action.navigationType == .linkActivated, action.request.httpMethod == "GET",
                      displayedSource?.allowsSiteNavigation(url) == true {
                loader.resetLimits()
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        private func report(_ error: Error) {
            guard (error as NSError).code != NSURLErrorCancelled else { return }
            onFailure?("Couldn’t load this HTML file.")
        }
    }

    final class SchemeLoader: NSObject, WKURLSchemeHandler {
        private var source: LocalCodingPreviewSource?
        private var requests = 0
        private var totalBytes = 0

        func replace(with source: LocalCodingPreviewSource) {
            self.source = source
            resetLimits()
        }

        func resetLimits() {
            requests = 0
            totalBytes = 0
        }

        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            do {
                guard requests < 32, let source, let url = task.request.url else {
                    throw URLError(.resourceUnavailable)
                }
                requests += 1
                let content = try source.response(for: task.request)
                totalBytes += content.data.count
                guard totalBytes <= 2 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
                task.didReceive(URLResponse(url: url, mimeType: content.mimeType,
                                            expectedContentLength: content.data.count, textEncodingName: "utf-8"))
                task.didReceive(content.data)
                task.didFinish()
            } catch {
                task.didFailWithError(error)
            }
        }

        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
            // Each bounded response is delivered synchronously.
        }
    }
}

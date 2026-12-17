import Foundation
import WebKit
import XCTest
@testable import BibblesApp

final class LocalCodingPreviewTests: XCTestCase {
    func testPreviewUsesDraftsForEntryAndLinkedStyles() throws {
        try withProject { project in
            var buffers = LocalCodingBuffers(project: project)
            let entry = try XCTUnwrap(project.files.first { $0.relativePath == "pages/index.html" })
            let stylesheet = try XCTUnwrap(project.files.first { $0.relativePath == "theme.css" })
            try buffers.select(entry)
            buffers.edit("<link rel=\"stylesheet\" href=\"../theme.css\"><h1>Draft</h1>", in: entry)
            try buffers.select(stylesheet)
            buffers.edit("h1 { color: purple; }", in: stylesheet)

            let preview = buffers.preview(entry: entry, refresh: UUID())
            let pageURL = try XCTUnwrap(preview.url)
            let cssURL = try XCTUnwrap(URL(string: "../theme.css", relativeTo: pageURL)?.absoluteURL)
            let html = try preview.response(for: URLRequest(url: pageURL))
            let page = String(decoding: html.data, as: UTF8.self)
            XCTAssertEqual(html.mimeType, "text/html")
            XCTAssertTrue(page.contains("default-src 'none'"))
            XCTAssertTrue(page.hasSuffix("<h1>Draft</h1>"))
            let css = try preview.response(for: URLRequest(url: cssURL))
            XCTAssertEqual(css.mimeType, "text/css")
            XCTAssertEqual(String(decoding: css.data, as: UTF8.self), "h1 { color: purple; }")
        }
    }

    func testSchemeRejectsNonPreviewFilesOriginsAndMethods() throws {
        try withProject { project in
            let entry = try XCTUnwrap(project.files.first { $0.relativePath == "pages/index.html" })
            let preview = LocalCodingBuffers(project: project).preview(entry: entry, refresh: UUID())
            let url = try XCTUnwrap(preview.url)
            for location in ["bibbles-preview://other/theme.css", "https://project/theme.css",
                             "bibbles-preview://project/logic.js", "bibbles-preview://project/other.html",
                             "bibbles-preview://project/.hidden.css", "bibbles-preview://project/%2e%2e/outside.css"] {
                XCTAssertThrowsError(try preview.response(for: URLRequest(url: XCTUnwrap(URL(string: location)))))
            }
            var post = URLRequest(url: url)
            post.httpMethod = "POST"
            XCTAssertThrowsError(try preview.response(for: post))
        }
    }

    func testLiveSiteRefreshesLinkedPageAndStyleTogether() throws {
        try withProject { project in
            let entry = try XCTUnwrap(project.files.first { $0.relativePath == "pages/index.html" })
            let other = try XCTUnwrap(project.files.first { $0.relativePath == "other.html" })
            let stylesheet = try XCTUnwrap(project.files.first { $0.relativePath == "theme.css" })
            var buffers = LocalCodingBuffers(project: project)
            var initial = buffers.preview(entry: entry, refresh: UUID())
            initial.site = try buffers.sitePreviewSnapshot()

            let entryURL = try XCTUnwrap(initial.url)
            let otherURL = try XCTUnwrap(URL(string: "../other.html", relativeTo: entryURL)?.absoluteURL)
            let styleURL = try XCTUnwrap(URL(string: "../theme.css", relativeTo: entryURL)?.absoluteURL)
            let scriptURL = try XCTUnwrap(URL(string: "../logic.js", relativeTo: entryURL)?.absoluteURL)
            XCTAssertTrue(initial.allowsSiteNavigation(otherURL))
            XCTAssertFalse(initial.allowsSiteNavigation(styleURL))
            XCTAssertThrowsError(try initial.response(for: URLRequest(url: scriptURL)))

            try buffers.select(other)
            buffers.edit("<p>About this draft</p>", in: other)
            try buffers.select(stylesheet)
            buffers.edit("body { color: purple; }", in: stylesheet)
            var updated = initial
            updated.site = try buffers.sitePreviewSnapshot()
            XCTAssertNotEqual(initial.site?.revision, updated.site?.revision)
            let otherRequest = URLRequest(url: otherURL)
            let css = try updated.response(for: URLRequest(url: styleURL)).data
            XCTAssertTrue(String(decoding: try initial.response(for: otherRequest).data, as: UTF8.self).hasSuffix("<p>Other</p>"))
            XCTAssertTrue(String(decoding: try updated.response(for: otherRequest).data, as: UTF8.self).hasSuffix("<p>About this draft</p>"))
            XCTAssertEqual(String(decoding: css, as: UTF8.self), "body { color: purple; }")
        }
    }

    @MainActor
    func testWebKitRendersLinkedStylesWithoutRunningPageScripts() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        try """
        <link rel="stylesheet" href="theme.css">
        <h1 id="heading">Preview content</h1>
        <script>document.getElementById("heading").textContent = "Script ran"</script>
        """.write(to: parent.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try "h1 { color: rgb(11, 22, 33); }"
            .write(to: parent.appendingPathComponent("theme.css"), atomically: true, encoding: .utf8)
        let project = try LocalCodingProject(folder: parent)
        let entry = try XCTUnwrap(project.files.first(where: \.isHTML))
        let coordinator = LocalCodingPreview.Coordinator()
        let webView = coordinator.makeWebView()
        defer { LocalCodingPreview.dismantleNSView(webView, coordinator: coordinator) }
        var issue: String?
        coordinator.onFailure = { issue = $0 }
        coordinator.update(LocalCodingBuffers(project: project).preview(entry: entry, refresh: UUID()), on: webView)
        let end = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < end, issue == nil {
            if let result = try? await webView.evaluateJavaScript("""
                (() => {
                    const heading = document.getElementById("heading");
                    return heading && document.readyState === "complete"
                        ? heading.textContent + "|" + getComputedStyle(heading).color
                        : "";
                })()
                """) as? String, !result.isEmpty {
                XCTAssertEqual(result, "Preview content|rgb(11, 22, 33)")
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail(issue ?? "Timed out waiting for the WebKit preview.")
    }

    private func withProject(_ test: (LocalCodingProject) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("pages"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ["pages/index.html": "<h1>Saved</h1>", "theme.css": "body {}",
                     "logic.js": "0", "other.html": "<p>Other</p>", ".hidden.css": "body {}"]
        for (name, content) in files {
            try content.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try test(LocalCodingProject(folder: root))
    }
}

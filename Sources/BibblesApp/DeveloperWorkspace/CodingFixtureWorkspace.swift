import AppKit
import SwiftUI

@MainActor
final class CodingFixtureWorkspace: NSObject, ObservableObject, NSWindowDelegate {
    static var isEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains("--coding-workspace-demo")
    }

    static var isLocalOnly: Bool {
        isEnabled && ProcessInfo.processInfo.arguments.contains("--coding-local-only")
    }

    @Published private(set) var document: CodingFixtureDocument?
    @Published private(set) var localBuffers: LocalCodingBuffers?
    @Published private(set) var showsLocalProject = false
    @Published private(set) var isOpeningProject = false
    @Published private(set) var projectStatus = ""
    @Published private(set) var renderedPage: LocalTypeScriptPage?
    @Published private(set) var serverPage: LocalDevServer.Page?
    @Published private(set) var devServerNeedsRestart = false
    @Published private(set) var isRestartingDevServer = false
    @Published private(set) var previewEntry: LocalCodingProject.File?
    @Published private(set) var previewRefresh = UUID()
    @Published var previewError: String?
    @Published private(set) var runLabel = ""
    @Published private(set) var runStatus = ""
    @Published private(set) var runOutput = ""
    @Published private(set) var isRunningLocalFile = false
    @Published private(set) var sitePreview: SitePreview?

    private var localRun: Task<Void, Never>?
    private var siteRefresh: Task<Void, Never>?
    private var devServerActive = false
    private var serverRun: Task<LocalJavaScriptRuntime.Result, Error>?
    typealias ServerRunner = @Sendable (LocalDevServer.Input, AsyncStream<DevServerOutput.Update>.Continuation) async throws -> LocalJavaScriptRuntime.Result
    private let runServerProcess: ServerRunner

    init(runServerProcess: @escaping ServerRunner = { input, updates in
        try await LocalJavaScriptRuntime.runDevServer(input, updates: updates)
    }) {
        self.runServerProcess = runServerProcess
        super.init()
    }

    struct SitePreview {
        var snapshot: WorkspaceExecutionSnapshot?
        var issue: String?
        var updating = true

        var status: String {
            if let issue {
                return snapshot == nil ? issue : "Showing previous revision. " + issue
            }
            if updating { return snapshot == nil ? "Preparing HTML and CSS…" : "Updating preview…" }
            return "Watching editor changes."
        }
    }

    @Published private var task = DeveloperTaskController<CodingFixtureDocument.Patch>()
    var proposal: CodingFixtureDocument.Patch? { task.proposal }
    var isRunning: Bool { task.isRunning }
    var isPrivate: Bool { task.isPrivate }
    @Published private(set) var status = ""
    @Published private var requests = CodingRequestHistory()
    @Published private var localRequestUpdate: String?

    var requestScope: CodingRequestHistory.Scope {
        if showsLocalProject {
            if let buffers = localBuffers, !isOpeningProject { return .project(buffers.project.root) }
            return .noProject
        }
        return document == nil ? .noProject : .sample
    }

    var requestContext: String {
        switch requestScope {
        case .noProject: return "No project open"
        case .sample: return "Fieldnote Sample"
        case .project: return localBuffers?.project.root.lastPathComponent ?? "Local project"
        }
    }

    var requestButtonLabel: String { requestScope == .sample ? "Ask Model" : "Save Request" }

    var requestHint: String {
        switch requestScope {
        case .noProject: return "Open a project folder or the Fieldnote sample to start."
        case .sample where Self.isLocalOnly: return "Cloud requests are unavailable in this local preview."
        case .sample: return "Sends this request and the original sample to Bibbles. Uses one Deep Task."
        case .project: return "Local requests are saved for this session."
        }
    }

    var canSubmitCodingRequest: Bool {
        !isRunning && !isPrivate && !(Self.isLocalOnly && requestScope == .sample)
            && requests.preparedRequest(in: requestScope) != nil
    }

    var currentRequests: [CodingRequestHistory.Entry] { requests.requests(in: requestScope) }

    var latestCodingUpdate: String? {
        switch requestScope {
        case .noProject: return nil
        case .sample: return status.isEmpty ? nil : status
        case .project: return localRequestUpdate
        }
    }

    func requestDraft(in scope: CodingRequestHistory.Scope) -> String { requests.draft(in: scope) }

    func setRequestDraft(_ value: String, in scope: CodingRequestHistory.Scope) {
        guard scope == requestScope else { return }
        requests.setDraft(value, in: scope)
    }

    func submitCodingRequest() {
        let scope = requestScope
        guard canSubmitCodingRequest, let request = requests.preparedRequest(in: scope) else { return }
        if scope == .sample {
            prepareProposal(useModel: true, requestedGoal: request)
        } else {
            localRequestUpdate = "Request saved for this project."
        }
        requests.record(request, in: scope)
    }

    private var pending: Task<Void, Never>?
    private var window: NSWindow?
    private var notchPanel: CodingNotchPanel?

    var isNotchComposerVisible: Bool { notchPanel?.isVisible == true }
    var isNotchComposerKey: Bool { notchPanel?.isKeyWindow == true }

    func showNotchComposer(anchor: CGRect) {
        guard !isNotchComposerVisible else { return }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) })
                ?? NSScreen.main else { return }
        let panel = CodingNotchPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 232),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.hasShadow = true
        panel.level = NotchGeometry.overlayLevel
        panel.collectionBehavior = NotchGeometry.everySpace
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentView = NotchHostingView(rootView: CodingNotchComposer(workspace: self))
        notchPanel = panel
        let x = min(max(anchor.midX - 220, screen.visibleFrame.minX), screen.visibleFrame.maxX - 440)
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: (anchor.minY - panel.frame.height - 4).rounded()))
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = animated ? 0 : 1
        panel.makeKeyAndOrderFront(nil)
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
    }

    func hideNotchComposer() {
        notchPanel?.orderOut(nil)
        notchPanel = nil
    }

    func escapeNotchComposer() {
        if isRunning || proposal != nil { stop() }
        stopLocalFile()
        stopSitePreview()
        hideNotchComposer()
    }

    func show() {
        hideNotchComposer()
        if window == nil {
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 820)
            let size = NSSize(width: min(1220, screen.width - 42), height: min(780, screen.height - 55))
            let newWindow = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                     styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                     backing: .buffered, defer: false)
            newWindow.title = "Coding · Bibbles"
            newWindow.titleVisibility = .hidden
            newWindow.titlebarAppearsTransparent = true
            newWindow.appearance = NSAppearance(named: .darkAqua)
            newWindow.backgroundColor = CodingWorkspaceStyle.windowColor
            newWindow.minSize = NSSize(width: 710, height: 545)
            newWindow.isReleasedWhenClosed = false
            newWindow.delegate = self
            newWindow.contentView = NSHostingView(rootView: CodingWorkspaceView(workspace: self))
            newWindow.center()
            window = newWindow
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func selectSampleForCoding() {
        guard !isOpeningProject else { return }
        showSample()
        openFixture()
    }

    func openFixture() {
        guard document == nil else { return }
        do {
            document = try .create()
            status = ""
        } catch {
            status = "Could not open the sample. \(error.localizedDescription)"
        }
    }

    func chooseProject() {
        guard let window, !isOpeningProject, !isRunningLocalFile, window.attachedSheet == nil else { return }
        guard localBuffers?.hasDrafts != true else {
            projectStatus = "Save the open project’s drafts before choosing another folder."
            showLocalProject()
            return
        }

        let panel = NSOpenPanel()
        panel.title = "Open a Coding Project"
        panel.prompt = "Open Project"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let folder = panel.url else { return }
            self?.loadProject(at: folder)
        }
    }

    func showLocalProject() {
        if isRunning || proposal != nil { stop() }
        showsLocalProject = true
    }

    func showSample() {
        stopLocalFile()
        stopSitePreview()
        showsLocalProject = false
    }

    func loadProject(at folder: URL) {
        guard !isOpeningProject, !isRunningLocalFile else { return }
        isOpeningProject = true
        closePreview()
        runLabel = ""
        runStatus = ""
        runOutput = ""
        showLocalProject()
        projectStatus = "Finding source files…"
        let scan = Task.detached(priority: .userInitiated) { try LocalCodingProject(folder: folder) }
        Task { [weak self] in
            guard let self else { return }
            defer { self.isOpeningProject = false }
            do {
                let project = try await scan.value
                if let old = self.localBuffers?.project.root, old != project.root {
                    self.requests.forget(.project(old))
                    self.localRequestUpdate = nil
                }
                self.localBuffers = LocalCodingBuffers(project: project)
                if project.files.isEmpty {
                    self.projectStatus = "No supported source files found."
                } else if project.hitLimit {
                    self.projectStatus = "Showing the first set of files. Open a smaller folder to see more."
                } else {
                    self.projectStatus = ""
                }
            } catch {
                self.projectStatus = "Couldn’t open the selected folder."
            }
            self.syncWindow()
        }
    }

    func selectLocalFile(_ file: LocalCodingProject.File) {
        guard !isOpeningProject else { return }
        do {
            try localBuffers?.select(file)
            projectStatus = ""
        } catch {
            projectStatus = error.localizedDescription
        }
    }

    func openPreview(_ file: LocalCodingProject.File) {
        guard file.isHTML, localBuffers?.project.files.contains(file) == true else { return }
        if sitePreview != nil {
            startSitePreview(at: file)
            return
        }
        stopLocalFile()
        renderedPage = nil
        serverPage = nil
        previewEntry = file
        refreshPreview()
    }

    func refreshPreview() {
        if sitePreview != nil {
            updateSitePreview()
            return
        }
        previewError = nil
        previewRefresh = UUID()
    }

    func closePreview() {
        endSitePreview()
        previewEntry = nil
        renderedPage = nil
        serverPage = nil
        previewError = nil
    }

    func startSitePreview(at file: LocalCodingProject.File) {
        guard showsLocalProject, !isOpeningProject, !isRunningLocalFile,
              file.isHTML, localBuffers?.project.files.contains(file) == true else { return }
        renderedPage = nil
        previewEntry = file
        runOutput = ""
        runLabel = "Preview · " + file.relativePath
        sitePreview = SitePreview()
        updateSitePreview()
    }

    func stopSitePreview() {
        guard sitePreview != nil else { return }
        closePreview()
    }

    private func endSitePreview() {
        if sitePreview != nil { runStatus = "Preview stopped." }
        siteRefresh?.cancel()
        siteRefresh = nil
        sitePreview = nil
    }

    private func updateSitePreview() {
        guard let buffers = localBuffers, var site = sitePreview else { return }
        siteRefresh?.cancel()
        site.issue = nil
        site.updating = true
        sitePreview = site
        previewError = nil
        siteRefresh = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
                let build = Task.detached(priority: .userInitiated) { try buffers.sitePreviewSnapshot() }
                let snapshot = try await withTaskCancellationHandler {
                    try await build.value
                } onCancel: {
                    build.cancel()
                }
                guard !Task.isCancelled, let self else { return }
                self.sitePreview = SitePreview(snapshot: snapshot, updating: false)
                self.previewRefresh = UUID()
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.sitePreview = SitePreview(snapshot: site.snapshot, issue: error.localizedDescription, updating: false)
            }
        }
    }

    func renderTypeScriptPage() {
        guard showsLocalProject, !isOpeningProject, !isRunningLocalFile,
              let buffers = localBuffers, let file = buffers.selected, file.isTypeScriptPage else { return }
        runOutput = ""
        runLabel = file.relativePath
        let request: LocalTypeScriptPage.Request
        do {
            request = try LocalTypeScriptPage.Request(snapshot: buffers.executionSnapshot(selecting: [file]))
        } catch {
            runStatus = error.localizedDescription
            return
        }
        runLabel += " · " + request.revision
        startLocalRun("Rendering in isolated Node…") { workspace in
            let result = try await LocalJavaScriptRuntime.run(request)
            workspace.runOutput = request.sanitizedLogs(result.output)
            workspace.showEnding(result.ending)
            guard !Task.isCancelled, result.ending == .exited(0) else { return }
            let (page, logs) = try request.parse(result)
            workspace.runOutput = logs
            workspace.runStatus = "Rendered successfully."
            workspace.previewEntry = file
            workspace.renderedPage = page
            workspace.refreshPreview()
        }
    }

    func runLocalFile() {
        guard showsLocalProject, !isOpeningProject, !isRunningLocalFile,
              let buffers = localBuffers, let file = buffers.selected, file.isRunnableJavaScript else { return }
        runOutput = ""
        runLabel = file.relativePath
        let input: JavaScriptRunInput
        do {
            let snapshot = try buffers.executionSnapshot(selecting: [file])
            guard let prepared = JavaScriptRunInput(file: file, snapshot: snapshot) else {
                runStatus = "Couldn’t prepare this JavaScript file."
                return
            }
            input = prepared
        } catch {
            runStatus = error.localizedDescription
            return
        }
        runLabel = "\(input.name) · \(input.revision)" + (input.isDraft ? " · draft" : "")
        startLocalRun("Starting isolated Node…") { workspace in
            let result = try await LocalJavaScriptRuntime.run(input)
            workspace.runOutput = result.output
            workspace.showEnding(result.ending)
        }
    }

    func runDevServer() {
        guard showsLocalProject, !isOpeningProject, !isRunningLocalFile, sitePreview == nil,
              let manifest = localBuffers?.selected, manifest.isRootPackageManifest else { return }
        closePreview()
        runLabel = "npm run dev"
        runOutput = ""
        devServerActive = true
        devServerNeedsRestart = false
        startLocalRun("Preparing project snapshot…") { workspace in
            defer {
                workspace.serverRun = nil
                workspace.devServerActive = false
                workspace.devServerNeedsRestart = false
                workspace.isRestartingDevServer = false
                if workspace.serverPage != nil { workspace.closePreview() }
            }
            try await workspace.serveProject(manifest: manifest)
        }
    }

    func restartDevServer() {
        guard devServerNeedsRestart, !isRestartingDevServer, serverPage != nil, let serverRun else { return }
        isRestartingDevServer = true
        runStatus = "Stopping the previous server…"
        serverRun.cancel()
    }

    private func serveProject(manifest: LocalCodingProject.File) async throws {
        while let buffers = localBuffers, buffers.project.files.contains(manifest) {
            devServerNeedsRestart = false
            let preparation = Task.detached(priority: .userInitiated) {
                try LocalDevServer.Input(snapshot: buffers.executionSnapshot(selecting: buffers.project.files))
            }
            let input = try await withTaskCancellationHandler {
                try await preparation.value
            } onCancel: {
                preparation.cancel()
            }
            try Task.checkCancellation()
            runLabel = "npm run dev · " + input.revision
            runOutput = ""
            runStatus = "Waiting for HTML on port \(LocalDevServer.port)…"
            let (updates, continuation) = AsyncStream<DevServerOutput.Update>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let execute = runServerProcess
            let run = Task {
                defer { continuation.finish() }
                return try await execute(input, continuation)
            }
            serverRun = run
            for await update in updates {
                guard !Task.isCancelled, !run.isCancelled else { break }
                if runOutput != update.log { runOutput = update.log }
                if let page = update.page, serverPage?.id != page.id {
                    serverPage = page
                    previewEntry = manifest
                    isRestartingDevServer = false
                    runStatus = "Server ready. Open Preview to view the rendered page."
                    refreshPreview()
                }
            }
            let finished = try await run.value
            serverRun = nil
            guard !Task.isCancelled, isRestartingDevServer, run.isCancelled, finished.ending == .stopped else {
                showEnding(finished.ending)
                return
            }
        }
    }

    private func showEnding(_ ending: LocalJavaScriptRuntime.Result.Ending) {
        switch ending {
        case let .exited(code): runStatus = "Exited with status \(code)."
        case .stopped: runStatus = "Stopped."
        case .timedOut: runStatus = "Time limit reached."
        }
    }

    private func startLocalRun(_ message: String, operation: @escaping @MainActor (CodingFixtureWorkspace) async throws -> Void) {
        isRunningLocalFile = true
        runStatus = message
        localRun = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isRunningLocalFile = false
                self.localRun = nil
            }
            do {
                try await operation(self)
            } catch {
                if Task.isCancelled, !(error is LocalJavaScriptRuntime.Issue) {
                    self.runStatus = "Stopped."
                } else if let issue = error as? LocalizedError {
                    self.runStatus = issue.errorDescription ?? "Couldn’t start the isolated run."
                } else {
                    self.runStatus = "Couldn’t start the isolated run."
                }
            }
        }
    }

    func clearTerminal() {
        guard !isRunningLocalFile, sitePreview == nil else { return }
        runLabel = ""
        runStatus = ""
        runOutput = ""
    }

    func stopLocalFile() {
        guard let localRun else { return }
        runStatus = "Stopping…"
        isRestartingDevServer = false
        if serverPage != nil { closePreview() }
        serverRun?.cancel()
        localRun.cancel()
    }

    func editLocalFile(_ text: String, file: LocalCodingProject.File) {
        localBuffers?.edit(text, in: file)
        if devServerActive { devServerNeedsRestart = true }
        if file.isHTML || file.isStyleSheet { updateSitePreview() }
        syncWindow()
    }

    func saveLocalFile() {
        do {
            try localBuffers?.save()
            projectStatus = "Saved."
        } catch {
            projectStatus = error.localizedDescription
        }
        updateSitePreview()
        syncWindow()
    }

    func edit(_ text: String) {
        if isRunning { stop("Request stopped so you can edit.") }
        document?.edit(text)
        syncWindow()
    }

    func simulate() {
        prepareProposal(useModel: false, requestedGoal: "Fix the project total")
    }

    private func prepareProposal(useModel: Bool, requestedGoal: String) {
        guard !showsLocalProject, let resource = document?.url, let ticket = task.begin(in: resource),
              let snapshot = document?.snapshot else { return }
        status = useModel ? "Reviewing the sample source…" : "Simulating: \(requestedGoal)"
        pending = Task { [weak self] in
            let result: Result<CodingFixtureDocument.Patch?, Error>
            do {
                if useModel {
                    result = .success(try await CodingModelClient.propose(goal: requestedGoal, snapshot: snapshot))
                } else {
                    try await Task.sleep(nanoseconds: 450_000_000)
                    result = .success(CodingFixtureDocument.Patch(
                        snapshot: snapshot, original: "return projects.length - 1;",
                        replacement: "return projects.length;"
                    ))
                }
            } catch {
                result = .failure(error)
            }

            guard !Task.isCancelled, let self, let resource = self.document?.url,
                  self.task.permitsResult(for: ticket, in: resource) else { return }
            self.pending = nil
            switch result {
            case let .success(proposal):
                self.task.complete(proposal, for: ticket, in: resource)
                if proposal != nil {
                    self.status = "Review the proposed edit."
                } else {
                    self.status = useModel ? "The model proposed no change for this request." : "The sample total expression could not be located."
                }
            case let .failure(error):
                self.task.complete(nil, for: ticket, in: resource)
                if let issue = error as? CodingModelClient.Issue {
                    self.status = issue.localizedDescription
                } else {
                    self.status = UserFacingIssue.message(for: error)
                }
            }
        }
    }

    func accountDidChange() {
        task.revokeScope()
        cancelPendingProposal()
        hideNotchComposer()
        requests = CodingRequestHistory()
        localRequestUpdate = nil
        if document != nil { status = "Account changed. Start a fresh request when ready." }
    }

    func apply() {
        guard let resource = document?.url, let proposal = task.takeProposal(in: resource) else { return }
        do {
            try document?.apply(proposal)
            status = "Applied to the editor. Save when ready."
        } catch {
            status = error.localizedDescription
        }
        syncWindow()
    }

    func save() {
        do {
            try document?.save()
            status = "Saved projects.ts."
        } catch {
            status = error.localizedDescription
        }
        syncWindow()
    }

    func stop(_ message: String = "Request stopped.") {
        task.stop()
        cancelPendingProposal()
        status = message
    }

    func togglePrivate() {
        guard let document else { return }
        if isPrivate {
            let result = task.resume(in: document.url) {
                (try? document.verifySavedFile()) != nil
            }
            if result == .resumed {
                status = "Private pause ended. Run the demo to prepare a fresh edit."
            } else {
                status = "Still paused. The sample file changed on disk."
            }
        } else {
            task.enterPrivatePause(in: document.url)
            cancelPendingProposal()
            status = "Private pause is active."
        }
    }

    private func cancelPendingProposal() {
        pending?.cancel()
        pending = nil
    }

    func dismiss() {
        guard window?.isVisible == true else { return }
        if isRunning || proposal != nil { stop() }
        closePreview()
        stopLocalFile()
        window?.orderOut(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Hide the window and retain its draft for the next invocation.
        if hasDrafts {
            let alert = NSAlert()
            alert.messageText = "Keep your unsaved edits?"
            alert.informativeText = "Reopen Coding from the notch to continue editing."
            alert.addButton(withTitle: "Keep Draft and Close")
            alert.addButton(withTitle: "Continue Editing")
            alert.beginSheetModal(for: sender) { [weak self] result in
                if result == .alertFirstButtonReturn { self?.dismiss() }
            }
            return false
        }
        if isRunning || proposal != nil { stop() }
        closePreview()
        stopLocalFile()
        return true
    }

    private var hasDrafts: Bool { document?.isDirty == true || localBuffers?.hasDrafts == true }

    private func syncWindow() {
        window?.isDocumentEdited = hasDrafts
    }
}


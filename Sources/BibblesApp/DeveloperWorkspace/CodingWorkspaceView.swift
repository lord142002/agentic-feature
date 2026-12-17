import SwiftUI

struct CodingWorkspaceView: View {
    @ObservedObject var workspace: CodingFixtureWorkspace
    @State private var surface: Surface = .code
    @State private var filter = ""

    private enum Surface: String, CaseIterable {
        case code = "Code"
        case preview = "Preview"
        case split = "Split"
        case terminal = "Terminal"
        case changes = "Changes"

        var icon: String {
            switch self {
            case .code: return "chevron.left.forwardslash.chevron.right"
            case .preview: return "macwindow"
            case .split: return "rectangle.split.1x2"
            case .terminal: return "terminal"
            case .changes: return "square.split.2x1"
            }
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 1_030
            VStack(spacing: 0) {
                toolbar
                rule
                if workspace.requestScope == .noProject {
                    welcome
                } else {
                    HStack(spacing: 0) {
                        projectRail
                            .frame(width: wide ? 212 : 178)
                        Rectangle().fill(CodingWorkspaceStyle.line).frame(width: 1)
                        if wide {
                            canvas
                            Rectangle().fill(CodingWorkspaceStyle.line).frame(width: 1)
                            agentColumn.frame(width: 306)
                        } else {
                            VStack(spacing: 0) {
                                canvas
                                rule
                                compactAgent
                            }
                        }
                    }
                }
            }
        }
        .background(CodingWorkspaceStyle.window)
        .foregroundStyle(CodingWorkspaceStyle.ink)
        .environment(\.colorScheme, .dark)
        .tint(BibblesStyle.accent)
        .onExitCommand(perform: workspace.dismiss)
        .onChange(of: workspace.requestScope) { _ in
            surface = .code
            filter = ""
        }
        .onChange(of: workspace.renderedPage?.id) { id in
            if id != nil, surface == .terminal { surface = .preview }
        }
        .onChange(of: workspace.proposal != nil) { hasProposal in
            if hasProposal { surface = .changes }
        }
    }

    private var rule: some View { Rectangle().fill(CodingWorkspaceStyle.line).frame(height: 1) }

    private var toolbar: some View {
        HStack(spacing: 11) {
            BibblesBrandMark(size: 34).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Bibbles").font(CodingWorkspaceStyle.font(16, weight: .semibold)).tracking(-0.35)
                Text("Coding Workspace")
                    .font(CodingWorkspaceStyle.font(11, weight: .medium))
                    .foregroundStyle(CodingWorkspaceStyle.secondary)
            }
            Spacer()
            if workspace.showsLocalProject {
                Button("Fieldnote Sample", action: workspace.showSample)
                    .buttonStyle(CodingButtonStyle(kind: .quiet))
                    .disabled(workspace.isOpeningProject)
            } else if workspace.localBuffers != nil {
                Button("Back to Project", action: workspace.showLocalProject)
                    .buttonStyle(CodingButtonStyle(kind: .quiet))
            }
            if workspace.requestScope != .noProject {
                Button(action: workspace.chooseProject) {
                    Label("Open Folder…", systemImage: "folder")
                }
                .buttonStyle(CodingButtonStyle())
                .disabled(workspace.isOpeningProject || workspace.isRunningLocalFile)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 13)
        .padding(.bottom, 13)
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 22)
            VStack(spacing: 14) {
                BibblesBrandMark(size: 64)
                    .accessibilityHidden(true)
                    .shadow(color: BibblesStyle.accent.opacity(0.23), radius: 22)
                Text("Build in Bibbles")
                    .font(CodingWorkspaceStyle.font(38, weight: .semibold))
                    .tracking(-1.8)
                    .accessibilityAddTraits(.isHeader)
                Text("Open a project to edit code, preview changes, and give Coding a task.")
                    .font(CodingWorkspaceStyle.font(14))
                    .foregroundStyle(CodingWorkspaceStyle.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button(action: workspace.chooseProject) {
                        Label("Open Folder…", systemImage: "folder")
                    }
                    .buttonStyle(CodingButtonStyle(kind: .primary))
                    .disabled(workspace.isOpeningProject || workspace.isRunningLocalFile)
                    Button(action: workspace.selectSampleForCoding) {
                        Label("Try Fieldnote", systemImage: "arrow.up.right")
                    }
                    .buttonStyle(CodingButtonStyle())
                    .disabled(workspace.isOpeningProject)
                }
                .padding(.top, 8)
                if workspace.isOpeningProject {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Finding source files…")
                    }
                    .font(CodingWorkspaceStyle.font(12))
                    .foregroundStyle(CodingWorkspaceStyle.secondary)
                } else if let notice = welcomeNotice {
                    Text(notice)
                        .font(CodingWorkspaceStyle.font(12))
                        .foregroundStyle(CodingWorkspaceStyle.secondary)
                }
            }
            .padding(26)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RadialGradient(colors: [BibblesStyle.accent.opacity(0.10), .clear],
                           center: UnitPoint(x: 0.5, y: 0.44), startRadius: 7, endRadius: 270)
                .allowsHitTesting(false)
        }
    }

    private var welcomeNotice: String? {
        if workspace.showsLocalProject, !workspace.projectStatus.isEmpty { return workspace.projectStatus }
        if !workspace.showsLocalProject, !workspace.status.isEmpty { return workspace.status }
        return nil
    }

    private var projectRail: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: workspace.showsLocalProject ? "folder.fill" : "shippingbox.fill")
                    .foregroundStyle(CodingWorkspaceStyle.lavender)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
                    .background(CodingWorkspaceStyle.selected, in: RoundedRectangle(cornerRadius: 7))
                Text(workspace.requestContext)
                    .font(CodingWorkspaceStyle.font(13, weight: .semibold))
                    .lineLimit(1)
                    .help(workspace.requestContext)
            }
            .padding(.horizontal, 4)
            if workspace.showsLocalProject, let buffers = workspace.localBuffers {
                if !buffers.project.files.isEmpty {
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass").foregroundStyle(CodingWorkspaceStyle.muted)
                        TextField("Find a file", text: $filter)
                            .textFieldStyle(.plain)
                            .accessibilityLabel("Find a file")
                    }
                    .font(CodingWorkspaceStyle.font(12))
                    .padding(.horizontal, 9)
                    .frame(height: 29)
                    .modifier(CodingCard(radius: 7, fill: .white.opacity(0.045)))
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(filteredFiles(buffers)) { file in
                            Button {
                                workspace.selectLocalFile(file)
                                surface = selectedSurface == .preview || selectedSurface == .split ? .split : .code
                            } label: {
                                fileRow(file.relativePath, selected: buffers.selected == file, dirty: buffers.isDirty(file))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(file.relativePath)
                            .accessibilityAddTraits(buffers.selected == file ? .isSelected : [])
                            .accessibilityValue(buffers.isDirty(file) ? "Unsaved" : "")
                            .help(file.relativePath)
                        }
                        if !filter.isEmpty && filteredFiles(buffers).isEmpty {
                            Text("No matching files")
                                .font(CodingWorkspaceStyle.font(12))
                                .foregroundStyle(CodingWorkspaceStyle.secondary)
                                .padding(.horizontal, 8)
                                .padding(.top, 7)
                        }
                    }
                }
                if !workspace.projectStatus.isEmpty {
                    Text(workspace.projectStatus)
                        .font(CodingWorkspaceStyle.font(11))
                        .foregroundStyle(CodingWorkspaceStyle.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
            } else {
                Button { surface = .code } label: {
                    fileRow("projects.ts", selected: surface == .code, dirty: workspace.document?.isDirty == true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("projects.ts")
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(CodingWorkspaceStyle.sidebar)
    }

    private func filteredFiles(_ buffers: LocalCodingBuffers) -> [LocalCodingProject.File] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? buffers.project.files : buffers.project.files.filter {
            $0.relativePath.localizedCaseInsensitiveContains(query)
        }
    }

    private func fileRow(_ path: String, selected: Bool, dirty: Bool) -> some View {
        let parts = path.split(separator: "/")
        return HStack(spacing: 8) {
            Image(systemName: fileIcon(path))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? CodingWorkspaceStyle.lavender : CodingWorkspaceStyle.muted)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(String(parts.last ?? ""))
                    .font(CodingWorkspaceStyle.font(12, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                if parts.count > 1 {
                    Text(parts.dropLast().joined(separator: "/"))
                        .font(CodingWorkspaceStyle.font(10))
                        .foregroundStyle(CodingWorkspaceStyle.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            if dirty {
                Circle().fill(CodingWorkspaceStyle.warning).frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: parts.count > 1 ? 40 : 34)
        .background(selected ? CodingWorkspaceStyle.selected : .clear,
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 8).strokeBorder(BibblesStyle.hairline).allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
    }

    private var canvas: some View {
        VStack(spacing: 11) {
            HStack {
                surfacePicker
                Spacer(minLength: 8)
                workActions
            }
            .frame(minHeight: 35)
            activeSurface
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(CodingCard(radius: 13, fill: CodingWorkspaceStyle.well))
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var selectedSurface: Surface {
        switch surface {
        case .preview, .split: return workspace.showsLocalProject && workspace.previewEntry != nil ? surface : .code
        case .terminal: return workspace.showsLocalProject ? .terminal : .code
        case .changes: return workspace.proposal == nil ? .code : .changes
        case .code: return .code
        }
    }

    private var surfacePicker: some View {
        HStack(spacing: 2) {
            ForEach(availableSurfaces, id: \.self) { item in
                Button {
                    select(item)
                } label: {
                    Label(item.rawValue, systemImage: item.icon)
                        .font(CodingWorkspaceStyle.font(11, weight: .semibold))
                        .foregroundStyle(selectedSurface == item ? CodingWorkspaceStyle.ink : CodingWorkspaceStyle.secondary)
                        .padding(.horizontal, 9)
                        .frame(height: 27)
                        .background(selectedSurface == item ? CodingWorkspaceStyle.selected : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(item.rawValue)
                .accessibilityAddTraits(selectedSurface == item ? .isSelected : [])
            }
        }
        .padding(3)
        .modifier(CodingCard(radius: 9, fill: CodingWorkspaceStyle.well))
        .fixedSize(horizontal: true, vertical: false)
    }

    private var availableSurfaces: [Surface] {
        var items: [Surface] = [.code]
        if workspace.showsLocalProject {
            if workspace.previewEntry != nil || workspace.localBuffers?.selected?.isHTML == true { items.append(.preview) }
            if workspace.previewEntry != nil { items.append(.split) }
            items.append(.terminal)
        }
        if workspace.proposal != nil { items.append(.changes) }
        return items
    }

    private func select(_ item: Surface) {
        if item == .preview, workspace.previewEntry == nil, let file = workspace.localBuffers?.selected, file.isHTML {
            workspace.openPreview(file)
        }
        surface = item
    }

    private var workActions: some View {
        HStack(spacing: 6) {
            if workspace.showsLocalProject, let buffers = workspace.localBuffers {
                if workspace.serverPage != nil, workspace.devServerNeedsRestart || workspace.isRestartingDevServer {
                    Button(workspace.isRestartingDevServer ? "Restarting…" : "Restart with Edits", action: workspace.restartDevServer)
                        .buttonStyle(CodingButtonStyle(kind: .primary))
                        .disabled(workspace.isRestartingDevServer)
                        .help("Restart with the current editor drafts")
                }
                if workspace.isRunningLocalFile || workspace.sitePreview != nil {
                    Button {
                        if workspace.sitePreview != nil { workspace.stopSitePreview() }
                        else { workspace.stopLocalFile() }
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(CodingButtonStyle())
                    .help(workspace.sitePreview == nil ? "Stop the current run" : "Stop live preview")
                } else if let file = buffers.selected,
                          file.isRunnableJavaScript || file.isTypeScriptPage || file.isHTML || file.isRootPackageManifest {
                    Button(action: runSelectedFile) {
                        Label(file.isRootPackageManifest ? "Run Server" : "Run", systemImage: "play.fill")
                    }
                    .buttonStyle(CodingButtonStyle(kind: .primary))
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .help(runHelp(for: file))
                }
                if (selectedSurface == .code || selectedSurface == .split), buffers.activeDocument != nil {
                    saveButton(dirty: buffers.activeDocument?.isDirty == true, action: workspace.saveLocalFile)
                }
            } else if let document = workspace.document, selectedSurface == .code {
                saveButton(dirty: document.isDirty, action: workspace.save)
            }
        }
    }

    private func runHelp(for file: LocalCodingProject.File) -> String {
        if file.isRootPackageManifest { return "Start npm run dev (⇧⌘R)" }
        if file.isHTML { return "Start live preview (⇧⌘R)" }
        return "Run " + file.relativePath + " (⇧⌘R)"
    }

    private func runSelectedFile() {
        guard workspace.showsLocalProject, !workspace.isRunningLocalFile, workspace.sitePreview == nil,
              let file = workspace.localBuffers?.selected else { return }
        if file.isHTML {
            workspace.startSitePreview(at: file)
            surface = .split
            return
        }
        if file.isRootPackageManifest { workspace.runDevServer() }
        else if file.isTypeScriptPage { workspace.renderTypeScriptPage() }
        else if file.isRunnableJavaScript { workspace.runLocalFile() }
        else { return }
        surface = .terminal
    }

    private func saveButton(dirty: Bool, action: @escaping () -> Void) -> some View {
        Button("Save", action: action)
            .buttonStyle(CodingButtonStyle())
            .keyboardShortcut("s")
            .disabled(!dirty)
            .help("Save (⌘S)")
    }

    @ViewBuilder
    private var activeSurface: some View {
        switch selectedSurface {
        case .code: codePane
        case .preview:
            if let entry = workspace.previewEntry, let buffers = workspace.localBuffers {
                previewPane(previewSource(buffers, entry: entry))
            }
        case .split:
            if let entry = workspace.previewEntry, let buffers = workspace.localBuffers {
                VSplitView {
                    codePane.frame(minHeight: 110)
                    previewPane(previewSource(buffers, entry: entry)).frame(minHeight: 148)
                }
            }
        case .terminal: terminalPane
        case .changes:
            if let proposal = workspace.proposal {
                changesPane(proposal)
            }
        }
    }

    @ViewBuilder
    private var codePane: some View {
        if workspace.showsLocalProject, let buffers = workspace.localBuffers,
           let file = buffers.selected, let document = buffers.activeDocument {
            sourcePane(path: file.relativePath, document: document, binding: Binding(
                get: {
                    guard workspace.localBuffers?.selected == file else { return document.text }
                    return workspace.localBuffers?.activeDocument?.text ?? document.text
                },
                set: { workspace.editLocalFile($0, file: file) }
            ), onSave: { if workspace.localBuffers?.activeDocument?.isDirty == true { workspace.saveLocalFile() } },
               onRun: (file.isTypeScriptPage || file.isRunnableJavaScript || file.isHTML || file.isRootPackageManifest) ? runSelectedFile : nil)
            .id(file.id)
        } else if !workspace.showsLocalProject, let document = workspace.document {
            sourcePane(path: "projects.ts", document: document, binding: Binding(
                get: { workspace.document?.text ?? document.text },
                set: workspace.edit
            ), onSave: { if workspace.document?.isDirty == true { workspace.save() } })
            .id(document.url)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "doc.text").font(.system(size: 24, weight: .light))
                    .foregroundStyle(CodingWorkspaceStyle.lavender)
                Text("Select a source file").font(CodingWorkspaceStyle.font(15, weight: .medium))
                Text("Choose a file from the project sidebar.")
                    .font(CodingWorkspaceStyle.font(12))
                    .foregroundStyle(CodingWorkspaceStyle.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func sourcePane(path: String, document: CodingFixtureDocument, binding: Binding<String>,
                            onSave: @escaping () -> Void, onRun: (() -> Void)? = nil) -> some View {
        VStack(spacing: 0) {
            paneHeader {
                CodingSurfaceTitle(title: path, icon: fileIcon(path))
                Spacer()
                if document.isDirty {
                    Label("Unsaved", systemImage: "circle.fill")
                        .font(CodingWorkspaceStyle.font(11, weight: .medium))
                        .foregroundStyle(CodingWorkspaceStyle.warning)
                }
            }
            CodingSourceEditor(text: binding, filename: path, onSave: onSave, onRun: onRun)
                .layoutPriority(1)
            rule
            HStack(spacing: 10) {
                Text(language(path))
                Circle().fill(CodingWorkspaceStyle.muted).frame(width: 3, height: 3)
                Text("UTF-8")
                Spacer()

            }
            .font(CodingWorkspaceStyle.font(10, weight: .medium))
            .foregroundStyle(CodingWorkspaceStyle.muted)
            .padding(.horizontal, 13)
            .frame(height: 27)
        }
    }

    private func previewSource(_ buffers: LocalCodingBuffers, entry: LocalCodingProject.File) -> LocalCodingPreviewSource {
        var source = workspace.sitePreview == nil
            ? buffers.preview(entry: entry, refresh: workspace.previewRefresh)
            : LocalCodingPreviewSource(project: buffers.project, entry: entry, drafts: [:], refresh: workspace.previewRefresh)
        source.renderedPage = workspace.renderedPage
        source.serverPage = workspace.serverPage
        source.site = workspace.sitePreview?.snapshot
        return source
    }

    private func previewPane(_ source: LocalCodingPreviewSource) -> some View {
        VStack(spacing: 0) {
            paneHeader {
                CodingSurfaceTitle(title: source.serverPage == nil ? source.entry.relativePath : "Server response", icon: "globe")
                Spacer()
                Text(source.site.map { "Live · " + $0.revisionLabel }
                     ?? source.serverPage.map { "Snapshot · " + $0.revision }
                     ?? source.renderedPage.map { "Rendered · " + $0.revision } ?? "HTML & CSS")
                    .font(CodingWorkspaceStyle.font(11, weight: .medium))
                    .foregroundStyle(CodingWorkspaceStyle.secondary)
                if source.serverPage == nil, let active = workspace.localBuffers?.selected, active.isHTML, active != source.entry {
                    Button("Preview Selected") { workspace.openPreview(active) }
                        .buttonStyle(CodingButtonStyle(kind: .quiet))
                }
                Button(action: workspace.refreshPreview) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(CodingButtonStyle(kind: .quiet))
                    .help(source.renderedPage != nil || source.serverPage != nil ? "Reload rendered snapshot" : "Refresh preview")
                    .accessibilityLabel("Refresh preview")
            }
            if source.serverPage != nil, workspace.devServerNeedsRestart || workspace.isRestartingDevServer {
                Text(workspace.isRestartingDevServer
                     ? "Showing the previous revision while the server restarts."
                     : "Restart with Edits to preview your current drafts.")
                    .font(CodingWorkspaceStyle.font(12))
                    .foregroundStyle(CodingWorkspaceStyle.warning)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let site = workspace.sitePreview, site.snapshot == nil || site.updating || site.issue != nil {
                Text(site.status)
                    .font(CodingWorkspaceStyle.font(12))
                    .foregroundStyle(site.issue == nil ? CodingWorkspaceStyle.secondary : CodingWorkspaceStyle.warning)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error = workspace.previewError {
                Text(error)
                    .font(CodingWorkspaceStyle.font(12))
                    .foregroundStyle(CodingWorkspaceStyle.warning)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if workspace.sitePreview == nil || source.site != nil {
                LocalCodingPreview(source: source) { workspace.previewError = $0 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
        }
    }

    private var terminalPane: some View {
        VStack(spacing: 0) {
            paneHeader {
                CodingSurfaceTitle(title: "Terminal", icon: "terminal")
                Spacer()
                if (workspace.isRunningLocalFile && workspace.serverPage == nil)
                    || workspace.isRestartingDevServer || workspace.sitePreview?.updating == true {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Run in progress")
                } else if !workspace.isRunningLocalFile, workspace.sitePreview == nil, !workspace.runLabel.isEmpty {
                    Button(action: workspace.clearTerminal) {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(CodingButtonStyle(kind: .quiet))
                    .help("Clear terminal output")
                    .accessibilityLabel("Clear terminal output")
                }
            }
            if workspace.runLabel.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ready to run")
                        .font(CodingWorkspaceStyle.font(16, weight: .semibold))
                    Text("Select a file to run or open the root package.json to start a dev server.")
                        .font(CodingWorkspaceStyle.font(12))
                        .foregroundStyle(CodingWorkspaceStyle.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .foregroundStyle(CodingWorkspaceStyle.lavender)
                        Text(workspace.runLabel + (workspace.sitePreview?.snapshot.map { " · " + $0.revisionLabel } ?? ""))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .accessibilityElement(children: .combine)
                    .font(CodingWorkspaceStyle.code(12))
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    rule
                    ScrollView([.vertical, .horizontal]) {
                        Text(workspace.sitePreview?.status ?? (workspace.runOutput.isEmpty ? workspace.runStatus : workspace.runOutput))
                            .font(CodingWorkspaceStyle.code(12))
                            .foregroundStyle(workspace.runOutput.isEmpty ? CodingWorkspaceStyle.secondary : CodingWorkspaceStyle.ink)
                            .textSelection(.enabled)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if !workspace.runOutput.isEmpty {
                        rule
                        Text(workspace.runStatus)
                            .font(CodingWorkspaceStyle.font(11, weight: .medium))
                            .foregroundStyle(CodingWorkspaceStyle.secondary)
                            .padding(.horizontal, 14)
                            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                    }
                }
            }
        }
    }

    private func changesPane(_ patch: CodingFixtureDocument.Patch) -> some View {
        VStack(spacing: 0) {
            paneHeader {
                CodingSurfaceTitle(title: "projects.ts", icon: "square.split.2x1")
                Spacer()
                Button("Dismiss") {
                    workspace.stop("Proposal dismissed.")
                    surface = .code
                }
                .buttonStyle(CodingButtonStyle(kind: .quiet))
                Button("Apply Change") {
                    workspace.apply()
                    surface = .code
                }
                .buttonStyle(CodingButtonStyle(kind: .primary))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Proposed change")
                        .font(CodingWorkspaceStyle.font(12, weight: .semibold))
                        .foregroundStyle(CodingWorkspaceStyle.secondary)
                        .padding(.bottom, 11)
                    diffRow(patch.original, symbol: "−", tint: CodingWorkspaceStyle.removal)
                    diffRow(patch.replacement, symbol: "+", tint: CodingWorkspaceStyle.addition)
                }
                .padding(16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func diffRow(_ text: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(symbol).accessibilityHidden(true)
            Text(text).textSelection(.enabled)
        }
        .font(CodingWorkspaceStyle.code(12))
        .foregroundStyle(tint)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08))
        .accessibilityLabel((symbol == "+" ? "Added: " : "Removed: ") + text)
    }

    private func paneHeader<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8, content: content)
                .padding(.horizontal, 13)
                .frame(minHeight: 43)
            rule
        }
        .background(CodingWorkspaceStyle.card)
    }

    private var agentColumn: some View {
        VStack(alignment: .leading, spacing: 13) {
            agentTitle
            if workspace.currentRequests.isEmpty && !workspace.isRunning {
                Spacer()
                VStack(alignment: .leading, spacing: 9) {
                    Image(systemName: "sparkle").foregroundStyle(CodingWorkspaceStyle.lavender)
                    Text("What would you like to work on?")
                        .font(CodingWorkspaceStyle.font(19, weight: .semibold))
                        .tracking(-0.45)
                        .fixedSize(horizontal: false, vertical: true)
                    if workspace.requestScope == .sample {
                        Button("Try the sample fix", action: workspace.simulate)
                            .buttonStyle(CodingButtonStyle())
                            .disabled(workspace.isPrivate || workspace.isRunning)
                    }
                }
                .padding(.horizontal, 6)
                Spacer()
            } else {
                requestList
            }
            agentActions
            agentInput
        }
        .padding(15)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(CodingWorkspaceStyle.sidebar)
    }

    private var compactAgent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                agentTitle
                Spacer()
                if workspace.requestScope == .sample && !workspace.isPrivate && !workspace.isRunning {
                    Button("Simulate Fix", action: workspace.simulate)
                        .buttonStyle(CodingButtonStyle(kind: .quiet))
                }
            }
            if !workspace.currentRequests.isEmpty {
                DisclosureGroup("Session requests") {
                    requestList.frame(maxHeight: 64)
                }
                .font(CodingWorkspaceStyle.font(12, weight: .medium))
            }
            agentActions
            agentInput
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(CodingWorkspaceStyle.sidebar)
    }

    private var agentTitle: some View {
        CodingSurfaceTitle(title: "Coding", icon: "sparkle")
            .accessibilityAddTraits(.isHeader)
    }

    private var requestList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(workspace.currentRequests.reversed()) { request in
                    Text(request.text)
                        .font(CodingWorkspaceStyle.font(13))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(CodingCard(radius: 10, fill: CodingWorkspaceStyle.selected))
                }
            }
        }
    }

    @ViewBuilder
    private var agentActions: some View {
        if workspace.isRunning {
            HStack {
                ProgressView().controlSize(.small)
                Text(workspace.status).lineLimit(2)
                Spacer()
                Button("Stop") { workspace.stop() }.buttonStyle(CodingButtonStyle())
            }
            .font(CodingWorkspaceStyle.font(11))
            .foregroundStyle(CodingWorkspaceStyle.secondary)
        } else if workspace.isPrivate {
            HStack {
                Label("Private pause", systemImage: "lock")
                    .foregroundStyle(CodingWorkspaceStyle.warning)
                Spacer()
                Button("Resume", action: workspace.togglePrivate).buttonStyle(CodingButtonStyle())
            }
            .font(CodingWorkspaceStyle.font(12, weight: .medium))
        } else if let update = workspace.latestCodingUpdate {
            Text(update)
                .font(CodingWorkspaceStyle.font(12))
                .foregroundStyle(CodingWorkspaceStyle.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var agentInput: some View {
        if !workspace.isPrivate {
            CodingRequestBox(workspace: workspace)
            if workspace.requestScope == .sample {
                Button {
                    workspace.togglePrivate()
                } label: { Label("Private Pause", systemImage: "lock") }
                .buttonStyle(CodingButtonStyle(kind: .quiet))
            }
        }
    }

    private func fileIcon(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "html": return "chevron.left.forwardslash.chevron.right"
        case "css": return "paintbrush"
        case "json": return "list.bullet.rectangle"
        default: return "curlybraces"
        }
    }

    private func language(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "html": return "HTML"
        case "css": return "CSS"
        case "json": return "JSON"
        case "ts", "tsx", "mts", "cts": return "TypeScript"
        default: return "JavaScript"
        }
    }
}

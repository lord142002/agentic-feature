import SwiftUI

/// Coding requests stay in the workspace session and are partitioned by scope.
struct CodingRequestHistory {
    enum Scope: Hashable {
        case noProject
        case sample
        case project(URL)
    }

    struct Entry: Identifiable, Equatable {
        let id = UUID()
        let text: String
    }

    static let limit = 1_000
    private var drafts: [Scope: String] = [:]
    private var entries: [Scope: [Entry]] = [:]

    func draft(in scope: Scope) -> String { drafts[scope] ?? "" }
    func requests(in scope: Scope) -> [Entry] { entries[scope] ?? [] }

    mutating func setDraft(_ text: String, in scope: Scope) {
        guard scope != .noProject else { return }
        drafts[scope] = text.isEmpty ? nil : text
    }

    func preparedRequest(in scope: Scope) -> String? {
        let request = draft(in: scope).trimmingCharacters(in: .whitespacesAndNewlines)
        guard scope != .noProject, !request.isEmpty, request.utf8.count <= Self.limit else { return nil }
        return request
    }

    mutating func record(_ request: String, in scope: Scope) {
        entries[scope] = Array((requests(in: scope) + [Entry(text: request)]).suffix(12))
        drafts[scope] = nil
    }

    mutating func forget(_ scope: Scope) {
        drafts[scope] = nil
        entries[scope] = nil
    }
}

struct CodingRequestBox: View {
    @ObservedObject var workspace: CodingFixtureWorkspace
    var autofocus = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let scope = workspace.requestScope
        VStack(alignment: .leading, spacing: 7) {
            VStack(alignment: .leading, spacing: 9) {
                TextField("Describe a coding task…", text: Binding(
                    get: { workspace.requestDraft(in: scope) },
                    set: { workspace.setRequestDraft($0, in: scope) }
                ), axis: .vertical)
                .lineLimit(2...4)
                .font(CodingWorkspaceStyle.font(13))
                .textFieldStyle(.plain)
                .foregroundStyle(CodingWorkspaceStyle.ink)
                .focused($isFocused)
                .disabled(scope == .noProject)
                .accessibilityLabel("Coding request")

                HStack(spacing: 6) {
                    Image(systemName: scope == .sample ? "shippingbox" : "folder")
                        .foregroundStyle(CodingWorkspaceStyle.lavender)
                    Text(workspace.requestContext)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(workspace.requestContext)
                    Spacer(minLength: 4)
                    Button(action: workspace.submitCodingRequest) {
                        Label(workspace.requestButtonLabel, systemImage: "arrow.up")
                    }
                    .buttonStyle(CodingButtonStyle(kind: .primary))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!workspace.canSubmitCodingRequest)
                    .help(workspace.requestButtonLabel + " (⌘↵)")
                }
                .font(CodingWorkspaceStyle.font(11, weight: .medium))
                .foregroundStyle(CodingWorkspaceStyle.secondary)
            }
            .padding(11)
            .modifier(CodingCard(radius: 15, fill: CodingWorkspaceStyle.card,
                                 border: isFocused ? BibblesStyle.accent.opacity(0.75) : BibblesStyle.hairline))
            .overlay(alignment: .top) {
                CodingWorkspaceStyle.gradient.opacity(isFocused ? 0.95 : 0.55)
                    .frame(height: 1)
                    .padding(.horizontal, 24)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            Text(workspace.requestHint)
                .font(CodingWorkspaceStyle.font(11))
                .foregroundStyle(CodingWorkspaceStyle.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 2)
        }
        .onAppear { if autofocus { isFocused = true } }
    }
}

import AppKit
import SwiftUI

final class CodingNotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct CodingNotchComposer: View {
    @ObservedObject var workspace: CodingFixtureWorkspace
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                BibblesBrandMark(size: 28).accessibilityHidden(true)
                Text("Coding")
                    .font(CodingWorkspaceStyle.font(15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: workspace.show) { Label("Open Workspace", systemImage: "arrow.up.right") }
                    .buttonStyle(CodingButtonStyle(kind: .quiet))
                Button(action: workspace.hideNotchComposer) { Image(systemName: "xmark") }
                    .buttonStyle(CodingButtonStyle(kind: .quiet))
                    .help("Close Coding composer")
                    .accessibilityLabel("Close Coding composer")
            }
            if workspace.requestScope == .noProject {
                Text("Open a project folder or try the Fieldnote sample.")
                    .font(CodingWorkspaceStyle.font(13))
                    .foregroundStyle(CodingWorkspaceStyle.secondary)
                Button("Use Fieldnote Sample", action: workspace.selectSampleForCoding)
                    .buttonStyle(CodingButtonStyle(kind: .primary))
            } else if workspace.isPrivate {
                HStack {
                    Label("Private pause", systemImage: "lock")
                        .foregroundStyle(CodingWorkspaceStyle.warning)
                    Spacer()
                    Button("Resume", action: workspace.togglePrivate).buttonStyle(CodingButtonStyle())
                }
            } else {
                CodingRequestBox(workspace: workspace, autofocus: true)
            }
            if workspace.isRunning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(workspace.status).lineLimit(1)
                    Spacer()
                    Button("Stop") { workspace.stop() }.buttonStyle(CodingButtonStyle())
                }
                .font(CodingWorkspaceStyle.font(12))
                .foregroundStyle(CodingWorkspaceStyle.secondary)
            } else if let reply = workspace.latestCodingUpdate {
                Text(reply)
                    .font(CodingWorkspaceStyle.font(11))
                    .foregroundStyle(CodingWorkspaceStyle.secondary)
                    .lineLimit(2)
            }
        }
        .padding(15)
        .frame(width: 440, alignment: .leading)
        .foregroundStyle(CodingWorkspaceStyle.ink)
        .background {
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            if reduceTransparency {
                shape.fill(CodingWorkspaceStyle.window)
            } else {
                shape.fill(.regularMaterial).overlay { shape.fill(CodingWorkspaceStyle.window.opacity(0.62)) }
            }
        }
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(BibblesStyle.hairline).allowsHitTesting(false) }
        .onExitCommand(perform: workspace.escapeNotchComposer)
    }
}

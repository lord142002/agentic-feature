import SwiftUI

/// Shared, deliberately quiet recovery surface. Technical payloads never enter it.
struct RecoveryNotice: View {
    let issue: UserFacingIssue
    var canRetry = false
    var onAction: ((UserFacingIssue.Action) -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: issue.symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(issue.kind == .stopped ? Color.secondary : Color.accentColor)
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 4) {
                    Text(issue.title).font(.system(size: 13, weight: .semibold))
                    Text(issue.message)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
                if let onDismiss {
                    Button(action: onDismiss) { Image(systemName: "xmark").font(.system(size: 10, weight: .medium)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("Dismiss notice")
                }
            }
            if let action = issue.action, let onAction, action != .retry || canRetry {
                Button(action.title) { onAction(action) }
                    .buttonStyle(.bordered).controlSize(.small)
                    .padding(.leading, 38)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.7))
        .accessibilityElement(children: .contain)
    }
}

struct RecoveryNotice_Previews: PreviewProvider {
    static var previews: some View {
        VStack(spacing: 12) {
            RecoveryNotice(issue: .present(URLError(.notConnectedToInternet)), canRetry: true, onAction: { _ in })
            RecoveryNotice(issue: .present(WorkerError.signInRequired), onAction: { _ in })
            RecoveryNotice(issue: .present(WorkerError.incompleteResponse), canRetry: true, onAction: { _ in })
            RecoveryNotice(issue: .stopped)
        }.padding(20).frame(width: 480).preferredColorScheme(.dark)
    }
}

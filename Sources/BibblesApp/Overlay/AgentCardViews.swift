import AppKit
import ImageIO
import SwiftUI

/// Colours shared by the agent result in the island, the chat and the task history.
enum AgentCardStyle {
    static let green = Color(red: 0.133, green: 0.773, blue: 0.545)
    static let amber = Color(red: 1.0, green: 0.706, blue: 0.29)
    static let red = Color(red: 1.0, green: 0.42, blue: 0.48)
    static let gray = Color.white.opacity(0.45)

    static func tint(_ status: AgentTaskCard.Status) -> Color {
        switch status {
        case .done: return green
        case .stopped, .waiting, .handedOver: return amber
        case .cancelled: return gray
        case .failed: return red
        }
    }

    /// W / Win / Paid… green, D / Pending… amber, L / Loss / Unpaid… red.
    static func cellColor(_ value: String) -> Color? {
        let word = value.trimmingCharacters(in: .whitespaces).lowercased()
        if ["w", "win", "won", "yes", "done", "paid", "pass", "passed", "up", "open", "✓", "✅"].contains(word) { return green }
        if ["d", "draw", "drawn", "pending", "maybe", "partial", "waiting"].contains(word) { return amber }
        if ["l", "loss", "lost", "no", "fail", "failed", "down", "closed", "unpaid", "overdue", "✗", "❌"].contains(word) { return red }
        return nil
    }
}

/// The result's app icon (Excel, Safari…), or a letter tile when the Mac doesn't have it.
struct AgentAppIcon: View {
    let card: AgentTaskCard
    var size: CGFloat = 36

    var body: some View {
        Group {
            if card.status == .cancelled {
                tile(Image(systemName: "xmark").font(.system(size: size * 0.38, weight: .bold)), color: Color.white.opacity(0.14))
            } else if let icon = card.appIcon {
                Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                tile(Text(String((card.app ?? "B").prefix(1)).uppercased())
                        .font(.system(size: size * 0.44, weight: .heavy, design: .rounded)),
                     color: BibblesStyle.accent.opacity(0.35))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func tile<Content: View>(_ content: Content, color: Color) -> some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(color)
            .overlay(content.foregroundStyle(.white))
    }
}

/// "Done" / "Stopped" / "Cancelled" in its colour.
struct AgentStatusChip: View {
    let status: AgentTaskCard.Status

    var body: some View {
        Text(status.label)
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundStyle(AgentCardStyle.tint(status))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(AgentCardStyle.tint(status).opacity(0.16)))
            .fixedSize()
    }
}

/// A small table preview: header in the accent colour, status words coloured.
struct AgentTablePreview: View {
    let table: AgentTaskCard.Table
    var columns = 5
    var fontSize: CGFloat = 12

    var body: some View {
        let count = min(columns, table.header.count)
        VStack(alignment: .leading, spacing: 0) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 0) {
                GridRow {
                    ForEach(0..<count, id: \.self) { column in
                        Text(table.header[column].uppercased())
                            .font(.system(size: fontSize - 2, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(BibblesStyle.accentDeep)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 5)
                Divider().overlay(Color.white.opacity(0.12))
                ForEach(Array(table.body.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(0..<count, id: \.self) { column in
                            let value = column < row.count ? row[column] : ""
                            let color = AgentCardStyle.cellColor(value)
                            Text(value)
                                .font(.system(size: fontSize, weight: color == nil ? .regular : .bold))
                                .foregroundStyle(color ?? Color.white.opacity(0.88))
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, 5)
                    Divider().overlay(Color.white.opacity(0.06))
                }
            }
            if table.totalRows > table.body.count {
                Text("+ \(table.totalRows - table.body.count) more rows in the sheet")
                    .font(.system(size: fontSize - 1.5))
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.top, 6)
            }
        }
    }
}

extension Notification.Name {
    /// Resume on a "Needs you" card: the task waiting for a code carries on.
    static let bibblesResumeAgentTask = Notification.Name("BibblesResumeAgentTask")
}

/// The agent's reply in the chat: what came out, a table preview, the steps on demand.
struct AgentResultCardView: View {
    let card: AgentTaskCard
    /// The chat reply holding the card (Resume names it).
    var messageID: UUID? = nil
    @State private var showSteps = false
    /// Show table is finding, opening or making the sheet again.
    @State private var opening = false
    /// What Show table did ("made again from this chat").
    @State private var openNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Text("Agent task")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(BibblesStyle.accentDeep)
                Text("·").foregroundStyle(.white.opacity(0.3))
                Text(card.status == .done ? "Done" + (card.seconds.map { " in " + AgentTaskCard.duration($0) } ?? "") : card.status.label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(AgentCardStyle.tint(card.status))
            }
            HStack(alignment: .center, spacing: 12) {
                AgentAppIcon(card: card, size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(card.headline)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    if !card.detail.isEmpty {
                        Text(card.detail)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
            }
            if let table = card.table, !table.body.isEmpty {
                AgentTablePreview(table: table)
                    .padding(.top, 2)
            }
            if showSteps, !card.steps.isEmpty {
                AgentStepList(steps: card.steps, fontSize: 12.5)
            }
            HStack(spacing: 8) {
                if !card.steps.isEmpty {
                    chip((showSteps ? "▾ " : "▸ ") + "\(card.steps.count) step\(card.steps.count == 1 ? "" : "s")") {
                        withAnimation(.easeOut(duration: 0.15)) { showSteps.toggle() }
                    }
                }
                if !card.sources.isEmpty {
                    Text("Sources: " + card.sources.joined(separator: ", "))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if card.status == .waiting {
                    chip("Resume", primary: true) {
                        NotificationCenter.default.post(name: .bibblesResumeAgentTask, object: nil,
                                                        userInfo: messageID.map { ["message": $0] })
                    }
                } else if let title = card.revealTitle, card.status != .cancelled {
                    if opening {
                        ProgressView().controlSize(.small)
                    }
                    chip(opening ? "Opening…" : title, primary: true) { reveal() }
                        .disabled(opening)
                }
            }
            if let openNote {
                Text(openNote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The sheet if it's open, the saved copy, else the table made again from this chat.
    private func reveal() {
        #if BIBBLES_DEVELOPER
        if card.tableToRebuild != nil {
            opening = true
            openNote = nil
            Task { @MainActor in
                let outcome = await ScreenTableReopen.show(card)
                opening = false
                openNote = outcome.note
            }
            return
        }
        #endif
        card.reveal()
    }

    private func chip(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(primary ? Color.white : Color.white.opacity(0.85))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(primary ? AnyShapeStyle(LinearGradient(
                    colors: [BibblesStyle.accent, BibblesStyle.accentSecondary], startPoint: .leading, endPoint: .trailing))
                    : AnyShapeStyle(Color.white.opacity(0.07))))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Ticked steps with how long each took.
struct AgentStepList: View {
    let steps: [AgentTaskCard.Step]
    var fontSize: CGFloat = 13

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                HStack(spacing: 8) {
                    Image(systemName: step.done ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: fontSize - 1))
                        .foregroundStyle(step.done ? AgentCardStyle.green : Color.white.opacity(0.3))
                    Text(step.text)
                        .font(.system(size: fontSize))
                        .foregroundStyle(.white.opacity(step.done ? 0.9 : 0.45))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if let seconds = step.seconds {
                        Text(AgentTaskCard.duration(seconds))
                            .font(.system(size: fontSize - 1.5).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }
            }
        }
    }
}

/// Small previews of the files an action is about to send (a photo to post, an attachment), so the
/// user sees exactly what goes out before saying "Do it". Photos show the picture; other files their icon.
struct AgentFileThumbnails: View {
    let files: [URL]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(files.prefix(4), id: \.self) { file in
                VStack(spacing: 4) {
                    Image(nsImage: Self.preview(of: file))
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                    Text(file.lastPathComponent)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(width: 72)
                }
            }
            if files.count > 4 {
                Text("+\(files.count - 4)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sends " + files.map(\.lastPathComponent).joined(separator: ", "))
    }

    /// A small, rotated-right picture for photos (read at thumbnail size, not the whole file); the
    /// file's icon otherwise.
    static func preview(of file: URL) -> NSImage {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 256]
        if let source = CGImageSourceCreateWithURL(file as CFURL, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        }
        return NSWorkspace.shared.icon(forFile: file.path)
    }
}

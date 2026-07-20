//! The right column: recorded sessions with view / CSV / report / delete.

import FrameKit
import SwiftUI

struct SessionsPanel: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                Text("Sessions").fsPanelTitle()
                    .padding(.bottom, 5)

                if model.sessions.isEmpty {
                    Text("No recorded sessions yet.")
                        .font(FS.sans(13))
                        .foregroundStyle(FS.muted)
                } else {
                    ForEach(model.sessions) { session in
                        SessionCard(session: session, model: model)
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 280)
        .fsCard()
    }
}

private struct SessionCard: View {
    let session: SessionMeta
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(session.package)
                    .font(FS.sans(12.5, .medium))
                    .foregroundStyle(FS.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(session.package)
                Spacer(minLength: 4)
                Text(session.avgFps.map { String(format: "%.1f fps", $0) } ?? Fmt.dash)
                    .font(FS.mono(14))
                    .foregroundStyle(FS.accent)
                    .fixedSize()
            }

            Text(metaLine)
                .font(FS.sans(11))
                .foregroundStyle(FS.faint)
                .padding(.top, 5)
                .padding(.bottom, 10)

            HStack(spacing: 6) {
                action("View") { model.view(session: session) }
                action("CSV") { model.exportCSV(session: session) }
                action("Report") { model.exportReport(session: session) }
                action("Delete", danger: true) { model.delete(session: session) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fsCard(FS.surface2, radius: FS.radiusSm)
    }

    private var metaLine: String {
        var s = "\(Fmt.date(session.startedAt)) · \(session.sampleCount) samples"
        if let d = session.durationSec { s += " · \(d)s" }
        return s
    }

    private func action(_ title: String, danger: Bool = false,
                        _ run: @escaping () -> Void) -> some View {
        SessionActionButton(title: title, danger: danger, action: run)
    }
}

private struct SessionActionButton: View {
    let title: String
    var danger: Bool
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(FS.sans(11))
                .foregroundStyle(hover ? (danger ? FS.bad : FS.accent) : FS.muted)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(hover ? (danger ? FS.bad.opacity(0.5) : FS.accent2) : FS.border,
                                      lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

import AppKit
import SwiftUI

/// The toolbar indicator of a running fetch, pull or push: a ring that fills when git reports a percentage, a
/// spinner otherwise.
struct RemoteOperationIndicator: View {
    let operation: RemoteOperation?
    var leading: CGFloat = 0

    var body: some View {
        Group {
            if let fraction = operation?.progress?.fraction {
                ZStack {
                    Circle().stroke(.secondary.opacity(0.25), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: max(0.02, fraction))
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.1), value: fraction)
                }
                .frame(width: 14, height: 14)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.leading, leading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Opened by clicking a busy Fetch, Pull or Push button: phase, progress, Cancel and the log.
struct RemoteOperationPopover: View {
    let operation: RemoteOperation
    let onShowLog: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            HStack(alignment: .firstTextBaseline) {
                Text(operation.label).appFont(.body, .semibold)
                Spacer(minLength: Spacing.m)
                if let remote = operation.remote {
                    Text(remote)
                        .appFont(.caption, design: .monospaced)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if let fraction = operation.progress?.fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView().progressViewStyle(.linear)
            }

            Text(detail)
                .appFont(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: Spacing.m) {
                Button("Show Log", action: onShowLog)
                    .glassButtonStyle()
                    .pointingHandCursor()
                Spacer(minLength: Spacing.m)
                Button(operation.cancelledByUser ? "Cancelling…" : "Cancel") { operation.cancel() }
                    .glassButtonStyle(prominent: true)
                    .disabled(!operation.canCancel || operation.cancelledByUser)
                    .pointingHandCursor(operation.canCancel && !operation.cancelledByUser)
                    .help(cancelHelp)
            }
            .controlSize(.small)
        }
        .padding(Spacing.xl)
        .frame(width: 300)
    }

    /// "Writing objects · 9 of 20 · 5.73 MiB/s", or what git last said (such as a hook) when it reports no counts.
    private var detail: String {
        if !operation.canCancel { return "Merging the fetched commits…" }
        guard let p = operation.progress else {
            return operation.statusLine ?? "Waiting for the remote…"
        }
        var parts = [p.phase]
        if let current = p.current, let total = p.total {
            parts.append("\(current.formatted()) of \(total.formatted())")
        } else if let current = p.current {
            parts.append(current.formatted())
        }
        if let rate = p.throughput { parts.append(rate) }
        return parts.joined(separator: " · ")
    }

    private var cancelHelp: String {
        if !operation.canCancel { return "The pull is merging locally and can't be stopped safely now." }
        if operation.action == .push { return "Stop the push (⌘.). Commits already sent may have reached the remote." }
        return "Stop \(operation.title.lowercased()) (⌘.)"
    }
}

/// The full, redacted output of a fetch, pull or push.
struct RemoteLogSheet: View {
    let log: RemoteOperationLog
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            HStack(alignment: .firstTextBaseline) {
                Text(log.title).appFont(.title, .semibold)
                Spacer()
                Text(log.startedAt, style: .time)
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            }
            ScrollView([.vertical, .horizontal]) {
                Text(log.text)
                    .appFont(.caption, design: .monospaced)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(Spacing.l)
            }
            .frame(minHeight: 240, maxHeight: 420)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: Radius.control))
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log.text, forType: .string)
                }
                .glassButtonStyle()
                .pointingHandCursor()
                Spacer()
                Button("Done") { dismiss() }
                    .glassButtonStyle(prominent: true)
                    .keyboardShortcut(.defaultAction)
                    .pointingHandCursor()
            }
        }
        .padding(Spacing.huge + Spacing.xs)
        .frame(width: 620)
        .escapeToClose { dismiss() }
    }
}

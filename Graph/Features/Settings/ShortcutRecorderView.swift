import AppKit
import SwiftUI

/// Interactive shortcut recorder pill for configuring the global Quick Commit hotkey.
struct ShortcutRecorderView: View {
    @Binding var shortcut: GlobalShortcut
    var onChange: (GlobalShortcut) -> Void

    @State private var isRecording = false
    @State private var hostWindow: NSWindow?
    @State private var keyMonitor: Any?
    @State private var resignObserver: NSObjectProtocol?

    var body: some View {
        HStack(spacing: Spacing.s) {
            Button {
                if isRecording { stopRecording() } else { startRecording() }
            } label: {
                Text(isRecording ? "Type shortcut…" : shortcut.displayString)
                    .appFont(.control, .medium, design: isRecording ? .default : .monospaced)
                    .foregroundStyle(isRecording ? Palette.accent : .primary)
                    .padding(.horizontal, Spacing.l)
                    .padding(.vertical, Spacing.xs)
                    .frame(minWidth: 112)
                    .background(
                        RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                            .fill(isRecording ? Palette.accent.opacity(0.14) : Color.secondary.opacity(0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                            .strokeBorder(isRecording ? Palette.accent : Color.secondary.opacity(0.25), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .help("Click, then press a key combination with ⌘, ⌥, or ⌃. Press Esc to cancel.")
            .accessibilityLabel("Quick Commit global shortcut")
            .accessibilityValue(isRecording ? "Recording shortcut" : shortcut.displayString)
            .background(ShortcutHostWindowReader(
                window: $hostWindow,
                isRecording: isRecording,
                onClickOutside: stopRecording
            ))

            if shortcut != .defaultQuickCommit {
                Button("Reset") {
                    stopRecording()
                    shortcut = .defaultQuickCommit
                    onChange(.defaultQuickCommit)
                }
                .glassButtonStyle()
                .controlSize(.small)
                .pointingHandCursor()
                .accessibilityLabel("Reset Quick Commit shortcut to default")
            }
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        stopRecording()
        let activeWindow = hostWindow ?? NSApp.keyWindow
        isRecording = true

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Only intercept key presses directed at the Settings window hosting this recorder.
            if let activeWindow, event.window !== activeWindow {
                stopRecording()
                return event
            }
            // Esc cancels recording without modifying the current shortcut.
            if event.keyCode == 53 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                stopRecording()
                return nil
            }
            if let recorded = GlobalShortcut.from(event: event) {
                shortcut = recorded
                stopRecording()
                onChange(recorded)
                return nil
            }
            NSSound.beep()
            return nil
        }

        if let activeWindow {
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: activeWindow,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    stopRecording()
                }
            }
        }
    }

    private func stopRecording() {
        isRecording = false
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
    }
}

struct ShortcutHostWindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?
    var isRecording: Bool
    var onClickOutside: () -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onWindowChange = { next in
            if window !== next {
                window = next
            }
        }
        return view
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {
        nsView.onClickOutside = onClickOutside
        nsView.setRecording(isRecording)
    }

    static func dismantleNSView(_ nsView: ReaderView, coordinator: ()) {
        nsView.setRecording(false)
        nsView.onWindowChange = nil
        nsView.onClickOutside = nil
    }

    final class ReaderView: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?
        var onClickOutside: (() -> Void)?
        private var mouseMonitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onWindowChange?(self.window)
            }
        }

        func setRecording(_ recording: Bool) {
            if !recording {
                if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
                mouseMonitor = nil
                return
            }
            guard mouseMonitor == nil else { return }
            let startedAt = ProcessInfo.processInfo.systemUptime
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, ProcessInfo.processInfo.systemUptime - startedAt > 0.15 else { return event }
                // The button handles its own click; cancelling here would make its action start recording again.
                if event.window === self.window,
                   self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    return event
                }
                self.onClickOutside?()
                return event
            }
        }

        deinit {
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        }
    }
}

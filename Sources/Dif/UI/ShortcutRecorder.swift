import AppKit
import SwiftUI

struct ShortcutRecorder: NSViewRepresentable {
    var commandID: String
    var binding: KeyboardBinding
    var onCapture: (KeyboardBinding) -> Void
    static var isRecording: Bool { Button.active != nil }

    final class Button: NSButton {
        static weak var active: Button?
        var onCapture: ((KeyboardBinding) -> Void)?
        private var monitor: Any?
        private var previousTitle = ""

        override var acceptsFirstResponder: Bool { true }

        @objc func beginRecording() {
            Self.active?.stopRecording()
            Self.active = self
            previousTitle = title
            showLabel(L("Press shortcut…", "请按快捷键…"), color: Palette.accent)
            window?.makeFirstResponder(self)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
                guard let self else { return event }
                if event.type != .keyDown {
                    MainActor.assumeIsolated { self.stopRecording() }
                    return event
                }
                let key = event.charactersIgnoringModifiers
                let flags = event.modifierFlags
                let cancelled = event.keyCode == 53
                MainActor.assumeIsolated {
                    self.stopRecording()
                    if !cancelled, let key {
                        self.onCapture?(KeyboardBinding(key: key, modifiers: flags))
                    }
                }
                return nil
            }
        }

        override func resignFirstResponder() -> Bool {
            stopRecording()
            return super.resignFirstResponder()
        }

        func stopRecording() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if Self.active === self { Self.active = nil; showLabel(previousTitle, color: Palette.textSecondary) }
        }

        func showLabel(_ text: String, color: NSColor) {
            attributedTitle = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 12 * UI.scale, weight: .medium), .foregroundColor: color
            ])
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stopRecording() }
            super.viewWillMove(toWindow: newWindow)
        }

        deinit { MainActor.assumeIsolated { stopRecording() } }
    }

    func makeNSView(context: Context) -> Button {
        let button = Button()
        button.isBordered = false
        button.controlSize = .small
        button.target = button
        button.action = #selector(Button.beginRecording)
        return button
    }

    func updateNSView(_ button: Button, context: Context) {
        button.onCapture = onCapture
        button.identifier = NSUserInterfaceItemIdentifier(commandID)
        if Button.active !== button {
            button.showLabel(binding.label.isEmpty ? L("Record…", "录制…") : binding.label, color: Palette.textSecondary)
        }
        button.setAccessibilityLabel(L("Shortcut: \(button.title). Click to record", "快捷键：\(button.title)，点击录制"))
    }
}

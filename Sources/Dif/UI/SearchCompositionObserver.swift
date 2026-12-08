import AppKit

/// 输入法更新 marked text 时不一定发送 NSControl 的文字变化通知，直接观察编辑器存储。
@MainActor
final class SearchCompositionObserver: NSObject {
    private weak var field: NSTextField?
    private let onChange: (String) -> Void
    private var readScheduled = false

    init(onChange: @escaping (String) -> Void) { self.onChange = onChange }

    func attach(to field: NSTextField) {
        detach()
        self.field = field
        if let storage = (field.currentEditor() as? NSTextView)?.textStorage {
            NotificationCenter.default.addObserver(self, selector: #selector(storageChanged),
                                                   name: NSTextStorage.didProcessEditingNotification, object: storage)
        }
        scheduleRead()
    }

    func detach() {
        NotificationCenter.default.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: nil)
        field = nil
    }

    @objc private func storageChanged(_ notification: Notification) { scheduleRead() }

    private func scheduleRead() {
        guard !readScheduled else { return }
        readScheduled = true
        // 等输入法完成当前编辑事务后再读；不能在 textStorage 处理编辑时回写 SwiftUI。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.readScheduled = false
            guard let editor = self.field?.currentEditor() as? NSTextView else { return }
            self.onChange(editor.string)
        }
    }
}

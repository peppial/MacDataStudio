import AppKit

/// Plain-text SQL view that lets its controller take over keys while the completion popup is open.
final class SQLTextView: NSTextView {
    /// Gets first pick of editing commands (arrows, Return, Tab, Esc); true means handled.
    var commandHandler: ((Selector) -> Bool)?
    /// ⌃Space, or Esc/F5 while the popup is closed.
    var onCompletionRequest: (() -> Void)?
    /// Focus loss, window move/resize/deactivation, removal from the window: the popup must close.
    var onDismiss: (() -> Void)?

    private static let windowEvents: [Notification.Name] = [
        NSWindow.didResignKeyNotification, NSWindow.willMoveNotification, NSWindow.didResizeNotification,
    ]

    override func doCommand(by selector: Selector) {
        if commandHandler?(selector) == true { return }
        super.doCommand(by: selector)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49, event.modifierFlags.intersection([.control, .command, .option, .shift]) == .control {
            onCompletionRequest?()
            return
        }
        super.keyDown(with: event)
    }

    /// Esc/F5 (`cancelOperation:` calls this directly): our popup instead of AppKit's dictionary-word completion.
    override func complete(_ sender: Any?) { onCompletionRequest?() }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onDismiss?() }
        return ok
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        onDismiss?()
        if let w = window {
            for n in Self.windowEvents { NotificationCenter.default.removeObserver(self, name: n, object: w) }
        }
        if let w = newWindow {
            for n in Self.windowEvents {
                NotificationCenter.default.addObserver(self, selector: #selector(windowEvent), name: n, object: w)
            }
        }
        super.viewWillMove(toWindow: newWindow)
    }

    @objc private func windowEvent(_ n: Notification) { onDismiss?() }
}

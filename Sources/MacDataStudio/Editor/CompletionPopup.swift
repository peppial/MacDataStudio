import AppKit
import DataStudioCore

/// Completion list in a borderless child panel that never takes key focus: the text view keeps typing.
@MainActor
final class CompletionPopup: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    /// Always draws the selection in the accent color, though its window is never key.
    private final class RowView: NSTableRowView {
        override var isEmphasized: Bool { get { true } set {} }
    }

    private let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let table = NSTableView()
    private var items: [CompletionItem] = []
    var onAccept: ((CompletionItem) -> Void)?

    private static let width: CGFloat = 420
    private static let maxRows = 10
    private static let font = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

    var isVisible: Bool { panel.isVisible }
    var selectedItem: CompletionItem? { items.indices.contains(table.selectedRow) ? items[table.selectedRow] : nil }

    override init() {
        super.init()
        panel.isReleasedWhenClosed = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = true
        for (id, w) in [("label", 250.0), ("detail", 150.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.width = w
            table.addTableColumn(c)
        }
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 18
        table.intercellSpacing = NSSize(width: 6, height: 0)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        panel.contentView = scroll
    }

    /// `caret` is in screen coordinates (from `firstRect(forCharacterRange:)`); the list goes below it, or above near the screen bottom.
    func show(_ items: [CompletionItem], under caret: NSRect, parent: NSWindow) {
        self.items = items
        table.reloadData()
        table.selectRowIndexes([0], byExtendingSelection: false)
        table.scrollRowToVisible(0)
        let h = CGFloat(min(items.count, Self.maxRows)) * table.rowHeight + 2
        var frame = NSRect(x: caret.minX - 4, y: caret.minY - h - 2, width: Self.width, height: h)
        if let screen = parent.screen?.visibleFrame {
            if frame.minY < screen.minY { frame.origin.y = caret.maxY + 2 }
            frame.origin.x = min(frame.minX, screen.maxX - Self.width)
        }
        panel.setFrame(frame, display: true)
        if panel.parent !== parent {
            panel.parent?.removeChildWindow(panel)
            parent.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    func close() {
        guard panel.isVisible || panel.parent != nil else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func move(by delta: Int) {
        guard !items.isEmpty else { return }
        let row = min(max(table.selectedRow + delta, 0), items.count - 1)
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func doubleClicked() {
        if let item = selectedItem { onAccept?(item) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { RowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier else { return nil }
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let c = NSTableCellView()
            c.identifier = id
            let f = NSTextField(labelWithString: "")
            f.lineBreakMode = .byTruncatingTail
            f.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(f)
            c.textField = f
            NSLayoutConstraint.activate([
                f.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                f.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
                f.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()
        let item = items[row]
        if id.rawValue == "label" {
            cell.textField?.stringValue = item.label
            cell.textField?.font = Self.font
            cell.textField?.textColor = .labelColor
        } else {
            cell.textField?.stringValue = item.detail.isEmpty ? "\(item.kind)" : "\(item.kind) · \(item.detail)"
            cell.textField?.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            cell.textField?.textColor = .secondaryLabelColor
        }
        return cell
    }
}

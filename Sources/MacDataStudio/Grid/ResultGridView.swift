import SwiftUI
import AppKit
import DBClient
import DataStudioCore

/// Read-only grid over an NSTableView. Built once per result; the owner gives it a new `.id` to show another one.
struct ResultGridView: NSViewRepresentable {
    let result: ResultSet

    func makeCoordinator() -> Coordinator { Coordinator(result) }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator
        let table = GridTableView()
        table.dataSource = c; table.delegate = c
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.copyHandler = { [weak c] in c?.copy() }
        let font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        table.rowHeight = ceil(font.boundingRectForFont.height) + 4
        for (i, m) in result.columns.enumerated() {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(i)))
            col.title = m.name
            col.headerToolTip = m.typeName
            col.width = 140; col.minWidth = 30
            col.resizingMask = .userResizingMask
            let cell = NSTextFieldCell()
            cell.font = font; cell.lineBreakMode = .byTruncatingTail; cell.usesSingleLineMode = true
            col.dataCell = cell
            table.addTableColumn(col)
        }
        c.table = table
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        return scroll
    }

    func updateNSView(_ v: NSScrollView, context: Context) {}

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let result: ResultSet
        weak var table: NSTableView?
        init(_ r: ResultSet) { result = r }

        func numberOfRows(in tableView: NSTableView) -> Int { result.rows.count }

        func tableView(_ t: NSTableView, objectValueFor col: NSTableColumn?, row: Int) -> Any? {
            guard let col, let i = Int(col.identifier.rawValue) else { return nil }
            switch result.rows[row][i] {
            case .null:
                return NSAttributedString(string: "NULL", attributes: [.foregroundColor: NSColor.secondaryLabelColor,
                    .font: NSFontManager.shared.convert(NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular), toHaveTrait: .italicFontMask)])
            case .text(let s): return oneLine(s)
            case .bytes(let d): return bytesSummary(d)
            }
        }

        func tableView(_ t: NSTableView, toolTipFor cell: NSCell, rect: NSRectPointer, tableColumn col: NSTableColumn?, row: Int, mouseLocation: NSPoint) -> String {
            guard let col, let i = Int(col.identifier.rawValue) else { return "" }
            switch result.rows[row][i] {
            case .null: return "NULL"
            case .text(let s): return tooltipText(s)
            case .bytes(let d): return bytesSummary(d)
            }
        }

        func copy() {
            guard let table, !table.selectedRowIndexes.isEmpty else { return }
            let text = tsv(columns: result.columns.map(\.name), rows: table.selectedRowIndexes.map { result.rows[$0] })
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}

/// Routes the standard Copy action (⌘C) to the grid.
final class GridTableView: NSTableView {
    var copyHandler: (() -> Void)?
    @objc func copy(_ sender: Any?) { copyHandler?() }
}

import SwiftUI
import AppKit
import DBClient
import DataStudioCore
import os
let dbgLog = Logger(subsystem: "com.peppial.MacDataStudio", category: "griddebug") // TEMP

/// Grid over an NSTableView: read-only, or editable when given `editing`. Built once per result; the owner gives it
/// a new `.id` to show another one (or to redraw after changing `editing` itself, e.g. Revert).
struct ResultGridView: NSViewRepresentable {
    let result: ResultSet
    var editing: GridEditing? = nil
    /// Current sort, shown as the header indicator.
    var sort: (column: String, ascending: Bool)? = nil
    /// Header clicks (by column name); nil leaves headers inert.
    var onHeaderClick: ((String) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(result, editing: editing, onHeaderClick: onHeaderClick) }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator
        let table = GridTableView()
        table.dataSource = c; table.delegate = c
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.copyHandler = { [weak c] in c?.copyRows() }
        table.endEditingHandler = { [weak c] in c?.endEditing(row: $0, position: $1) }
        table.rowHeight = ceil(Coordinator.font.boundingRectForFont.height) + 4
        for (i, m) in result.columns.enumerated() {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(i)))
            col.title = m.name
            col.headerToolTip = m.typeName
            col.width = 140; col.minWidth = 30
            col.resizingMask = .userResizingMask
            let cell = NSTextFieldCell()
            cell.font = Coordinator.font; cell.lineBreakMode = .byTruncatingTail; cell.usesSingleLineMode = true
            cell.isEditable = editing != nil // a new NSTextFieldCell is not editable: editColumn (double-click) is then a no-op
            col.dataCell = cell
            table.addTableColumn(col)
            if let sort, sort.column == m.name {
                table.setIndicatorImage(NSImage(named: sort.ascending ? "NSAscendingSortIndicator" : "NSDescendingSortIndicator"), in: col)
            }
        }
        let menu = NSMenu()
        menu.delegate = c
        table.menu = menu
        c.table = table
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        return scroll
    }

    func updateNSView(_ v: NSScrollView, context: Context) {}

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        static let font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        static let italic = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        let result: ResultSet
        let editing: GridEditing?
        let onHeaderClick: ((String) -> Void)?
        weak var table: NSTableView?
        /// The cell whose field editor is open: it shows its raw text (empty for NULL) instead of the display form.
        private var editingCell: (row: Int, column: Int)?

        init(_ r: ResultSet, editing: GridEditing?, onHeaderClick: ((String) -> Void)?) {
            result = r; self.editing = editing; self.onHeaderClick = onHeaderClick
        }

        private func value(_ row: Int, _ column: Int) -> Value? {
            editing.map { $0.edits.value(row: row, column: column) } ?? result.rows[row][column]
        }

        func numberOfRows(in tableView: NSTableView) -> Int { editing?.edits.rowCount ?? result.rows.count }

        func tableView(_ t: NSTableView, objectValueFor col: NSTableColumn?, row: Int) -> Any? {
            guard let col, let i = Int(col.identifier.rawValue) else { return nil }
            let v = value(row, i)
            if let e = editingCell, e.row == row, e.column == i {
                if case .text(let s)? = v { return s }
                return ""
            }
            let deleted = editing?.edits.state(row: row) == .deleted
            func dim(_ s: String) -> NSAttributedString {
                var a: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.secondaryLabelColor, .font: Self.italic]
                if deleted { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                return NSAttributedString(string: s, attributes: a)
            }
            let text: String
            switch v {
            case nil: return dim("DEFAULT")
            case .null?: return dim("NULL")
            case .text(let s)?: text = oneLine(s)
            case .bytes(let d)?: text = bytesSummary(d)
            }
            guard deleted else { return text }
            return NSAttributedString(string: text, attributes: [.strikethroughStyle: NSUnderlineStyle.single.rawValue, .font: Self.font,
                                                                 .foregroundColor: NSColor.textColor])
        }

        func tableView(_ t: NSTableView, toolTipFor cell: NSCell, rect: NSRectPointer, tableColumn col: NSTableColumn?, row: Int, mouseLocation: NSPoint) -> String {
            guard let col, let i = Int(col.identifier.rawValue) else { return "" }
            switch value(row, i) {
            case nil: return "Server default"
            case .null?: return "NULL"
            case .text(let s)?: return tooltipText(s)
            case .bytes(let d)?: return bytesSummary(d)
            }
        }

        @objc func copyRows() {
            guard let table, !table.selectedRowIndexes.isEmpty else { return }
            let rows = table.selectedRowIndexes.map { r in result.columns.indices.map { value(r, $0) ?? .null } }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(tsv(columns: result.columns.map(\.name), rows: rows), forType: .string)
        }

        // MARK: Editing

        func tableView(_ t: NSTableView, willDisplayCell cell: Any, for col: NSTableColumn?, row: Int) {
            guard let editing, let cell = cell as? NSTextFieldCell, let col, let i = Int(col.identifier.rawValue) else { return }
            let tint: NSColor? = switch editing.edits.state(row: row) {
            case .deleted: .systemRed.withAlphaComponent(0.25)
            case .inserted: .systemGreen.withAlphaComponent(0.25)
            case .edited: editing.edits.isEdited(row: row, column: i) ? .systemYellow.withAlphaComponent(0.35) : nil
            case .clean: nil
            }
            cell.drawsBackground = tint != nil
            cell.backgroundColor = tint ?? .clear
        }

        /// Binary cells, deleted rows and multi-line text (the single-line field would mangle it) are not editable.
        func tableView(_ t: NSTableView, shouldEdit col: NSTableColumn?, row: Int) -> Bool {
            let i = col.flatMap { Int($0.identifier.rawValue) } ?? -1
            dbgLog.notice("shouldEdit row \(row) col \(i) name \(i >= 0 ? self.result.columns[i].name : "-") type \(i >= 0 ? self.result.columns[i].typeName : "-") binary \(i >= 0 ? self.result.columns[i].isBinary : false) value \(String(describing: i >= 0 ? self.value(row, i) : nil)) editingNil \(self.editing == nil) state \(String(describing: self.editing?.edits.state(row: row)))")
            guard let editing, let col, let i = Int(col.identifier.rawValue), !result.columns[i].isBinary,
                  editing.edits.state(row: row) != .deleted else { return false }
            if case .text(let s)? = value(row, i), s.contains(where: \.isNewline) { return false }
            return true
        }

        /// Result column behind a table column position (the user can reorder columns).
        private func dataColumn(_ position: Int) -> Int? {
            guard let table, position >= 0, position < table.numberOfColumns else { return nil }
            return Int(table.tableColumns[position].identifier.rawValue)
        }

        func beginEditing(row: Int, position: Int) { editingCell = dataColumn(position).map { (row, $0) } }

        func endEditing(row: Int, position: Int) {
            guard let e = editingCell, e.row == row, e.column == dataColumn(position) else { return }
            editingCell = nil
            redraw(row)
        }

        func tableView(_ t: NSTableView, setObjectValue object: Any?, for col: NSTableColumn?, row: Int) {
            guard let editing, let col, let i = Int(col.identifier.rawValue) else { return }
            let s = (object as? NSAttributedString)?.string ?? object as? String ?? ""
            switch value(row, i) {
            case .null?, nil: if s.isEmpty || s == "NULL" || s == "DEFAULT" { return } // untouched NULL / default cell
            default: break
            }
            editing.setCell(row: row, column: result.columns[i].name, to: .text(s))
            redraw(row)
        }

        private func redraw(_ row: Int) {
            guard let table, row < table.numberOfRows else { return }
            table.setNeedsDisplay(table.rect(ofRow: row))
        }

        func tableView(_ t: NSTableView, didClick col: NSTableColumn) {
            guard let i = Int(col.identifier.rawValue) else { return }
            onHeaderClick?(result.columns[i].name)
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            menu.autoenablesItems = false
            guard let table else { return }
            let row = table.clickedRow, col = dataColumn(table.clickedColumn)
            let copyValue = menu.addItem(withTitle: "Copy Value", action: #selector(copyValue), keyEquivalent: "")
            copyValue.target = self
            copyValue.isEnabled = row >= 0 && col != nil
            let copyRows = menu.addItem(withTitle: "Copy Rows", action: #selector(copyRows), keyEquivalent: "")
            copyRows.target = self
            copyRows.isEnabled = !table.selectedRowIndexes.isEmpty
            guard let editing else { return }
            menu.addItem(.separator())
            let item = menu.addItem(withTitle: "Set NULL", action: #selector(setNull), keyEquivalent: "")
            item.target = self
            item.isEnabled = row >= 0 && col.map { !result.columns[$0].isBinary } == true && editing.edits.state(row: row) != .deleted
            menu.addItem(withTitle: "Add Row", action: #selector(addRow), keyEquivalent: "").target = self
            let del = menu.addItem(withTitle: "Delete Rows", action: #selector(deleteRows), keyEquivalent: "")
            del.target = self
            del.isEnabled = row >= 0
        }

        @objc private func copyValue() {
            guard let table, table.clickedRow >= 0, let col = dataColumn(table.clickedColumn) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(copyText(value(table.clickedRow, col) ?? .null), forType: .string)
        }

        @objc private func setNull() {
            guard let table, let editing, table.clickedRow >= 0, let col = dataColumn(table.clickedColumn) else { return }
            table.abortEditing()
            editing.setNull(row: table.clickedRow, column: result.columns[col].name)
            redraw(table.clickedRow)
        }

        @objc private func addRow() {
            guard let table, let editing else { return }
            table.abortEditing()
            let row = editing.addRow()
            table.reloadData()
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }

        /// The selection when the clicked row is in it, else the clicked row.
        @objc private func deleteRows() {
            guard let table, let editing, table.clickedRow >= 0 else { return }
            table.abortEditing()
            let rows = table.selectedRowIndexes.contains(table.clickedRow) ? table.selectedRowIndexes : [table.clickedRow]
            editing.deleteRows(rows)
            table.deselectAll(nil)
            table.reloadData()
        }
    }
}

/// Routes the standard Copy action (⌘C) to the grid, and reports which cell's field editor opens and closes.
final class GridTableView: NSTableView {
    var copyHandler: (() -> Void)?
    var endEditingHandler: ((Int, Int) -> Void)?
    @objc func copy(_ sender: Any?) { copyHandler?() }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        dbgLog.notice("mouseDown clicks \(event.clickCount) row \(self.row(at: p)) col \(self.column(at: p))")
        super.mouseDown(with: event)
    }

    override func editColumn(_ column: Int, row: Int, with event: NSEvent?, select: Bool) {
        dbgLog.notice("editColumn \(column) row \(row) cellEditable \(self.preparedCell(atColumn: column, row: row)?.isEditable ?? false)")
        (delegate as? ResultGridView.Coordinator)?.beginEditing(row: row, position: column)
        super.editColumn(column, row: row, with: event, select: select)
    }

    override func textDidEndEditing(_ notification: Notification) {
        let (row, column) = (editedRow, editedColumn)
        super.textDidEndEditing(notification)
        endEditingHandler?(row, column)
    }
}

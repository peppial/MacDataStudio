import SwiftUI
import AppKit
import DataStudioCore

/// Hosts a tab's long-lived text view.
struct SQLEditor: NSViewRepresentable {
    let controller: SQLEditorController

    func makeNSView(context: Context) -> NSScrollView {
        let tv = controller.textView
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return controller.scrollView
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}
}

/// Owns one tab's text view: syncs text to the document, highlights, and drives the completion popup.
/// All offsets are UTF-16 (NSString), matching the tokenizer and `CompletionEngine`.
@MainActor
final class SQLEditorController: NSObject, NSTextViewDelegate {
    private struct EngineKey: Equatable {
        let session: ObjectIdentifier?, generation: Int, flavor: ServerFlavor, database: String?
    }

    unowned let document: EditorDocument
    let scrollView = NSScrollView()
    let textView = SQLTextView()
    private let popup = CompletionPopup()
    /// `statementRanges` of the current text, recomputed once per edit and shared by highlighting and completion.
    private var statements: [Range<Int>] = []
    /// The text ends in an unterminated string/comment that was colored to the end.
    private var spilled = false
    private var engine: (key: EngineKey, engine: CompletionEngine)?
    /// Typed prefix the popup would replace, while it is visible.
    private var replaceRange: Range<Int>?
    /// Between `shouldChangeText` and `textDidChange`: caret moves are part of the edit.
    private var editing = false
    private enum Change { case trigger, deletion, other }
    private var change = Change.other
    private var accepting = false

    static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    static let keywords = Set(Keywords.keywords(for: .mysql) + Keywords.keywords(for: .mariadb)).union(Keywords.reserved)

    init(document: EditorDocument) {
        self.document = document
        super.init()
        let tv = textView
        tv.isRichText = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.font = Self.font
        tv.textColor = .textColor
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        scrollView.documentView = tv
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = true

        tv.string = document.text
        tv.textStorage?.delegate = self
        tv.delegate = self
        if let ts = tv.textStorage { highlight(ts, edited: NSRange(location: 0, length: ts.length)) }

        tv.commandHandler = { [unowned self] in handle($0) }
        tv.onCompletionRequest = { [unowned self] in updateCompletion(open: true) }
        tv.onDismiss = { [unowned self] in closePopup() }
        popup.onAccept = { [unowned self] in accept($0) }
    }

    // MARK: Highlighting

    /// Recolors every statement the edit touches. An unterminated quote or comment already makes its statement run to
    /// the end of the text; `spilled` repaints the tail once more after such a token is closed again.
    private func highlight(_ ts: NSTextStorage, edited: NSRange) {
        let text = ts.string
        statements = statementRanges(text)
        var lo = edited.location, hi = NSMaxRange(edited)
        for r in statements where r.upperBound >= edited.location && r.lowerBound <= NSMaxRange(edited) {
            lo = min(lo, r.lowerBound); hi = max(hi, r.upperBound)
        }
        if spilled { hi = ts.length }
        let target = NSRange(location: lo, length: hi - lo)
        let tokens = tokenize((text as NSString).substring(with: target))
        ts.addAttribute(.foregroundColor, value: NSColor.textColor, range: target)
        for t in tokens {
            guard let color = Self.color(t) else { continue }
            ts.addAttribute(.foregroundColor, value: color, range: NSRange(location: lo + t.range.lowerBound, length: t.range.count))
        }
        spilled = hi == ts.length && tokens.last?.isTerminated == false
    }

    static func color(_ t: Token) -> NSColor? {
        switch t.kind {
        case .word: keywords.contains(t.text.uppercased()) ? .systemBlue : nil
        case .string: .systemRed
        case .number: .systemPurple
        case .comment: .secondaryLabelColor
        case .quotedIdentifier: .systemBrown
        case .variable: .systemTeal
        default: nil
        }
    }

    // MARK: Text view delegate

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        editing = true
        // Typing one word character or `.` opens (or refreshes) the popup; deleting refreshes it; anything else closes it.
        let s = replacementString ?? ""
        let word = s.utf16.count == 1 && (s == "." || s == "_" || s == "$" || s.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains))
        change = accepting ? .other : word ? .trigger : s.isEmpty ? .deletion : .other
        return true
    }

    func textDidChange(_ notification: Notification) {
        editing = false
        document.text = textView.string
        document.app?.scheduleAutosave()
        switch change {
        case .trigger: updateCompletion(open: true)
        case .deletion: updateCompletion(open: false)
        case .other: closePopup()
        }
        change = .other
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !editing, let r = replaceRange else { return }
        let sel = textView.selectedRange()
        if sel.length > 0 || sel.location < r.lowerBound || sel.location > r.upperBound { closePopup() }
    }

    // MARK: Completion

    private func currentEngine() -> CompletionEngine {
        let s = document.session
        let key = EngineKey(session: s.map(ObjectIdentifier.init), generation: s?.schemaGeneration ?? 0,
                            flavor: s?.info?.flavor ?? .mysql, database: document.database)
        if let e = engine, e.key == key { return e.engine }
        let e = CompletionEngine(schema: s?.schema ?? SchemaSnapshot(), flavor: key.flavor, currentDatabase: key.database)
        engine = (key, e)
        return e
    }

    /// Recomputes while the popup is open; `open` also shows it when closed.
    private func updateCompletion(open: Bool) {
        guard open || popup.isVisible else { return }
        let sel = textView.selectedRange()
        guard sel.length == 0, let window = textView.window else { closePopup(); return }
        let r = currentEngine().complete(sql: textView.string, cursor: sel.location, statements: statements)
        guard !r.items.isEmpty else { closePopup(); return }
        replaceRange = r.replaceRange
        let caret = textView.firstRect(forCharacterRange: NSRange(location: r.replaceRange.lowerBound, length: 0), actualRange: nil)
        popup.show(r.items, under: caret, parent: window)
    }

    private func closePopup() {
        replaceRange = nil
        popup.close()
    }

    private func accept(_ item: CompletionItem) {
        guard let r = replaceRange else { return }
        closePopup()
        accepting = true
        // Goes through shouldChangeText/didChangeText, so it is one undoable edit.
        textView.insertText(item.insertText, replacementRange: NSRange(r))
        accepting = false
    }

    private func handle(_ selector: Selector) -> Bool {
        guard popup.isVisible else { return false }
        switch selector {
        case #selector(NSResponder.moveUp(_:)): popup.move(by: -1)
        case #selector(NSResponder.moveDown(_:)): popup.move(by: 1)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            if let item = popup.selectedItem { accept(item) } else { closePopup() }
        case #selector(NSResponder.cancelOperation(_:)): closePopup()
        default: return false
        }
        return true
    }
}

extension SQLEditorController: @preconcurrency NSTextStorageDelegate {
    func textStorage(_ ts: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength: Int) {
        guard mask.contains(.editedCharacters) else { return }
        highlight(ts, edited: range)
    }
}

/// Read-only, highlighted SQL (DDL, edit previews), selectable for copying.
struct ReadOnlySQLView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let tv = SQLTextView()
        tv.isEditable = false
        tv.isRichText = false
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        updateNSView(scroll, context: context)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView, tv.string != text else { return }
        let s = NSMutableAttributedString(string: text, attributes: [.font: SQLEditorController.font, .foregroundColor: NSColor.textColor])
        for t in tokenize(text) {
            if let c = SQLEditorController.color(t) { s.addAttribute(.foregroundColor, value: c, range: NSRange(t.range)) }
        }
        tv.textStorage?.setAttributedString(s)
    }
}

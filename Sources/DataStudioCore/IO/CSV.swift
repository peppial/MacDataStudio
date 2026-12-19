import Foundation

public struct CSVOptions: Sendable {
    public var delimiter: Character = ","
    public var hasHeader = true
    public var emptyIsNull = false
    /// Unquoted fields equal to this become NULL; a quoted `"\N"` stays text.
    public var nullToken: String? = "\\N"
    public init(delimiter: Character = ",", hasHeader: Bool = true, emptyIsNull: Bool = false, nullToken: String? = "\\N") {
        self.delimiter = delimiter; self.hasHeader = hasHeader; self.emptyIsNull = emptyIsNull; self.nullToken = nullToken
    }
}

/// `row` is the 1-based data row (the header is not counted).
public struct CSVParseError: Error, Sendable, LocalizedError {
    public var row: Int
    public var message: String
    public var errorDescription: String? { "Row \(row): \(message)" }
}

/// Streams a CSV file in 64 KB chunks (RFC 4180 quoting; CRLF, LF or CR row ends; UTF-8 BOM stripped).
/// Single pass: iterate once. A bad row ends iteration and sets `error`, so check it afterwards.
/// Blank lines are skipped.
public struct CSVReader: Sequence, Sendable {
    private let state: State
    private let headerRow: [String]?

    public init(url: URL, options: CSVOptions) throws { try self.init(handle: FileHandle(forReadingFrom: url), options: options) }

    init(handle: FileHandle, options: CSVOptions) throws {
        guard let d = options.delimiter.asciiValue else { throw CSVParseError(row: 0, message: "Delimiter must be an ASCII character") }
        let st = State(handle: handle, delimiter: d, options: options)
        state = st
        if options.hasHeader, let h = try st.readRow() {
            headerRow = h.map { if case .text(let s) = $0 { s } else { "" } }
        } else { headerRow = nil }
        st.row = 0
    }

    public func header() -> [String]? { headerRow }
    public var error: CSVParseError? { state.error }

    public func makeIterator() -> Iterator { Iterator(state: state) }

    public struct Iterator: IteratorProtocol {
        let state: State
        public mutating func next() -> [Value]? {
            guard state.error == nil else { return nil }
            do { return try state.readRow() } catch let e as CSVParseError { state.error = e; return nil } catch { state.error = CSVParseError(row: state.row, message: error.localizedDescription); return nil }
        }
    }

    final class State: @unchecked Sendable {
        let handle: FileHandle, delim: UInt8, options: CSVOptions
        var buf: [UInt8] = [], pos = 0, eof = false, started = false
        var row = 0
        var ioError: String?
        var error: CSVParseError?

        init(handle: FileHandle, delimiter: UInt8, options: CSVOptions) { self.handle = handle; delim = delimiter; self.options = options }
        deinit { try? handle.close() }

        private func fill() -> Bool {
            guard !eof else { return false }
            let d: Data
            do { d = try handle.read(upToCount: 1 << 16) ?? Data() } catch { ioError = "Read failed: \(error.localizedDescription)"; eof = true; return false }
            if d.isEmpty { eof = true; return false }
            buf = Array(d); pos = 0
            if !started {
                started = true
                if buf.starts(with: [0xEF, 0xBB, 0xBF]) { pos = 3 }
            }
            return pos < buf.count || fill()
        }
        private func peek() -> UInt8? { pos < buf.count || fill() ? buf[pos] : nil }
        private func next() -> UInt8? { guard let b = peek() else { return nil }; pos += 1; return b }

        func readRow() throws -> [Value]? {
            while let b = peek(), b == 0x0A || b == 0x0D { pos += 1 } // blank lines
            guard peek() != nil else {
                if let m = ioError { throw CSVParseError(row: row + 1, message: m) }
                return nil
            }
            row += 1
            var fields: [Value] = [], cur: [UInt8] = []
            var inQuotes = false, quoted = false
            func finish() throws {
                guard let s = String(bytes: cur, encoding: .utf8) else {
                    throw CSVParseError(row: row, message: "Invalid UTF-8 in field \(fields.count + 1)")
                }
                if quoted { fields.append(.text(s)) }
                else if let t = options.nullToken, s == t { fields.append(.null) }
                else if s.isEmpty && options.emptyIsNull { fields.append(.null) }
                else { fields.append(.text(s)) }
                cur = []; quoted = false
            }
            while true {
                guard let b = next() else {
                    if let m = ioError { throw CSVParseError(row: row, message: m) }
                    if inQuotes { throw CSVParseError(row: row, message: "Unterminated quoted field") }
                    try finish(); return fields
                }
                if inQuotes {
                    if b == 0x22 { if peek() == 0x22 { pos += 1; cur.append(b) } else { inQuotes = false } } else { cur.append(b) }
                } else if b == 0x22 && cur.isEmpty && !quoted { inQuotes = true; quoted = true }
                else if b == delim { try finish() }
                else if b == 0x0A { try finish(); return fields }
                else if b == 0x0D { if peek() == 0x0A { pos += 1 }; try finish(); return fields }
                else if quoted { throw CSVParseError(row: row, message: "Unexpected character after closing quote") }
                else { cur.append(b) }
            }
        }
    }
}

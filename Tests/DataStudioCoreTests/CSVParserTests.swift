import Testing
import Foundation
@testable import DataStudioCore

private func parse(_ bytes: [UInt8], _ o: CSVOptions = CSVOptions()) throws -> (header: [String]?, rows: [[Value]], error: CSVParseError?) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("p-\(UUID().uuidString).csv")
    try Data(bytes).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let r = try CSVReader(url: url, options: o)
    return (r.header(), Array(r), r.error)
}
private func parse(_ s: String, _ o: CSVOptions = CSVOptions()) throws -> (header: [String]?, rows: [[Value]], error: CSVParseError?) {
    try parse(Array(s.utf8), o)
}
private func t(_ s: String) -> Value { .text(s) }

struct CSVParserTests {
    @Test func quotedCommaQuoteAndCRLF() throws {
        let r = try parse("a,b\r\n\"x,y\",\"he said \"\"hi\"\"\"\r\n\"line1\r\nline2\",z\r\n")
        #expect(r.header == ["a", "b"])
        #expect(r.rows == [[t("x,y"), t("he said \"hi\"")], [t("line1\r\nline2"), t("z")]])
    }
    @Test func semicolon() throws {
        let r = try parse("a;b\n1;2\n", CSVOptions(delimiter: ";"))
        #expect(r.header == ["a", "b"]); #expect(r.rows == [[t("1"), t("2")]])
    }
    @Test func nullToken() throws {
        let r = try parse("a,b\n\\N,\"\\N\"\n")
        #expect(r.rows == [[.null, t("\\N")]])
    }
    @Test func emptyIsNull() throws {
        #expect(try parse("a,b\n,x\n", CSVOptions(emptyIsNull: true)).rows == [[.null, t("x")]])
        #expect(try parse("a,b\n,x\n").rows == [[t(""), t("x")]])
    }
    @Test func noHeader() throws {
        let r = try parse("1,2\n", CSVOptions(hasHeader: false))
        #expect(r.header == nil); #expect(r.rows == [[t("1"), t("2")]])
    }
    @Test func bomStrippedAndNoFinalNewline() throws {
        let r = try parse([0xEF, 0xBB, 0xBF] + Array("a,b\n1,2".utf8))
        #expect(r.header == ["a", "b"]); #expect(r.rows == [[t("1"), t("2")]])
    }
    @Test func crOnly() throws {
        let r = try parse("a,b\r1,2\r3,4\r")
        #expect(r.rows == [[t("1"), t("2")], [t("3"), t("4")]])
    }
    @Test func invalidUTF8() throws {
        let r = try parse(Array("a\nok\n".utf8) + [0xFF, 0x0A])
        #expect(r.rows == [[t("ok")]]); #expect(r.error?.row == 2)
    }
    @Test func multiByteAcrossChunks() throws {
        let big = String(repeating: "é🙂", count: 50_000)
        #expect(try parse("a\n\(big)\n").rows == [[t(big)]])
    }
    @Test func junkAfterClosingQuote() throws {
        #expect(try parse("a\n\"abc\"def\n").error?.row == 1)
        #expect(try parse("a,b\n\"abc\",x\n").error == nil)
    }
    @Test func readFailureIsAnError() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("p-\(UUID().uuidString).csv")
        try Data("a\n1\n".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let h = try FileHandle(forReadingFrom: url)
        try h.close()
        let r = try CSVReader(handle: h, options: CSVOptions(hasHeader: false))
        #expect(Array(r).isEmpty)
        #expect(r.error?.message.hasPrefix("Read failed") == true)
    }
    @Test func unterminatedQuote() throws {
        #expect(try parse("a\n\"oops\n").error?.row == 1)
    }
}

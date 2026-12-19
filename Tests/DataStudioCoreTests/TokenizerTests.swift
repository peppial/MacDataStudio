import Testing
@testable import DataStudioCore

private func slice(_ s: String, _ r: Range<Int>) -> String {
    String(decoding: Array(s.utf16)[r], as: UTF16.self)
}

@Suite struct TokenizerTests {
    @Test func kindsAndQuotedText() {
        let toks = tokenize("SELECT `a``b`, 'it''s', \"x\\\"y\", 0x1F, @v, -- c\n 1.5e3 /* d */").filter { $0.kind != .whitespace }
        #expect(toks.map(\.kind) == [.word, .quotedIdentifier, .comma, .string, .comma, .string, .comma, .number, .comma, .variable, .comma, .comment, .number, .comment])
        #expect(toks[1].text == "a`b")
        #expect(toks[3].text == "'it''s'")
        #expect(toks[7].text == "0x1F")
        #expect(toks[12].text == "1.5e3")
    }

    @Test func unterminated() {
        let t = tokenize("SELECT 'abc").last!
        #expect(t.kind == .string)
        #expect(!t.isTerminated)
        #expect(tokenize("/* x").last!.isTerminated == false)
        #expect(tokenize("`a").last!.isTerminated == false)
        #expect(tokenize("'a'").last!.isTerminated)
    }

    @Test func hashAndDoubleDash() {
        #expect(tokenize("# hi\nx").first!.kind == .comment)
        let k = tokenize("--x").map(\.kind)
        #expect(k == [.op, .op, .word])
        #expect(tokenize("-- x").first!.kind == .comment)
        #expect(tokenize("t.c").map(\.kind) == [.word, .dot, .word])
    }

    @Test func utf16Ranges() {
        #expect(tokenize("SELECT '🙂', x").last!.range == 13..<14)
    }

    @Test func splitBasic() {
        let s = "a; b;\n;c"
        #expect(statementRanges(s).map { slice(s, $0) } == ["a", "b", "c"])
        #expect(statementRanges("SELECT ';'; SELECT 2").count == 2)
        #expect(statementRanges("SELECT 1 -- ; x\n; SELECT `;`").count == 2)
        #expect(statementRanges("  \n ").isEmpty)
    }

    @Test func splitDelimiter() {
        let s = "DELIMITER //\nCREATE PROCEDURE p() BEGIN SELECT 1; END//\nDELIMITER ;\nSELECT 2;"
        let r = statementRanges(s)
        #expect(r.count == 2)
        #expect(slice(s, r[0]).contains("SELECT 1; END"))
        #expect(!slice(s, r[0]).contains("DELIMITER"))
        #expect(slice(s, r[1]) == "SELECT 2")
    }

    @Test func cursorStatement() {
        let s = "SELECT 1; SELECT 2"
        #expect(slice(s, statementRange(in: s, at: 18)) == "SELECT 2")
        #expect(slice(s, statementRange(in: s, at: 3)) == "SELECT 1")
        #expect(slice(s, statementRange(in: s, at: 9)) == "SELECT 2")
        #expect(statementRange(in: "  ", at: 1) == 1..<1)
        #expect(slice("a; ", statementRange(in: "a; ", at: 3)) == "a")
    }
}

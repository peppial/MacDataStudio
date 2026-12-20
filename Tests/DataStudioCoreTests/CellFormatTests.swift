import Testing
import Foundation
@testable import DataStudioCore

@Suite struct CellFormatTests {
    @Test func bytes() {
        #expect(bytesSummary(Data([0xAB, 0x01])) == "<2 bytes> 0xAB01")
        #expect(bytesSummary(Data(repeating: 0xFF, count: 20)) == "<20 bytes> 0x" + String(repeating: "FF", count: 16) + "…")
        #expect(bytesSummary(Data()) == "<0 bytes>")
    }

    @Test func lines() {
        #expect(oneLine("a\nb\r\nc\rd") == "a⏎b⏎c⏎d")
        #expect(tooltipText(String(repeating: "x", count: 5), max: 3) == "xxx…")
    }

    @Test func tsvFields() {
        let out = tsv(columns: ["a", "b"], rows: [
            [.null, .text("")],
            [.text("x\ty"), .text("say \"hi\"")],
            [.text("l1\nl2"), .bytes(Data([0xDE, 0xAD]))],
        ])
        #expect(out == "a\tb\n\t\n\"x\ty\"\t\"say \"\"hi\"\"\"\n\"l1\nl2\"\t0xDEAD\n")
    }

    @Test func cellCopy() {
        #expect(copyText(.null) == "")
        #expect(copyText(.text("x\ty \"q\"\nz")) == "x\ty \"q\"\nz")
        #expect(copyText(.bytes(Data(repeating: 0xAB, count: 20))) == "0x" + String(repeating: "AB", count: 20))
    }

    @Test func rerunConfirmation() {
        #expect(!rerunNeedsConfirmation("SELECT 1"))
        #expect(!rerunNeedsConfirmation("-- c\n/* x */ select 1"))
        #expect(rerunNeedsConfirmation("CALL two_results()"))
        #expect(rerunNeedsConfirmation("call p()"))
        #expect(rerunNeedsConfirmation(""))
    }
}

import Foundation
import Testing
@testable import DataStudioCore

private func slices(_ s: String, _ rs: [Range<Int>]) -> [String] {
    rs.map { String(decoding: Array(s.utf16)[$0], as: UTF16.self) }
}

@Suite struct EditorSupportTests {
    @Test func runnableSkipsCommentOnly() {
        let s = "SELECT 1; -- note ;\n/* x */ ;\nSELECT 2; # tail"
        #expect(slices(s, runnableStatementRanges(s)) == ["SELECT 1", "SELECT 2"])
        #expect(runnableStatementRanges("-- only\n/* c */").isEmpty)
        // A leading comment stays part of its statement.
        #expect(slices("-- c\nSELECT 3", runnableStatementRanges("-- c\nSELECT 3")) == ["-- c\nSELECT 3"])
    }

    @Test func runnableKeepsVersionComments() {
        let dump = """
        -- MySQL dump 10.13
        /*!40101 SET NAMES utf8mb4 */;
        /*!40014 SET FOREIGN_KEY_CHECKS=0 */;
        /*M!100616 SET NOTE_VERBOSITY=0 */;
        CREATE TABLE t (id INT);
        /*!50001 CREATE VIEW v AS SELECT 1 */;
        -- Dump completed

        """
        let got = slices(dump, runnableStatementRanges(dump))
        #expect(got.count == 5)
        #expect(got.allSatisfy { !$0.contains("Dump completed") })
        #expect(got[0].hasSuffix("/*!40101 SET NAMES utf8mb4 */"))
    }

    @Test func runAtCaret() {
        func run(_ s: String, _ caret: Int) -> String? {
            runStatementRange(among: runnableStatementRanges(s), at: caret).map { slices(s, [$0])[0] }
        }
        let s = "SELECT 1;\nSELECT 2;"
        #expect(run(s, 9) == "SELECT 1") // just after `;`
        #expect(run(s, 10) == "SELECT 2") // line 2
        #expect(run(s, 0) == "SELECT 1")
        #expect(run(s + "  \n ", 22) == "SELECT 2") // trailing whitespace
        #expect(run("  SELECT 1", 0) == "SELECT 1")
        #expect(run("SELECT 1; -- c", 14) == "SELECT 1") // comment-only tail skipped
        #expect(runStatementRange(among: [], at: 3) == nil)
    }

    @Test func ddlAndUse() {
        #expect(isDDL("/* c */ create table t (id int)"))
        #expect(isDDL("TRUNCATE t") && isDDL("rename table a to b") && isDDL("Alter table t add c int") && isDDL("DROP VIEW v"))
        #expect(!isDDL("SELECT 'CREATE'") && !isDDL("-- DROP\nSELECT 1") && !isDDL(""))
        #expect(useTarget("USE shop") == "shop")
        #expect(useTarget("use `order items`;") == "order items")
        #expect(useTarget("-- c\nUSE `we``ird`") == "we`ird")
        #expect(useTarget("USE") == nil && useTarget("USE a b") == nil && useTarget("USE `open") == nil && useTarget("SELECT 1") == nil)
    }

    /// The statement-scoped overload must match the whole-text `complete`, with offsets mapped back.
    @Test func scopedCompletionMatchesWhole() {
        let e = CompletionEngine(schema: fixtureSchema, flavor: .mysql, currentDatabase: "shop")
        let cases = [
            "SELECT '🙂';\nSELECT '🙂', u.| FROM users u",
            "SELECT '🙂👍', na| FROM users;\nSELECT 1",
            "SELECT 1;\nSELECT * FROM `order items` oi WHERE oi.`my|",
            "SELECT 1;|",
            "SELECT 1; SELECT * FROM users |",
            "  SELECT * FROM us|",
            "|",
        ]
        for c in cases {
            let cursor = c.utf16.distance(from: c.utf16.startIndex, to: c.utf16.firstIndex(of: 124)!)
            let sql = c.replacingOccurrences(of: "|", with: "")
            let scoped = e.complete(sql: sql, cursor: cursor, statements: statementRanges(sql))
            #expect(scoped == e.complete(sql: sql, cursor: cursor), "\(c)")
        }
        // Emoji before the cursor in an earlier statement: the replace range is still the typed prefix in UTF-16.
        let sql = "SELECT '🙂';\nSELECT '🙂', na FROM users"
        let r = e.complete(sql: sql, cursor: 28, statements: statementRanges(sql))
        #expect(r.replaceRange == 26..<28)
        #expect(r.items.first?.label == "name")
    }

    @Test func tabStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tabs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TabStore(directory: dir)
        #expect(try store.load().isEmpty)
        let tabs = [SavedTab(id: UUID(), profileID: UUID(), database: "shop", fileURL: URL(fileURLWithPath: "/tmp/a.sql")),
                    SavedTab(id: UUID())]
        try store.saveIndex(tabs)
        try store.saveText("SELECT '🙂'", of: tabs[0].id)
        #expect(try store.load() == tabs)
        #expect(store.text(of: tabs[0].id) == "SELECT '🙂'")
        #expect(store.text(of: tabs[1].id) == "")
        store.delete(tabs[0].id)
        #expect(store.text(of: tabs[0].id) == "")
    }
}

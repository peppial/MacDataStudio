import Testing
import Foundation
@testable import DataStudioCore

@Suite struct EditSQLTests {
    func ref(_ t: String) -> TableRef { TableRef(database: "shop", table: t) }

    @Test func update() {
        #expect(editStatements([.update(key: ["id": .text("7")], set: ["name": .text("O'Brien")])], table: ref("users"), noBackslashEscapes: false)
            == ["UPDATE `shop`.`users` SET `name` = 'O''Brien' WHERE `id` = '7' LIMIT 1"])
    }
    @Test func insert() {
        #expect(editStatements([.insert(["my col": .null])], table: ref("order items"), noBackslashEscapes: false)
            == ["INSERT INTO `shop`.`order items` (`my col`) VALUES (NULL)"])
    }
    @Test func deleteCompositeAndSorted() {
        #expect(editStatements([.delete(key: ["b": .text("x"), "a": .text("1")])], table: ref("t"), noBackslashEscapes: false)
            == ["DELETE FROM `shop`.`t` WHERE `a` = '1' AND `b` = 'x' LIMIT 1"])
    }
    @Test func nullKeyAndWeirdColumn() {
        #expect(editStatements([.delete(key: ["we`ird": .null])], table: ref("t"), noBackslashEscapes: false)
            == ["DELETE FROM `shop`.`t` WHERE `we``ird` IS NULL LIMIT 1"])
    }

    func col(_ n: String, _ nullable: Bool) -> ColumnInfo { ColumnInfo(name: n, type: "int", nullable: nullable, defaultValue: nil, extra: "", comment: "", ordinal: 0) }
    func idx(_ n: String, _ c: [String], _ u: Bool) -> IndexInfo { IndexInfo(name: n, columns: c, unique: u, type: "BTREE") }
    func st(_ cols: [ColumnInfo], _ ix: [IndexInfo]) -> TableStructure { TableStructure(columns: cols, indexes: ix, foreignKeys: [], ddl: "") }

    @Test func key() {
        #expect(editableKey(st([col("id", false)], [idx("PRIMARY", ["id"], true)])) == ["id"])
        #expect(editableKey(st([col("email", false)], [idx("email", ["email"], true)])) == ["email"])
        #expect(editableKey(st([col("email", true)], [idx("email", ["email"], true)])) == nil)
        #expect(editableKey(st([col("a", true), col("b", true)], [])) == nil)
    }
}

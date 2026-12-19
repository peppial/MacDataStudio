import Testing
import Foundation
@testable import DataStudioCore

@Suite struct GridEditsTests {
    // Two loaded rows of (id, name, email); key `id`.
    func make() -> GridEdits {
        GridEdits(columns: ["id", "name", "email"],
                  rows: [[.text("1"), .text("ann"), .text("a@x")], [.text("2"), .text("bob"), .null]], key: ["id"])
    }
    let t = TableRef(database: "shop", table: "order items")

    @Test func updateMergesAndUsesOriginalKey() {
        var e = make()
        e.set(row: 0, column: "name", to: .text("Ann"))
        e.set(row: 0, column: "id", to: .text("9"))
        #expect(e.pending[0] == .update(key: ["id": .text("1")], set: ["name": .text("Ann"), "id": .text("9")]))
        #expect(e.value(row: 0, column: 1) == .text("Ann") && e.isEdited(row: 0, column: 1) && !e.isEdited(row: 0, column: 2))
        #expect(e.statements(table: t, noBackslashEscapes: false)
            == ["UPDATE `shop`.`order items` SET `id` = '9', `name` = 'Ann' WHERE `id` = '1' LIMIT 1"])
    }

    @Test func backToOriginalDropsColumnThenUpdate() {
        var e = make()
        e.set(row: 1, column: "name", to: .text("B"))
        e.set(row: 1, column: "email", to: .text("b@x"))
        e.set(row: 1, column: "name", to: .text("bob"))
        #expect(e.pending[1] == .update(key: ["id": .text("2")], set: ["email": .text("b@x")]))
        e.set(row: 1, column: "email", to: .null)
        #expect(e.pending.isEmpty && !e.hasChanges)
        e.set(row: 0, column: "name", to: .text("ann")) // unchanged value: no-op
        #expect(e.pending.isEmpty)
    }

    @Test func deleteReplacesUpdateAndBlocksEdits() {
        var e = make()
        e.set(row: 0, column: "name", to: .text("x"))
        e.delete(rows: [0])
        #expect(e.pending[0] == .delete(key: ["id": .text("1")]) && e.state(row: 0) == .deleted)
        e.set(row: 0, column: "name", to: .text("y"))
        #expect(e.pending[0] == .delete(key: ["id": .text("1")]))
    }

    @Test func newRows() {
        var e = make()
        #expect(e.addRow() == 2)
        #expect(e.addRow() == 3)
        #expect(e.rowID(2) == -1 && e.rowID(3) == -2 && e.state(row: 3) == .inserted)
        #expect(e.value(row: 2, column: 1) == nil)
        e.set(row: 3, column: "name", to: .text("new"))
        e.set(row: 3, column: "email", to: .null)
        #expect(e.pending[-2] == .insert(["name": .text("new"), "email": .null]))
        #expect(e.value(row: 3, column: 2) == .null && e.isEdited(row: 3, column: 2))
        e.delete(rows: [2])
        #expect(e.pending[-1] == nil && e.rowCount == 3 && e.rowID(2) == -2)
    }

    @Test func emptyInsertUsesDefaults() {
        var e = make()
        e.addRow()
        #expect(e.statements(table: t, noBackslashEscapes: false) == ["INSERT INTO `shop`.`order items` () VALUES ()"])
    }

    @Test func orderingAndConflictRow() {
        var e = make()
        e.addRow()                                   // grid row 3 (1-based)
        e.set(row: 2, column: "name", to: .text("n"))
        e.addRow()                                   // grid row 4
        e.delete(rows: [0])
        e.set(row: 1, column: "name", to: .text("b2"))
        let s = e.statements(table: t, noBackslashEscapes: false)
        #expect(s == ["UPDATE `shop`.`order items` SET `name` = 'b2' WHERE `id` = '2' LIMIT 1",
                      "DELETE FROM `shop`.`order items` WHERE `id` = '1' LIMIT 1",
                      "INSERT INTO `shop`.`order items` (`name`) VALUES ('n')",
                      "INSERT INTO `shop`.`order items` () VALUES ()"])
        #expect((0..<4).map(e.gridRow(forStatement:)) == [2, 1, 3, 4])
        e.revert()
        #expect(!e.hasChanges && e.rowCount == 2)
    }
}

import Testing
import Foundation
@testable import DataStudioCore

private func export(_ f: ExportFormat, _ cols: [String], _ rows: [[Value]], table: TableRef? = nil, nbe: Bool = false) throws -> String {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    FileManager.default.createFile(atPath: url.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: url) }
    let h = try FileHandle(forWritingTo: url)
    var w = makeWriter(f, output: h, table: table, noBackslashEscapes: nbe)
    try w.begin(columns: cols); try w.write(rows); try w.finish()
    try h.close()
    return try String(contentsOf: url, encoding: .utf8)
}

struct ExporterTests {
    let cols = ["a", "b"]
    let rows: [[Value]] = [[.text("x,y"), .null], [.text(""), .text("q\"r")]]

    @Test func csv() throws {
        #expect(try export(.csv, cols, rows) == "a,b\r\n\"x,y\",\r\n\"\",\"q\"\"r\"\r\n")
    }

    @Test func csvBytesAndNewlines() throws {
        let out = try export(.csv, ["a"], [[.bytes(Data([0xDE, 0xAD]))], [.text("l1\nl2")], [.text("c\rd")]])
        #expect(out == "a\r\n0xDEAD\r\n\"l1\nl2\"\r\n\"c\rd\"\r\n")
    }

    @Test func json() throws {
        let out = try export(.json, cols, rows)
        let a = try JSONSerialization.jsonObject(with: Data(out.utf8)) as! [[String: Any]]
        #expect(a.count == 2)
        #expect(a[0]["a"] as? String == "x,y" && a[0]["b"] is NSNull)
        #expect(a[1]["a"] as? String == "" && a[1]["b"] as? String == "q\"r")
    }

    @Test func jsonControlCharsAndBytes() throws {
        let s = "t\tn\nq\"b\\ \u{01} \u{2028} é"
        let out = try export(.json, ["k\"1", "d"], [[.text(s), .bytes(Data([1, 2, 3]))]])
        let a = try JSONSerialization.jsonObject(with: Data(out.utf8)) as! [[String: Any]]
        #expect(a[0]["k\"1"] as? String == s)
        #expect(a[0]["d"] as? String == "AQID")
        #expect(!out.contains("\u{2028}"))
        #expect(try export(.json, ["a"], [[.text("\u{2028}\u{2029}")]]).contains("\\u2028\\u2029"))
    }

    @Test func jsonDuplicateColumns() throws {
        let out = try export(.json, ["id", "id", "id"], [[.text("1"), .text("2"), .text("3")]])
        let a = try JSONSerialization.jsonObject(with: Data(out.utf8)) as! [[String: String]]
        #expect(a[0] == ["id": "1", "id_2": "2", "id_3": "3"])
    }

    @Test func jsonEmpty() throws {
        #expect(try export(.json, cols, []).trimmingCharacters(in: .whitespacesAndNewlines) == "[]")
    }

    @Test func sql250RowsThreeStatements() throws {
        let many = (0..<250).map { [Value.text("\($0)"), Value.null] }
        let out = try export(.sqlInsert, cols, many, table: TableRef(database: "shop", table: "t"))
        #expect(out.components(separatedBy: "INSERT INTO").count - 1 == 3)
        #expect(out.hasPrefix("INSERT INTO `shop`.`t` (`a`, `b`) VALUES\n('0', NULL),"))
        #expect(out.hasSuffix(";\n"))
    }

    @Test func sqlAwkwardIdentifiersAndResult() throws {
        let out = try export(.sqlInsert, ["we`ird"], [[.text("it's")]], table: TableRef(database: "d", table: "order items"))
        #expect(out == "INSERT INTO `d`.`order items` (`we``ird`) VALUES\n('it''s');\n")
        #expect(try export(.sqlInsert, ["a"], [[.null]]).hasPrefix("INSERT INTO `result` (`a`)"))
    }
}

import Testing
import Foundation
import Darwin
@testable import DBClient
import DataStudioCore

private func residentBytes() -> UInt64 {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let r = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
    }
    return r == KERN_SUCCESS ? UInt64(info.resident_size) : 0
}

@Suite(.enabled(if: TestServers.available)) struct ExportTests {
    @Test func bigTableCSVStreams() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("big-\(UUID().uuidString).csv")
        defer { try? FileManager.default.removeItem(at: url) }
        let before = residentBytes()
        try await Export.table(config: TestServers.mariadb, table: TableRef(database: "shop", table: "big"), format: .csv, to: url) { _ in }
        let growth = Int64(residentBytes()) - Int64(before)
        print("export memory growth MB:", growth / 1_048_576)
        let h = try FileHandle(forReadingFrom: url)
        var lines = 0
        while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { lines += d.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) } }
        #expect(lines == 200_001)
        #expect(growth < 100 * 1_048_576)
    }

    @Test func cancelLeavesNothing() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("exp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("out.csv")
        let t = Task { try await Export.table(config: TestServers.mariadb, table: TableRef(database: "shop", table: "big"), format: .csv, to: url) { _ in } }
        try await Task.sleep(for: .milliseconds(300))
        t.cancel()
        _ = await t.result
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }
}

struct ExportResultTests {
    @Test func resultExportCancels() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("expr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("r.csv")
        let rs = ResultSet(columns: [], rows: Array(repeating: [Value.text("x")], count: 20_000), truncated: false)
        let t = Task { try await Export.result(rs, format: .csv, noBackslashEscapes: false, to: url) }
        t.cancel()
        let r = await t.result
        #expect((try? r.get()) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }
}

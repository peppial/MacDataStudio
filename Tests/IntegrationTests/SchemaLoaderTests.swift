import Testing
import Foundation
@testable import DBClient
import DataStudioCore

@Suite(.enabled(if: TestServers.available)) struct SchemaLoaderTests {
    static let both = [TestServers.mysql, TestServers.mariadb]

    @Test(arguments: both)
    func snapshot(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let snap = try await SchemaLoader.loadSnapshot(c)
        #expect(snap.databases["mysql"] == nil)
        #expect(snap.databases["information_schema"] == nil)
        #expect(snap.databases["shop"]?["users"]?.columns.map(\.name) == ["id", "name", "email", "created_at", "balance"])
        #expect(snap.databases["shop"]?["users"]?.isView == false)
        #expect(try await SchemaLoader.databases(c).contains("shop"))
    }

    @Test(arguments: both)
    func structure(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let o = try await SchemaLoader.loadStructure(c, database: "shop", table: "orders")
        let fk = try #require(o.foreignKeys.first)
        #expect(fk.columns == ["user_id"] && fk.refDatabase == "shop" && fk.refTable == "users" && fk.refColumns == ["id"])
        let u = try await SchemaLoader.loadStructure(c, database: "shop", table: "users")
        #expect(u.indexes.contains { $0.name == "PRIMARY" && $0.columns == ["id"] && $0.unique })
        #expect(u.indexes.contains { $0.columns == ["email"] && $0.unique })
        #expect(u.ddl.hasPrefix("CREATE TABLE `users`"))
        let oi = try await SchemaLoader.loadStructure(c, database: "shop", table: "order items")
        #expect(oi.columns.map(\.name) == ["id", "my col", "we`ird"])
    }
}

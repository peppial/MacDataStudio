import Testing
import Foundation
@testable import DataStudioCore

@Suite struct BrowseQueryTests {
    let users = TableRef(database: "shop", table: "users")

    @Test func firstPage() {
        #expect(browseQuery(users, filter: nil, sort: nil, page: 0) == "SELECT * FROM `shop`.`users` LIMIT 500 OFFSET 0")
    }
    @Test func filterSortPage() {
        #expect(browseQuery(users, filter: "id > 1", sort: ("name", false), page: 2)
            == "SELECT * FROM `shop`.`users` WHERE (id > 1) ORDER BY `name` DESC LIMIT 500 OFFSET 1000")
    }
    @Test func blankFilter() {
        #expect(browseQuery(users, filter: "", sort: nil, page: 0) == "SELECT * FROM `shop`.`users` LIMIT 500 OFFSET 0")
        #expect(browseQuery(users, filter: " \n\t", sort: nil, page: 0) == "SELECT * FROM `shop`.`users` LIMIT 500 OFFSET 0")
    }
    @Test func awkwardNames() {
        #expect(browseQuery(TableRef(database: "my db", table: "order items"), filter: nil, sort: ("we`ird", true), page: 1)
            == "SELECT * FROM `my db`.`order items` ORDER BY `we``ird` ASC LIMIT 500 OFFSET 500")
    }
}

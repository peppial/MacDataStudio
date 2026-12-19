import Testing
@testable import DataStudioCore

@Suite struct QuotingTests {
    @Test func quoting() {
        #expect(quoteIdentifier("we`ird") == "`we``ird`")
        #expect(quoteIdentifier("users") == "`users`")
        #expect(identifierForInsert("order") == "`order`")
        #expect(identifierForInsert("ORDER") == "`ORDER`")
        #expect(identifierForInsert("user_id") == "user_id")
        #expect(identifierForInsert("my col") == "`my col`")
        #expect(identifierForInsert("1abc") == "`1abc`")
        #expect(identifierForInsert("") == "``")
        for w in ["manual", "parallel", "qualify", "tablesample"] { #expect(identifierForInsert(w) == "`\(w)`") }
    }
}

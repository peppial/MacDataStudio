# MacDataStudio v1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A free native macOS MySQL/MariaDB client whose core is a schema-aware SQL autocomplete, plus data browsing/editing, structure view, import/export and SSH tunnels.

**Architecture:** SwiftPM package, three layers. `DataStudioCore` is pure Swift (tokenizer, completion, SQL generation, CSV/JSON, profiles, ssh args) and has no UI or C dependency, so it is fully unit-tested. `DBClient` wraps MariaDB Connector/C (statically linked) behind an actor with its own serial queue. `MacDataStudio` is the app: SwiftUI shell, AppKit `NSTextView` editor and `NSTableView` grids.

**Tech Stack:** Swift 6.4 (Command Line Tools, no Xcode), SwiftPM, Swift Testing (`import Testing`; XCTest is not available), SwiftUI + AppKit, MariaDB Connector/C 3.4.12 (static), OpenSSL 3 from Homebrew (static), system `/usr/bin/ssh`, Docker for integration tests, GitHub Copilot CLI for per-task review.

**Spec:** `docs/superpowers/specs/2026-12-19-datastudio-design.md` (read it with this plan).

## Global Constraints

- Platform `.macOS(.v14)`, `// swift-tools-version: 6.0`, arm64 host.
- Connector/C **v3.4.12**, built static with auth plugins `caching_sha2_password`, `sha256_password`, `client_ed25519` compiled in **STATIC** (they default to dynamic `.so` plugins, which would not load from the app).
- OpenSSL: Homebrew `openssl@3`, linked from copied `.a` files only (so the linker can't pick the dylib).
- Bundle id / Keychain service: `com.peppial.MacDataStudio`. Keychain accounts: `db:<profile-uuid>`, `ssh:<profile-uuid>`.
- App data: `~/Library/Application Support/MacDataStudio/` (`connections.json`, `tabs/`). No password ever written to disk.
- Every connection: charset `utf8mb4`, `CLIENT_FOUND_ROWS` flag, connect timeout 15 s, `LOCAL INFILE` disabled.
- Query result row limit default **1,000** with "Fetch all". Browse page size **500**.
- All cell values travel as text from the server (text protocol): DECIMAL, dates (including `0000-00-00`) round-trip exactly. Binary columns (charset 63) are `Data`.
- UI never blocks on the database: all Connector/C calls run on the connection actor's serial queue.
- **After every task's commit:** `scripts/copilot-review.sh <sha-before-task>`; check each finding against the code, fix the real ones (amend or follow-up commit), list dismissed ones with a reason in the task report.
- Unit tests: `swift test --filter DataStudioCoreTests`. Integration: `docker compose -f docker/compose.yml up -d` then `swift test --filter IntegrationTests` (tests are skipped when the containers' ports don't answer). Docker Desktop is installed but was not running at plan time; start it before integration tasks.

## Review Focus

1. **Emoji / multi-byte text before the cursor**: NSTextView speaks UTF-16; completion replace ranges must be UTF-16 offsets, so inserting after `SELECT '🙂', u.` replaces exactly the typed prefix. (Task 3, Task 4 tests.)
2. **Awkward identifiers**: tables/columns with spaces, backticks, reserved words (`order items`, ``we`ird``, `order`) must be backtick-quoted in completion inserts and every generated SQL statement. (Task 4, Task 12 tests.)
3. **Huge results**: `SELECT *` on a million-row table must not hang or eat memory: row limit on queries, streaming (`mysql_use_result`) for export. (Task 5, Task 14 tests.)
4. **Dropped connection** (server restart, laptop sleep, tunnel died): the next call fails fast with a clear error and the session can reconnect; nothing hangs. (Task 5, Task 8 tests.)
5. **Stale row on Submit**: the row was changed/deleted by someone else, so an UPDATE/DELETE matches 0 rows → whole batch rolls back and the user is told which row. (Task 12 test.)

---

## File Structure

```
Package.swift
.gitignore                         vendor/, .build/, build/
scripts/build-deps.sh              builds vendor/mariadb + vendor/openssl
scripts/bundle.sh                  swift build -c release → build/MacDataStudio.app, ad-hoc sign
scripts/copilot-review.sh          Copilot CLI read-only review of BASE..HEAD
docker/compose.yml, docker/init/   mysql:8.4, mariadb:11.4, ssh server, test schema
Sources/CMariaDB/                  module.modulemap, shim.h
Sources/DataStudioCore/
  SQL/Tokenizer.swift              tokens + statement splitting
  SQL/Quoting.swift                identifier + literal quoting
  Schema/SchemaModel.swift         SchemaSnapshot, TableSchema, ColumnInfo, TableStructure
  Completion/Keywords.swift        keyword/function catalogs per flavor
  Completion/CompletionEngine.swift
  Editing/EditSQL.swift            PendingChange → statements, editable key detection
  Browse/BrowseQuery.swift
  IO/CSV.swift                     streaming parser + writer
  IO/Exporters.swift               CSV / JSON / INSERT row writers
  Profiles/ConnectionProfile.swift profile + ProfileStore
  Profiles/Keychain.swift
  SSH/SSHArguments.swift
Sources/DBClient/
  DBConnection.swift               actor over Connector/C
  Values.swift                     Value, ColumnMeta, ResultSet, StatementResult, DBError
  SchemaLoader.swift
  EditApplier.swift
  SSHTunnel.swift
  Importer.swift                   CSV import + .sql script runner
Sources/MacDataStudio/                app (SwiftUI + AppKit)
  App.swift, AskPass.swift, Session/ConnectionSession.swift,
  Sidebar/, ConnectionEditor/, Editor/, Grid/, Structure/, ImportExport/
Tests/DataStudioCoreTests/         unit
Tests/IntegrationTests/            Docker-backed
```

---

### Task 1: Scaffold, Connector/C build, app skeleton, review script

**Files:**
- Create: `Package.swift`, `.gitignore`, `scripts/build-deps.sh`, `scripts/bundle.sh`, `scripts/copilot-review.sh`, `Sources/CMariaDB/module.modulemap`, `Sources/CMariaDB/shim.h`, `Sources/DBClient/DBConnection.swift` (stub), `Sources/DataStudioCore/Core.swift` (empty marker), `Sources/MacDataStudio/App.swift`, `Resources/Info.plist`
- Test: `Tests/IntegrationTests/LinkTests.swift`

**Interfaces:**
- Produces: targets `CMariaDB` (system library), `DataStudioCore`, `DBClient` (depends on CMariaDB, DataStudioCore), `MacDataStudio` (executable), test targets `DataStudioCoreTests`, `IntegrationTests`.
- Produces: `DBClient.clientVersion() -> String` (wraps `mysql_get_client_info()`).

- [ ] **Step 1: `scripts/build-deps.sh`** — `brew install cmake openssl@3`; download `https://github.com/mariadb-corporation/mariadb-connector-c/archive/refs/tags/v3.4.12.tar.gz` into `build/deps/`; cmake with `-DCMAKE_BUILD_TYPE=Release -DWITH_SSL=OPENSSL -DOPENSSL_ROOT_DIR=$(brew --prefix openssl@3) -DWITH_UNIT_TESTS=OFF -DWITH_CURL=OFF -DCLIENT_PLUGIN_CACHING_SHA2_PASSWORD=STATIC -DCLIENT_PLUGIN_SHA256_PASSWORD=STATIC -DCLIENT_PLUGIN_CLIENT_ED25519=STATIC -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DCMAKE_INSTALL_PREFIX=$PWD/vendor/mariadb`; `make install`; copy only `libssl.a libcrypto.a` from the brew prefix into `vendor/openssl/lib`. Idempotent (skip if `vendor/mariadb/lib/mariadb/libmariadbclient.a` exists).
- [ ] **Step 2: Run it.** Expected: `vendor/mariadb/lib/mariadb/libmariadbclient.a` and `vendor/mariadb/include/mariadb/mysql.h` exist.
- [ ] **Step 3: `Package.swift` + CMariaDB module.** modulemap: `module CMariaDB [system] { header "shim.h" link "mariadbclient" export * }`; `shim.h` includes `<mysql.h>`. `DBClient` target gets `swiftSettings: .unsafeFlags(["-Xcc", "-I\(Context.packageDirectory)/vendor/mariadb/include/mariadb"])` and `linkerSettings: .unsafeFlags(["-L\(pkg)/vendor/mariadb/lib/mariadb", "-L\(pkg)/vendor/openssl/lib"])`, `.linkedLibrary` `ssl`, `crypto`, `z`, `iconv`. The app target needs the same `-I` flag (it imports DBClient).
- [ ] **Step 4: Failing test** `LinkTests.clientVersionIs3412`: `#expect(DBClient.clientVersion() == "3.4.12")`. Run `swift test --filter LinkTests` → fails (stub returns "").
- [ ] **Step 5: Implement** `clientVersion()`; rerun → PASS.
- [ ] **Step 6: App skeleton + bundle.** `App.swift`: `@main struct DataStudioApp: App` with one `WindowGroup` showing "MacDataStudio". `scripts/bundle.sh`: `swift build -c release`, create `build/MacDataStudio.app/Contents/{MacOS,Resources}`, copy binary + `Resources/Info.plist` (`CFBundleIdentifier com.peppial.MacDataStudio`, `LSMinimumSystemVersion 14.0`, `NSPrincipalClass NSApplication`), `codesign --force -s - build/MacDataStudio.app`. Run `scripts/bundle.sh && open build/MacDataStudio.app` → window appears; `otool -L build/MacDataStudio.app/Contents/MacOS/DataStudio` lists no `libmariadb`/`libssl` dylib.
- [ ] **Step 7: `scripts/copilot-review.sh BASE`** — runs the exact command in the spec's "Review process" with `<BASE_SHA>` substituted; fails with usage if BASE missing.
- [ ] **Step 8: Commit** `chore: scaffold package, static Connector/C, app skeleton`.

---

### Task 2: Docker test environment and integration harness

**Files:**
- Create: `docker/compose.yml`, `docker/init/mysql.sql`, `docker/init/mariadb.sql`, `Tests/IntegrationTests/Env.swift`

**Interfaces:**
- Produces: `enum TestServers { static let mysql: ConnectConfig; static let mariadb: ConnectConfig; static let mariadbEd25519: ConnectConfig; static var available: Bool }` and `static let ssh: (host: String, port: Int, user: String, password: String)`. `ConnectConfig` is defined in Task 5; until then `Env.swift` declares only ports/credentials constants.

- [ ] **Step 1: compose.yml** — `mysql:8.4` on `127.0.0.1:13306`, `mariadb:11.4` on `13307` (both root password `root`, database `shop`), `lscr.io/linuxserver/openssh-server` on `12222` with `PASSWORD_ACCESS=true`, `USER_NAME=tunnel`, `USER_PASSWORD=tunnel`, `AllowTcpForwarding yes` (via its `DOCKER_MODS=linuxserver/mods:openssh-server-ssh-tunnel`), on a network where `mysql` and `mariadb` resolve by service name.
- [ ] **Step 2: init SQL** (same for both): tables `users(id INT PK AUTO_INCREMENT, name VARCHAR(100), email VARCHAR(200) UNIQUE NOT NULL, created_at DATETIME, balance DECIMAL(12,4))`, `orders(id PK, user_id FK→users.id, total DECIMAL(10,2))`, `` `order items`(id PK, `my col` TEXT, `we``ird` INT) ``, `nokey(a INT, b TEXT)`, `blobs(id PK, data BLOB)`, `big(id INT PK, v VARCHAR(20))` filled with 200,000 rows via a recursive CTE (MySQL needs `SET SESSION cte_max_recursion_depth = 200001` first); seed 3 users incl. a name with emoji. MariaDB only: `CREATE USER 'ed'@'%' IDENTIFIED VIA ed25519 USING PASSWORD('edpass'); GRANT ALL ON shop.* TO 'ed'@'%';`.
- [ ] **Step 3: `TestServers.available`** = TCP connect to 13306 and 13307 succeeds within 1 s. Integration tests use `@Suite(.enabled(if: TestServers.available))`.
- [ ] **Step 4: Verify** `docker compose -f docker/compose.yml up -d` → `docker compose ps` shows three healthy/running services.
- [ ] **Step 5: Commit** `test: docker MySQL/MariaDB/ssh test environment`.

---

### Task 3: SQL tokenizer and statement splitting

**Files:**
- Create: `Sources/DataStudioCore/SQL/Tokenizer.swift`
- Test: `Tests/DataStudioCoreTests/TokenizerTests.swift`

**Interfaces:**
- Produces:
  - `enum TokenKind { case word, quotedIdentifier, string, number, comment, variable, op, dot, comma, semicolon, lparen, rparen, whitespace }`
  - `struct Token { let kind: TokenKind; let range: Range<Int>; let text: String }` — `range` in **UTF-16 offsets**; `quotedIdentifier.text` is unquoted (backticks removed, ``` `` ``` → `` ` ``); `isTerminated: Bool` for strings/quoted/comment.
  - `func tokenize(_ sql: String) -> [Token]`
  - `func statementRanges(_ sql: String) -> [Range<Int>]` — splits on `;` outside strings/comments/quoted identifiers; honors `DELIMITER xx` lines (the DELIMITER line itself is not part of any statement); drops empty/whitespace-only statements.
  - `func statementRange(in sql: String, at cursor: Int) -> Range<Int>` — the statement containing the cursor; a cursor right after `;` belongs to the statement before it only if nothing but whitespace follows on that line… simpler rule: cursor at offset `c` belongs to the first range whose `upperBound >= c` (after trimming), else the last one.

- [ ] **Step 1: Failing tests:**
  - `tokenize("SELECT `a``b`, 'it''s', \"x\\\"y\", 0x1F, @v, -- c\n 1.5e3 /* d */")` → kinds in order (ignoring whitespace) `word quotedIdentifier comma string comma string comma number comma variable comma comment number comment`; quoted text `a`b`.
  - Unterminated: `tokenize("SELECT 'abc")` last token kind `.string`, `isTerminated == false`.
  - `#` starts a comment; `--x` (no space) is not a comment in MySQL → ops.
  - UTF-16: `tokenize("SELECT '🙂', x").last!.range == 14..<15`.
  - `statementRanges("a; b;\n;c")` → three ranges with texts `a`, ` b`, `c` (trimmed compare).
  - `statementRanges("SELECT ';'; SELECT 2")` → 2.
  - `statementRanges("DELIMITER //\nCREATE PROCEDURE p() BEGIN SELECT 1; END//\nDELIMITER ;\nSELECT 2;")` → 2 statements, first contains `SELECT 1; END`.
  - `statementRange(in: "SELECT 1; SELECT 2", at: 18)` → text `SELECT 2`.
- [ ] **Step 2:** `swift test --filter TokenizerTests` → FAIL (undefined).
- [ ] **Step 3: Implement** — single pass over `Array(sql.utf16)`; never throws.
- [ ] **Step 4:** rerun → PASS.
- [ ] **Step 5: Commit** `feat(core): SQL tokenizer and statement splitting`.

---

### Task 4: Schema model, keyword catalogs, completion engine

**Files:**
- Create: `Sources/DataStudioCore/Schema/SchemaModel.swift`, `Sources/DataStudioCore/SQL/Quoting.swift`, `Sources/DataStudioCore/Completion/Keywords.swift`, `Sources/DataStudioCore/Completion/CompletionEngine.swift`
- Test: `Tests/DataStudioCoreTests/CompletionTests.swift`, `Tests/DataStudioCoreTests/QuotingTests.swift`

**Interfaces:**
- Consumes: `tokenize`, `statementRange` (Task 3).
- Produces:
  - `enum ServerFlavor: Sendable { case mysql, mariadb }`
  - `struct ColumnInfo: Sendable, Hashable { name, type: String; nullable: Bool; defaultValue: String?; extra: String; comment: String; ordinal: Int }`
  - `struct TableSchema: Sendable { name: String; isView: Bool; columns: [ColumnInfo] }` (columns sorted by ordinal)
  - `struct SchemaSnapshot: Sendable { var databases: [String: [String: TableSchema]] }` (db → table name → table; names compared case-insensitively on lookup)
  - `struct IndexInfo { name: String; columns: [String]; unique: Bool; type: String }`, `struct ForeignKeyInfo { name: String; columns: [String]; refDatabase, refTable: String; refColumns: [String]; onUpdate, onDelete: String }`, `struct TableStructure { columns: [ColumnInfo]; indexes: [IndexInfo]; foreignKeys: [ForeignKeyInfo]; ddl: String }`
  - `func quoteIdentifier(_ name: String) -> String` — always backticks, doubles inner backticks.
  - `func identifierForInsert(_ name: String) -> String` — bare if `^[A-Za-z_][A-Za-z0-9_$]*$` and not a reserved word, else `quoteIdentifier`.
  - `enum Keywords { static func keywords(for: ServerFlavor) -> [String]; static func functions(for: ServerFlavor) -> [String]; static let reserved: Set<String> }` — lists as Swift arrays; common set + per-flavor extras (MariaDB-only includes `RETURNING`, `SEQUENCE`, `NEXTVAL`; MySQL-only includes `REGEXP_LIKE`, `ANY_VALUE`).
  - `enum CompletionKind { case keyword, function, database, table, view, column }`
  - `struct CompletionItem: Hashable { let label: String; let insertText: String; let kind: CompletionKind; let detail: String }` (detail: column type or table's db)
  - `struct CompletionResult { let replaceRange: Range<Int>; let items: [CompletionItem] }`
  - `struct CompletionEngine { init(schema: SchemaSnapshot, flavor: ServerFlavor, currentDatabase: String?); func complete(sql: String, cursor: Int) -> CompletionResult }`

**Context rules** (inside the cursor's statement only): if the cursor is inside a string/comment → no items. Prefix = the word/partial quoted identifier ending at cursor. If the preceding token is `.`: the word before it names a table/alias → that table's columns; or a database → its tables. Else the last clause keyword before the cursor decides: `FROM JOIN UPDATE INTO TABLE DESCRIBE` → tables/views of current db (+ databases if `currentDatabase == nil` or prefix matches a db); `SELECT WHERE ON AND OR GROUP BY ORDER HAVING SET` → columns of all tables referenced in the statement, then functions, then keywords; nothing → keywords. Alias map built from the **whole statement**: `(FROM|JOIN|UPDATE|INTO) [db.]table [AS] alias` and comma-separated FROM lists. Ranking: case-insensitive prefix matches before substring matches; within a group, keep the context's kind order, then columns by ordinal, others alphabetically. Max 200 items.

- [ ] **Step 1: Failing tests.** Fixture schema: db `shop`: `users(id,name,email)`, `orders(id,user_id,total,created_at)`, `` `order items`(id, `my col`) ``; db `other`: `logs(id,msg)`; `currentDatabase: "shop"`; flavor `.mysql`. `|` marks the cursor; helper `complete("…|…")` returns labels.
  - `SELECT * FROM us|` → first item `users` (kind `.table`); `replaceRange` = the 2 UTF-16 units of `us`.
  - `SELECT * FROM other.|` → `["logs"]`.
  - `SELECT u.| FROM users u` → `["id","name","email"]` exactly.
  - `SELECT u.na| FROM users AS u JOIN orders o ON o.user_id = u.id` → first `name`.
  - `SELECT * FROM users u JOIN orders o ON o.|` → `["id","user_id","total","created_at"]`.
  - `SELECT * FROM users WHERE em|` → first `email`, kind `.column`.
  - `SELECT * FROM users; SELECT * FROM orders WHERE to|` → contains `total`, not `email`.
  - `SELECT * FROM \`order items\` oi WHERE oi.my|` → first insertText `` `my col` ``.
  - `SEL|` → first `SELECT`, kind `.keyword`.
  - `UPDATE users SET em|` → first `email`; `INSERT INTO ord|` → first two items are `order items` and `orders` (any order).
  - `SELECT '🙂', u.| FROM users u` → `replaceRange == 15..<15`, items are users columns.
  - `SELECT * FROM users WHERE name = 'u.|'` → empty.
  - Flavor: `RETUR|` with `.mysql` → no `RETURNING`; with `.mariadb` → `RETURNING` first.
  - Performance: 5,000 tables × 20 columns, `SELECT t.| FROM t4999 t` — measured with `ContinuousClock`, `#expect(elapsed < .milliseconds(50))` (target 20 ms).
  - Quoting: `quoteIdentifier("we`ird") == "`we``ird`"`; `identifierForInsert("order") == "`order`"`; `identifierForInsert("user_id") == "user_id"`.
- [ ] **Step 2:** `swift test --filter "CompletionTests|QuotingTests"` → FAIL.
- [ ] **Step 3: Implement** per the rules above. Precompute a lowercased name index in `init` so `complete` is a scan over one table's columns or one db's tables, not the whole schema.
- [ ] **Step 4:** rerun → PASS.
- [ ] **Step 5: Commit** `feat(core): schema model and context-aware completion engine`.

---

### Task 5: DBConnection actor over Connector/C

**Files:**
- Create: `Sources/DataStudioCore/SQL/Value.swift` (`Value`, `SSLMode` — in Core so profiles and edit SQL can use them), `Sources/DBClient/Values.swift` (the rest), modify `Sources/DBClient/DBConnection.swift`
- Test: `Tests/IntegrationTests/ConnectionTests.swift`

**Interfaces:**
- Consumes: `ServerFlavor` (Task 4).
- Produces:
  - `enum SSLMode: String, Codable, Sendable { case off, required, verifyCA }`
  - `struct ConnectConfig: Sendable { host: String; port: Int; user: String; password: String; database: String?; ssl: SSLMode; caPath, certPath, keyPath: String? }`
  - `struct DBError: Error, Sendable { code: UInt32; sqlState: String; message: String }` (+ `LocalizedError`)
  - `enum Value: Sendable, Hashable { case null, text(String), bytes(Data) }`
  - `struct ColumnMeta: Sendable { name, orgName, table, orgTable, database, typeName: String; isBinary, isPrimaryKey, isNotNull: Bool }`
  - `struct ResultSet: Sendable { columns: [ColumnMeta]; rows: [[Value]]; truncated: Bool }`
  - `enum StatementResult: Sendable { case rows(ResultSet), affected(rows: UInt64, lastInsertID: UInt64) }`
  - `struct ServerInfo: Sendable { flavor: ServerFlavor; version: String; threadID: UInt64; noBackslashEscapes: Bool }`
  - `actor DBConnection`:
    - `init(_ config: ConnectConfig) async throws`
    - `var info: ServerInfo { get }`
    - `func execute(_ sql: String, rowLimit: Int?) throws -> [StatementResult]` — runs one statement text; collects every result set (`mysql_next_result` loop, for `CALL`); stops fetching after `rowLimit` rows and sets `truncated` (drains the rest with `mysql_free_result` on a `use_result` handle).
    - `func stream(_ sql: String, batchSize: Int, _ onBatch: ([ColumnMeta], [[Value]]) throws -> Void) throws` — `mysql_use_result`, calls `onBatch` every `batchSize` rows.
    - `func ping() -> Bool`, `func close()`
    - `static func killQuery(config: ConnectConfig, threadID: UInt64) async throws` — opens a short-lived connection, runs `KILL QUERY <id>`.

Implementation notes: actor uses a custom executor — `private let queue = DispatchSerialQueue(label:)`, `nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }` — so blocking C calls never sit on Swift's cooperative pool. `mysql_library_init` once (static `let`); `mysql_thread_init()` at the start of every isolated call (idempotent). Options: `MYSQL_SET_CHARSET_NAME "utf8mb4"`, `MYSQL_OPT_CONNECT_TIMEOUT 15`, `MYSQL_OPT_LOCAL_INFILE 0`, client flag `CLIENT_FOUND_ROWS | CLIENT_MULTI_RESULTS`; SSL: Connector/C 3.4 turns TLS **and** certificate verification on by default, so set all three modes explicitly: `.off` → `MYSQL_OPT_SSL_ENFORCE 0` + `MYSQL_OPT_SSL_VERIFY_SERVER_CERT 0`; `.required` → enforce 1, verify 0; `.verifyCA` → enforce 1, verify 1 + `mysql_ssl_set` with the paths. For `caching_sha2_password` without TLS, set `MYSQL_OPT_GET_SERVER_PUBLIC_KEY` if the `.off` test fails. After connect: `SELECT @@version, @@sql_mode` → flavor = version contains "MariaDB"; `noBackslashEscapes` = sql_mode contains `NO_BACKSLASH_ESCAPES`. Binary = field `charsetnr == 63` and type is a string/blob type.

- [ ] **Step 1: Failing tests** (suite enabled only if `TestServers.available`; parameterized over `[TestServers.mysql, TestServers.mariadb]` where it says "both"):
  - both: connect, `info.flavor` is `.mysql`/`.mariadb` respectively.
  - MySQL 8.4 root (`caching_sha2_password`) connects with `ssl: .off` on a fresh container (exercises the full-auth path over RSA/TLS fallback) and with `.required`.
  - MariaDB `ed` user (`ed25519`) connects.
  - both: `execute("SELECT name, balance FROM users ORDER BY id", rowLimit: nil)` → 3 rows, emoji name intact, `balance` text exactly `"10.5000"` (seed value).
  - both: `SELECT * FROM big` with `rowLimit: 1000` → 1000 rows, `truncated == true`, and the next `execute("SELECT 1")` works (result fully drained).
  - both: `stream("SELECT * FROM big", batchSize: 5000)` → 40 batches, 200,000 rows total.
  - both: multi-result: `execute("CALL two_results()")` (procedure added to init SQL: `SELECT 1; SELECT 2;`) → 2 `.rows` results.
  - both: syntax error → throws `DBError` with `code == 1064`.
  - both: `UPDATE users SET name = name WHERE id = 1` → `.affected(rows: 1, …)` (proves `CLIENT_FOUND_ROWS`).
  - both: cancel — `Task { try await conn.execute("SELECT SLEEP(30)") }`, after 0.5 s `killQuery(config:threadID:)` → the execute returns within 3 s (either a `DBError` 1317 or a row with `1`).
  - both: dropped connection — from a second connection `KILL <threadID>`; next `execute("SELECT 1")` throws `DBError` within 5 s; `ping()` is false.
- [ ] **Step 2:** `swift test --filter ConnectionTests` → FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** rerun → PASS (containers up).
- [ ] **Step 5: Commit** `feat(db): Connector/C connection actor`.

---

### Task 6: Schema and structure loading

**Files:**
- Create: `Sources/DBClient/SchemaLoader.swift`
- Test: `Tests/IntegrationTests/SchemaLoaderTests.swift`

**Interfaces:**
- Consumes: `DBConnection`, schema model (Task 4).
- Produces: `enum SchemaLoader { static func loadSnapshot(_ c: DBConnection) async throws -> SchemaSnapshot; static func loadStructure(_ c: DBConnection, database: String, table: String) async throws -> TableStructure; static func databases(_ c: DBConnection) async throws -> [String] }`

Snapshot = two queries: `information_schema.TABLES` and `information_schema.COLUMNS` for all schemas except `information_schema, performance_schema, mysql, sys`. Structure = `COLUMNS` for the table, `STATISTICS` (indexes, ordered by `SEQ_IN_INDEX`), `KEY_COLUMN_USAGE` joined with `REFERENTIAL_CONSTRAINTS` (FKs), `SHOW CREATE TABLE` (or `SHOW CREATE VIEW`).

- [ ] **Step 1: Failing tests** (both servers): snapshot has `shop.users` with columns `[id,name,email,created_at,balance]` in order and no `mysql` db; `loadStructure(shop, orders)` → FK `user_id → shop.users(id)`; `users` indexes include `PRIMARY(id)` unique and the email unique index; `ddl` starts with `CREATE TABLE \`users\``; `` `order items` `` loads.
- [ ] **Step 2:** FAIL. **Step 3:** implement. **Step 4:** PASS.
- [ ] **Step 5: Commit** `feat(db): schema snapshot and table structure loading`.

---

### Task 7: Connection profiles and Keychain

**Files:**
- Create: `Sources/DataStudioCore/Profiles/ConnectionProfile.swift`, `Sources/DataStudioCore/Profiles/Keychain.swift`
- Test: `Tests/DataStudioCoreTests/ProfileStoreTests.swift`

**Interfaces:**
- Produces:
  - `struct SSHSettings: Codable, Hashable, Sendable { host: String; port: Int = 22; user: String; identityFile: String?; usePassword: Bool }`
  - `struct ConnectionProfile: Codable, Identifiable, Hashable, Sendable { id: UUID; name, host: String; port: Int = 3306; user: String; database: String?; ssl: SSLMode; caPath, certPath, keyPath: String?; ssh: SSHSettings? }`
  - `final class ProfileStore { init(directory: URL); func load() throws -> [ConnectionProfile]; func save(_: [ConnectionProfile]) throws }` — file `connections.json`, atomic write; missing file → `[]`.
  - `enum Keychain { static func set(_ secret: String, account: String) throws; static func get(account: String) -> String?; static func delete(account: String) }` — `kSecClassGenericPassword`, service `com.peppial.MacDataStudio`.
- [ ] **Step 1: Failing tests:** save/load round-trip in a temp dir equals input; the written JSON contains no key named `password` (decode as `[[String: Any]]`, check keys recursively); missing file → `[]`; Keychain set/get/delete round-trip on account `test:<uuid>` (deleted at the end).
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Commit** `feat(core): connection profiles and keychain`.

---

### Task 8: SSH tunnel and askpass helper

**Files:**
- Create: `Sources/DataStudioCore/SSH/SSHArguments.swift`, `Sources/DBClient/SSHTunnel.swift`, `Sources/MacDataStudio/AskPass.swift`; modify `Sources/MacDataStudio/App.swift`
- Test: `Tests/DataStudioCoreTests/SSHArgumentsTests.swift`, `Tests/IntegrationTests/SSHTunnelTests.swift`

**Interfaces:**
- Consumes: `SSHSettings`, `Keychain` (Task 7).
- Produces:
  - `func sshArguments(_ s: SSHSettings, localPort: Int, remoteHost: String, remotePort: Int) -> [String]`
  - `final class SSHTunnel: @unchecked Sendable { init(settings: SSHSettings, remoteHost: String, remotePort: Int, askpassExecutable: URL, passwordAccount: String?); func start() async throws -> Int /* local port */; func stop(); var isRunning: Bool }`
  - `struct SSHTunnelError: Error { message: String }` — message includes ssh's stderr.
  - App entry: if `ProcessInfo.processInfo.environment["DS_ASKPASS"] == "1"` → `AskPass.run(prompt: CommandLine.arguments[1])` and exit before SwiftUI starts.

`sshArguments` exact output for `SSHSettings(host:"bastion", port:2222, user:"me", identityFile:"/k", usePassword:false)`, local 50000, remote `db.internal:3306`:
`["-N", "-L", "127.0.0.1:50000:db.internal:3306", "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=30", "-o", "ConnectTimeout=15", "-p", "2222", "-i", "/k", "-o", "IdentitiesOnly=yes", "me@bastion"]`. Empty `user` → last arg is just the host (so `~/.ssh/config` supplies it). `usePassword: false` → also `"-o", "BatchMode=no"` is **not** added; OpenSSH will still call askpass for host-key confirmation and key passphrases.

`SSHTunnel.start`: bind a socket to `127.0.0.1:0` to get a free port, close it; launch `/usr/bin/ssh` with env `SSH_ASKPASS=<askpassExecutable>`, `SSH_ASKPASS_REQUIRE=force`, `DS_ASKPASS=1`, `DS_SSH_ACCOUNT=<passwordAccount or empty>`; poll TCP connect to the local port every 100 ms up to 20 s; if the process exits first, throw with its stderr. `stop()` terminates and waits. The app calls `stop()` for every tunnel in `applicationWillTerminate`.

`AskPass.run(prompt)`: prompt contains `(yes/no` → `NSAlert` showing the prompt (host key fingerprint) with Connect/Cancel → print `yes` / exit 1. Prompt contains `password:` and `DS_SSH_ACCOUNT` has a Keychain entry → print it. Otherwise → `NSAlert` with an `NSSecureTextField` → print input / exit 1 on cancel.

- [ ] **Step 1: Failing unit tests** for `sshArguments` (the exact array above; empty-user case; no-identity case omits `-i` and `IdentitiesOnly`).
- [ ] **Step 2: Failing integration test** (skipped unless port 12222 answers): settings for `tunnel@127.0.0.1:12222`, `usePassword: true`, Keychain account `test-ssh:<uuid>` = `tunnel`, askpass = the built `DataStudio` binary (`.build/debug/MacDataStudio`), `StrictHostKeyChecking=accept-new` passed via a test-only extra-options parameter `extraOptions: [String] = []` on `SSHTunnel.init`; remote `mariadb:3306` → `start()` returns a port; `DBConnection` to `127.0.0.1:<port>` runs `SELECT 1`; `stop()` → next `execute` throws within 5 s.
- [ ] **Step 3: Failing test:** wrong password → `start()` throws `SSHTunnelError` whose message contains `Permission denied` within 20 s.
- [ ] **Step 4:** implement; `swift build` then run both suites → PASS.
- [ ] **Step 5: Manual check:** with a real host not in `known_hosts`, the bundled app shows the fingerprint alert.
- [ ] **Step 6: Commit** `feat: ssh tunnels via system ssh with askpass helper`.

---

### Task 9: Connection session, sidebar, connection editor

**Files:**
- Create: `Sources/MacDataStudio/Session/ConnectionSession.swift`, `Sources/MacDataStudio/Session/AppModel.swift`, `Sources/MacDataStudio/Sidebar/SidebarView.swift`, `Sources/MacDataStudio/ConnectionEditor/ConnectionEditorView.swift`; modify `App.swift`

**Interfaces:**
- Consumes: Tasks 5–8.
- Produces:
  - `@MainActor @Observable final class ConnectionSession { let profile: ConnectionProfile; private(set) var state: State /* .disconnected, .connecting, .connected, .failed(String) */; private(set) var schema: SchemaSnapshot; private(set) var info: ServerInfo?; func connect() async; func disconnect(); func reconnect() async; func refreshSchema() async; func run(_ sql: String, rowLimit: Int?) async throws -> [StatementResult]; func cancel() async; var connection: DBConnection? }` — connect = tunnel (if `profile.ssh`) → `DBConnection` → `loadSnapshot`. `run` on a `DBError` with code 2006/2013 (gone away/lost) sets `state = .failed` so the UI offers Reconnect.
  - `@MainActor @Observable final class AppModel { var profiles: [ConnectionProfile]; var sessions: [UUID: ConnectionSession]; var tabs: [WorkspaceTab]; var selectedTab: WorkspaceTab.ID? }`, `enum WorkspaceTabKind { case editor(EditorDocument), tableData(profileID: UUID, db: String, table: String), structure(profileID: UUID, db: String, table: String) }`, `struct WorkspaceTab: Identifiable { id: UUID; kind: WorkspaceTabKind; title: String }`.
- UI: `NavigationSplitView` — sidebar tree profiles → databases → tables/views (lazy: databases from the snapshot), context menu: Connect/Disconnect/Refresh/Edit/Delete/New Query; table context menu: Open Data, Structure, Export…; detail: tab bar + selected tab. Connection editor sheet: all profile fields, password (and SSH password) fields write to Keychain on Save, "Test Connection" button runs connect+`SELECT 1` and shows the result or error. Deleting a profile deletes its Keychain items.
- [ ] **Step 1:** implement.
- [ ] **Step 2: Verify manually** (`scripts/bundle.sh && open build/MacDataStudio.app`): create profiles for the MySQL and MariaDB containers, Test Connection succeeds, sidebar lists `shop` tables, relaunch keeps profiles, `connections.json` has no password; `docker compose restart mariadb` then Refresh → error shown + Reconnect works.
- [ ] **Step 3: Commit** `feat(app): sessions, sidebar, connection editor`.

---

### Task 10: SQL editor with highlighting and autocomplete popup

**Files:**
- Create: `Sources/MacDataStudio/Editor/SQLTextView.swift` (NSTextView subclass), `Sources/MacDataStudio/Editor/SQLEditor.swift` (NSViewRepresentable), `Sources/MacDataStudio/Editor/CompletionPopup.swift` (borderless child `NSPanel` + `NSTableView`), `Sources/MacDataStudio/Editor/EditorDocument.swift`, `Sources/MacDataStudio/Editor/EditorTabView.swift`

**Interfaces:**
- Consumes: `tokenize`, `statementRange`, `statementRanges`, `CompletionEngine`, `ConnectionSession.run`.
- Produces: `@MainActor @Observable final class EditorDocument { id: UUID; var text: String; var fileURL: URL?; var profileID: UUID?; var database: String?; var results: [StatementOutcome] }`, `enum StatementOutcome { case rows(sql: String, ResultSet), affected(sql: String, rows: UInt64), error(sql: String, DBError) }`.

Behavior: highlighting re-tokenizes only the edited statement's range (via `statementRange`) on each edit; colors from system semantic colors (works in dark mode); monospaced system font. Completion popup opens after typing a word character or `.` (no hotkey), and on ⌃Space; arrow keys move, Return/Tab accept (replaces `replaceRange`), Esc closes; it closes when the result is empty. The `CompletionEngine` is rebuilt when the session's schema or the tab's database changes. ⌘↩ runs the selection, or else the statement at the cursor; ⇧⌘↩ runs all statements in order and stops at the first error. Toolbar: connection picker, database picker (runs `USE`), Run, Stop (`session.cancel()`), row-limit field (default 1,000). Running DDL (first word `CREATE|ALTER|DROP|RENAME|TRUNCATE`) triggers `session.refreshSchema()` after success. ⌘O/⌘S open/save `.sql`; tab text autosaves (debounced 1 s) to `Application Support/MacDataStudio/tabs/<id>.sql` and tabs restore on launch.

- [ ] **Step 1:** implement.
- [ ] **Step 2: Verify manually** against the MariaDB container: every Task 4 test case behaves the same when typed into the editor (popup contents and inserted text), including the emoji case and `` `order items` ``; typing at normal speed in a 2,000-line script shows no visible lag; ⌘↩ on line 2 of `SELECT 1;\nSELECT 2;` runs only `SELECT 2`; Stop cancels `SELECT SLEEP(30)`; quit and relaunch restores tab text.
- [ ] **Step 3: Commit** `feat(app): SQL editor with highlighting and autocomplete`.

---

### Task 11: Results grid

**Files:**
- Create: `Sources/MacDataStudio/Grid/ResultGridView.swift` (NSViewRepresentable over NSTableView), `Sources/MacDataStudio/Grid/ResultsPane.swift`

**Interfaces:**
- Consumes: `ResultSet`, `StatementOutcome`.
- Produces: `ResultGridView(result: ResultSet, editing: GridEditing?)` — `GridEditing` is defined in Task 13; pass `nil` here (read-only).

Behavior: columns created from `ColumnMeta`; rows rendered lazily by NSTableView (no SwiftUI rows); NULL rendered as gray italic `NULL`; bytes as `<N bytes> 0x…` (first 16 bytes); ⌘C copies selected rows as TSV with a header row; results pane shows one tab per `StatementOutcome` (errors in red with code, affected-row counts as text); a truncated result shows "Showing first 1,000 rows — Fetch all" which re-runs that statement with `rowLimit: nil`.

- [ ] **Step 1:** implement.
- [ ] **Step 2: Verify manually:** `SELECT * FROM big` shows 1,000 rows + banner, Fetch all loads 200,000 rows and scrolls smoothly; `SELECT NULL, ''` distinguishes NULL from empty; `CALL two_results()` shows two tabs; copy-paste into TextEdit gives TSV.
- [ ] **Step 3: Commit** `feat(app): results grid`.

---

### Task 12: Edit SQL generation and transactional apply

**Files:**
- Create: `Sources/DataStudioCore/Editing/EditSQL.swift`, `Sources/DBClient/EditApplier.swift`; extend `Sources/DataStudioCore/SQL/Quoting.swift`
- Test: `Tests/DataStudioCoreTests/EditSQLTests.swift`, `Tests/IntegrationTests/EditApplierTests.swift`

**Interfaces:**
- Consumes: `Value` (Core, Task 5); `TableStructure` (Task 4).
- Produces:
  - `func sqlLiteral(_ v: Value, noBackslashEscapes: Bool) -> String` — `NULL`; bytes → `X'…'` hex; text → `'…'` with `'` doubled, and when `noBackslashEscapes == false` also `\` → `\\`, NUL → `\0`.
  - `struct TableRef: Hashable, Sendable { database, table: String }`
  - `enum PendingChange: Sendable, Equatable { case update(key: [String: Value], set: [String: Value]); case insert([String: Value]); case delete(key: [String: Value]) }`
  - `func editStatements(_ changes: [PendingChange], table: TableRef, noBackslashEscapes: Bool) -> [String]` — UPDATE/DELETE end with `LIMIT 1`; columns emitted in sorted key order for deterministic output.
  - `func editableKey(_ s: TableStructure) -> [String]?` — `PRIMARY` index columns, else first unique index whose columns are all NOT NULL, else nil.
  - `struct EditConflict: Error { index: Int; statement: String; affected: UInt64 }`
  - `enum EditApplier { static func apply(_ statements: [String], kinds: [PendingChange], on c: DBConnection) async throws }` — `START TRANSACTION`; each UPDATE/DELETE must report exactly 1 affected row, else `ROLLBACK` and throw `EditConflict`; any `DBError` → `ROLLBACK`, rethrow; else `COMMIT`.
- [ ] **Step 1: Failing unit tests:**
  - `editStatements([.update(key: ["id": .text("7")], set: ["name": .text("O'Brien")])], table: TableRef(database: "shop", table: "users"), noBackslashEscapes: false) == ["UPDATE `shop`.`users` SET `name` = 'O''Brien' WHERE `id` = '7' LIMIT 1"]`
  - insert into `` `order items` `` with `` `my col` `` = `.null` → ``"INSERT INTO `shop`.`order items` (`my col`) VALUES (NULL)"``
  - delete with composite key `["a": .text("1"), "b": .text("x")]` → ``"DELETE FROM `shop`.`t` WHERE `a` = '1' AND `b` = 'x' LIMIT 1"``
  - `sqlLiteral(.text("a\\b"), noBackslashEscapes: false) == "'a\\\\b'"`; with `true` → `"'a\\b'"`; `sqlLiteral(.bytes(Data([0, 255])), …) == "X'00FF'"`; column named ``we`ird`` quoted as ``` `we``ird` ```.
  - `editableKey`: PK table → `["id"]`; table with only `UNIQUE(email)` NOT NULL → `["email"]`; `nokey` → `nil`.
- [ ] **Step 2: Failing integration tests** (both servers): an update + insert + delete batch on `users` commits and is visible; **stale row**: delete row 2 from a second connection, then apply an update keyed on id 2 together with a valid insert → throws `EditConflict(index: 0, …)` and the insert is not present (rolled back); a text value `a\b'c` round-trips exactly.
- [ ] **Step 3–4:** implement → both suites PASS.
- [ ] **Step 5: Commit** `feat: grid edit SQL generation and transactional apply`.

---

### Task 13: Browse table data, grid editing UI, structure tab

**Files:**
- Create: `Sources/DataStudioCore/Browse/BrowseQuery.swift`, `Sources/MacDataStudio/Grid/TableDataView.swift`, `Sources/MacDataStudio/Grid/GridEditing.swift`, `Sources/MacDataStudio/Grid/SubmitPreviewSheet.swift`, `Sources/MacDataStudio/Structure/StructureView.swift`
- Test: `Tests/DataStudioCoreTests/BrowseQueryTests.swift`

**Interfaces:**
- Consumes: Tasks 6, 11, 12.
- Produces:
  - `func browseQuery(_ t: TableRef, filter: String?, sort: (column: String, ascending: Bool)?, page: Int, pageSize: Int = 500) -> String`
  - `@MainActor @Observable final class GridEditing { let table: TableRef; let key: [String]; var pending: [RowID: PendingChange]; func setCell(row: Int, column: String, to: Value); func setNull(row: Int, column: String); func addRow(); func deleteRows(_: IndexSet); func revert(); func statements(noBackslashEscapes: Bool) -> [String] }` (`RowID` = row index for loaded rows, negative for new rows).

Behavior: Table data tab = `browseQuery` page + pager (prev/next, "rows 501–1000"), click a header to sort, a filter field accepting a raw `WHERE` expression (user's own SQL, run as typed). Editable only if `editableKey(structure) != nil`; otherwise a banner "Read-only: this table has no primary or unique NOT NULL key". Edited cells/added rows/deleted rows highlighted; cell editor: text field; dates edited as the server's text; context menu "Set NULL"; binary cells not editable. Toolbar Revert / Submit; Submit shows `SubmitPreviewSheet` with the exact statements, then `EditApplier.apply`; on `EditConflict` show "Row N was changed or deleted by someone else — nothing was saved" and keep pending changes; on success reload the page. Query result grids in the editor stay read-only in v1 (spec allows this; mapping arbitrary results to one table is deferred). Structure tab: columns table, indexes table, foreign keys table, DDL in a read-only `SQLTextView` (reuse highlighting).

- [ ] **Step 1: Failing tests:** `browseQuery(TableRef(database:"shop", table:"users"), filter: nil, sort: nil, page: 0)` == ``"SELECT * FROM `shop`.`users` LIMIT 500 OFFSET 0"``; with filter `"id > 1"`, sort `("name", false)`, page 2 → ``"SELECT * FROM `shop`.`users` WHERE (id > 1) ORDER BY `name` DESC LIMIT 500 OFFSET 1000"``; empty/whitespace filter → no WHERE.
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Verify manually:** browse `big` page 3; edit a `users` email, add a row, delete a row → preview shows three statements → Submit → data reloaded; open `nokey` → read-only banner; edit a row, delete it from the mysql CLI in the container, Submit → conflict message, nothing saved; structure tab for `orders` shows the FK and DDL.
- [ ] **Step 6: Commit** `feat(app): table browsing, grid editing, structure view`.

---

### Task 14: Export (CSV, JSON, SQL INSERT)

**Files:**
- Create: `Sources/DataStudioCore/IO/CSV.swift` (writer part), `Sources/DataStudioCore/IO/Exporters.swift`, `Sources/MacDataStudio/ImportExport/ExportSheet.swift`
- Test: `Tests/DataStudioCoreTests/ExporterTests.swift`, `Tests/IntegrationTests/ExportTests.swift`

**Interfaces:**
- Produces:
  - `enum ExportFormat: CaseIterable { case csv, json, sqlInsert }`
  - `protocol RowWriter { mutating func begin(columns: [String]) throws; mutating func write(_ rows: [[Value]]) throws; mutating func finish() throws }`
  - `func makeWriter(_ f: ExportFormat, output: FileHandle, table: TableRef?, noBackslashEscapes: Bool) -> any RowWriter`
  - App: `exportTable(session, TableRef, format, to: URL)` uses `DBConnection.stream(… batchSize: 5000)`; `exportResult(ResultSet, format, to:)` writes the in-memory result.

Formats: CSV — RFC 4180, comma, `\r\n`, header row, quote when a field contains `,` `"` CR or LF, NULL → empty unquoted field, empty string → `""`; bytes → hex `0x…`. JSON — streamed array of objects keyed by column name, `null` for NULL, bytes as base64 string, UTF-8, no pretty print. SQL — `INSERT INTO <table> (cols) VALUES (…),(…);` 100 rows per statement, literals via `sqlLiteral`; result export without a table uses table name `result`.

- [ ] **Step 1: Failing unit tests:** CSV of columns `["a","b"]`, rows `[[.text("x,y"), .null], [.text(""), .text("q\"r")]]` == `"a,b\r\n\"x,y\",\r\n\"\",\"q\"\"r\"\r\n"`; JSON of the same == `[{"a":"x,y","b":null},{"a":"","b":"q\"r"}]` (compare by decoding); SQL with 250 rows → exactly 3 `INSERT` statements.
- [ ] **Step 2: Failing integration test:** export `shop.big` as CSV to a temp file → 200,001 lines; process peak memory growth stays under 100 MB (`task_info` resident size before/after).
- [ ] **Step 3–4:** implement → PASS.
- [ ] **Step 5: Verify manually:** Export… from the table context menu and from a result pane, all three formats open correctly (CSV in Numbers).
- [ ] **Step 6: Commit** `feat: export to CSV, JSON and SQL`.

---

### Task 15: Import CSV and run .sql file

**Files:**
- Modify: `Sources/DataStudioCore/IO/CSV.swift` (parser)
- Create: `Sources/DBClient/Importer.swift`, `Sources/MacDataStudio/ImportExport/ImportCSVSheet.swift`, `Sources/MacDataStudio/ImportExport/RunScriptSheet.swift`
- Test: `Tests/DataStudioCoreTests/CSVParserTests.swift`, `Tests/IntegrationTests/ImporterTests.swift`

**Interfaces:**
- Produces:
  - `struct CSVOptions { var delimiter: Character = ","; var hasHeader = true; var emptyIsNull = false; var nullToken: String? = "\\N" }`
  - `struct CSVReader: Sequence { init(url: URL, options: CSVOptions) throws }` yielding `[Value]` rows (streamed, file never fully loaded); `func header() -> [String]?`
  - `struct ImportError: Error { row: Int; message: String }`
  - `enum Importer { static func importCSV(_ r: CSVReader, into: TableRef, mapping: [Int: String] /* csv column → table column */, on: DBConnection, batchSize: Int = 500, progress: (Int) -> Void) async throws -> Int; static func runScript(_ sql: String, on: DBConnection, progress: (Int, Int) -> Void) async throws }` — importCSV: one transaction, multi-row INSERTs, any error → ROLLBACK and `ImportError` with the 1-based CSV data row of the failing batch's first row plus the server message; runScript: `statementRanges` then executes in order, throws `ScriptError { index: Int; statement: String; underlying: DBError }` at the first failure (no rollback — scripts may contain DDL; the sheet says so).
- [ ] **Step 1: Failing unit tests:** quoted fields with embedded comma, `""`, and CRLF inside quotes parse into one field; `;` delimiter; `\N` → `.null`; `emptyIsNull` true → `.null`, false → `.text("")`; header returned separately; UTF-8 BOM stripped; final line without newline parsed.
- [ ] **Step 2: Failing integration tests** (both): import 1,200 rows into a fresh table → count 1,200; a CSV whose row 701 violates `NOT NULL` → `ImportError` with `row` in 501…1000 and table count unchanged; `runScript("CREATE TABLE t9(a INT); INSERT INTO t9 VALUES (1); INSERT INTO nope VALUES (1); INSERT INTO t9 VALUES (2);")` → `ScriptError.index == 2`, `t9` has 1 row.
- [ ] **Step 3–4:** implement → PASS.
- [ ] **Step 5: UI + manual check:** Import CSV… on a table: file picker → options → mapping (columns matched by header name, case-insensitive, unmatched = skip) → progress → result; Run SQL File… on a connection shows progress and the failing statement.
- [ ] **Step 6: Commit** `feat: CSV import and SQL script runner`.

---

### Task 16: End-to-end pass and release bundle

**Files:**
- Create: `README.md` (build: `scripts/build-deps.sh && scripts/bundle.sh`; tests; Docker)

- [ ] **Step 1:** `swift test` (Docker up) → all suites PASS; paste summary.
- [ ] **Step 2:** `scripts/bundle.sh`; on the bundled app walk the spec's ten goals once against MySQL and once against MariaDB through the SSH container (profile with SSH → `127.0.0.1:12222`, remote host `mariadb`).
- [ ] **Step 3:** `otool -L` shows only system libraries; app launches from `/Applications` after copying.
- [ ] **Step 4: Commit** `docs: README and release bundle`.

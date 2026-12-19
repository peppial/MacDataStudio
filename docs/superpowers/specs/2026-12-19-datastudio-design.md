# MacDataStudio — design

Date: 2026-12-19
Status: draft, awaiting approval

## Intent

A free, native macOS database tool for **MySQL and MariaDB only**, in the spirit of
DataGrip's MySQL support. The reason it exists: the free Mac tools (Sequel Ace,
TablePlus free tier) run queries fine but have weak or missing autocomplete;
DataGrip has good autocomplete but costs money. **Schema-aware SQL autocomplete is
the core of the product**; everything else supports a daily query-and-edit workflow.

Success: the user can replace their current tool for day-to-day work: connect
(including through SSH), write queries with autocomplete that knows the schema,
browse and edit table data, inspect table structure, and move data in and out.

## Goals (v1)

1. **Connections**: saved connection profiles; host, port, user, password
   (password in macOS Keychain), default database, SSL (off / required / verify CA,
   optional CA/client cert files). Works against MySQL 5.7, 8.x and MariaDB 10.x/11.x.
2. **SSH tunnels**: per connection, optional tunnel via the system `/usr/bin/ssh`
   (see Approaches). Fields: SSH host, port, user, optional identity file. Honors the
   user's `~/.ssh/config`, agent, jump hosts and all key types for free.
3. **Schema browser** (sidebar): connections → databases → tables / views; refresh.
4. **SQL editor with autocomplete** (the core; detail below). Run the statement
   under the cursor, the selection, or the whole script. Cancel a running query.
   Multiple editor tabs per connection.
5. **Results grid**: shows results of each statement; multiple result sets shown as
   separate tabs; NULL shown distinctly; copy cells/rows.
6. **Browse table data**: open a table without writing SQL; paged (500 rows/page —
   builder may tune), sort by column header, a simple WHERE filter field.
7. **Edit in the grid**: edit cells, add rows, delete rows. Changes are held as
   pending (highlighted) until **Submit**; a preview shows the exact
   UPDATE/INSERT/DELETE statements before they run; Submit runs them in one
   transaction; **Revert** discards. Editing is only enabled when the table has a
   primary key (or a unique NOT NULL key); otherwise the grid is read-only and says why.
   Query result grids are editable only when the result maps cleanly to one table
   with its key present — otherwise read-only. (Builder may make all query results
   read-only in v1 if that mapping proves unreliable; table browsing must be editable.)
8. **Table structure** (read-only): columns (name, type, nullable, default, extra,
   comment), indexes, foreign keys, and the `SHOW CREATE TABLE` DDL with SQL
   highlighting.
9. **Export**: query results or a whole table → CSV, JSON, SQL INSERT statements.
   Full-table export streams rows; must not load the table into memory.
10. **Import**: CSV → existing table with a column-mapping step (header row option,
    delimiter, NULL handling), inserted in batches inside a transaction, with
    an error report. Run a `.sql` file against the connection, stopping on first error
    and reporting the failing statement.

### Autocomplete — required behavior

- Sources: keywords and built-in functions for the connected server flavor
  (MySQL vs MariaDB), databases, tables, views, columns, and (nice-to-have)
  stored routines.
- Schema metadata is loaded from `information_schema` on connect, cached per
  connection, refreshed manually (and after DDL run from the editor — builder's call).
  Loading must not block typing; large schemas (thousands of tables) must stay snappy.
- Context-aware:
  - after `FROM`, `JOIN`, `UPDATE`, `INTO`, `TABLE` → tables/views (and `db.` → that db's tables);
  - after `alias.` or `table.` → that table's columns, resolving aliases declared
    anywhere in the current statement (including ones declared after the cursor,
    e.g. typing the SELECT list before the FROM);
  - in `SELECT` list, `WHERE`, `ON`, `GROUP BY`, `ORDER BY`, `SET` → columns of
    tables in the current statement, then functions/keywords;
  - otherwise keywords.
- Popup appears as you type (no hotkey needed), also on ⌃Space; Tab/Return accepts;
  Esc dismisses. Matching is prefix-first, then fuzzy/substring.
- Never suggest syntax that's wrong for the connected server flavor.
- Implementation is a tokenizer + statement-local context analysis, not a full SQL
  grammar. It must tolerate incomplete/invalid SQL (the user is mid-typing).

## Non-goals (v1)

ER diagrams; editing table structure (ALTER via UI); refactoring; query history
search; visual EXPLAIN; user/privilege management; full-database dumps (use
`mysqldump`); any other database engine; iCloud sync; Mac App Store distribution.

## Anti-goals

- Autocomplete that lags typing or suggests wrong things — that's the whole reason
  the app exists; a slow or dumb completion popup is a failed product.
- Grid edits that can hit the wrong row (no edits without a key; always show SQL first).
- Silent data loss on import/export (partial imports must be rolled back or reported).
- Storing passwords anywhere but Keychain.

## Constraints

- macOS native: Swift, SwiftUI app shell; **AppKit for the SQL editor (NSTextView-based)
  and for grids (NSTableView-based)** — SwiftUI's Table/TextEditor are too slow/limited.
- Minimum macOS 14 (builder's call; dev machine runs macOS 27).
- The dev machine has **Command Line Tools only, no Xcode**. Build with Swift Package
  Manager; a script assembles, ad-hoc signs and launches `MacDataStudio.app`.
  Homebrew and Docker are available; `cmake` is not installed yet.
- Free; distributed as a downloadable `.app` (notarization out of scope for v1).
- Repo: https://github.com/peppial/DataStudio.git (main branch).

## Approaches considered

**Database driver**
- **A. MariaDB Connector/C (`libmariadb`) wrapped in Swift — chosen.** Official client;
  supports every auth plugin on both servers (`caching_sha2_password`, `ed25519`,
  native), TLS, multi-result sets, and `mysql_real_escape_string`. Cost: a C library
  (plus OpenSSL) has to be built and bundled — about a day of build plumbing. LGPL,
  fine for a free app when linked appropriately.
- B. `mysql-nio` (pure Swift). Easiest to add, but no MariaDB `ed25519` auth and rough
  edges with MariaDB types/MySQL 8 auth — rejected; it undercuts "MySQL/MariaDB done properly".

**SSH tunnels**
- **A. Spawn system `/usr/bin/ssh -N -L <localport>:<dbhost>:<dbport>` — chosen.** Gets
  `~/.ssh/config`, agent, ProxyJump and all key types for free (Sequel Ace does the same).
- B. In-process `swift-nio-ssh` — rejected: no RSA keys, no ssh config, would rebuild OpenSSH.

## Decisions made with the user

- MySQL + MariaDB only; native Mac.
- v1 scope = the ten goals above, SSH tunnels included.
- Driver: Connector/C. Tunnels: system ssh.

## Calls I made (user can override)

- Grid edits are pending until Submit, with an SQL preview; one transaction.
- Edits require a primary key or unique NOT NULL key.
- Export formats CSV / JSON / SQL INSERT; import CSV + run `.sql` file.
- Structure view is read-only.
- SSH password auth (not just keys/agent): supported via an `SSH_ASKPASS` helper that
  reads the SSH password from Keychain; `BatchMode` otherwise. Host-key prompts for
  unknown hosts are surfaced to the user, not auto-accepted.
- Tunnel local port: pick a free ephemeral port; use `ExitOnForwardFailure=yes`;
  wait until the port accepts before connecting the driver; kill the ssh process on
  disconnect/quit; show ssh's stderr on failure.
- Query results capped at a configurable row limit (default 1,000) with a "fetch all"
  action, so a careless `SELECT *` can't hang the app.
- Cancel = `KILL QUERY <thread id>` on a second short-lived connection.
- Each open connection gets its own serial background queue/actor for blocking
  Connector/C calls; the UI never blocks.
- Several connections can be open at once (one window, sidebar lists all).
- Each editor tab has a current-database picker (issues `USE`); tabs can open/save
  `.sql` files; unsaved tab contents are restored on relaunch.
- Grid cell editing: text field for strings/numbers, ISO text for dates/times, a
  "Set NULL" action; BLOB/binary cells show size + hex preview and are read-only in v1.
- Light and dark mode follow the system.

## Left to the builder

- Module layout, type names, concurrency details (actors vs queues).
- How Connector/C and OpenSSL are built and linked (static preferred so the `.app`
  has no external dylib deps; bundling dylibs with fixed install names is acceptable).
  Pin versions.
- Syntax highlighting implementation.
- Where connection profiles live (JSON in Application Support is fine; secrets in Keychain).
- Exact grid paging size, keyboard shortcuts beyond ⌘↩ (run) and ⌃Space (complete).

## Review process (decided with the user)

After each implementation task, before moving on, the task's diff is reviewed by
**GitHub Copilot CLI** (installed locally, v1.0.117) as an independent reviewer,
running read-only:

```sh
copilot -s --no-ask-user \
  --allow-tool='shell(git diff:*)' --allow-tool='shell(git show:*)' --allow-tool='shell(git log:*)' \
  --deny-tool='write' \
  -p "Review the changes in git diff <BASE_SHA>..HEAD in this repo (a native macOS MySQL/MariaDB client; design in docs/superpowers/specs/2026-12-19-datastudio-design.md). Report only real problems: bugs, crashes, data-loss or SQL-injection risks, threading issues, and departures from the design. For each: file:line, the problem, a concrete failure case. Say 'no issues' if there are none."
```

Claude verifies each finding against the code, fixes the real ones, and notes
dismissed ones with a reason in the task's summary. Nothing is pushed for review.
The plan may wrap this in `scripts/copilot-review.sh <base-sha>`.

## Testing

- Unit tests (no server): tokenizer, autocomplete context analysis (table of
  "SQL with cursor → expected suggestion kinds/items"), SQL generation for grid edits
  (quoting/escaping, NULLs, binary), CSV parse/write, JSON/INSERT export.
- Integration tests against Docker containers: MySQL 8.4 and MariaDB 11 (and a
  `linuxserver/openssh-server`-style container for the tunnel path). Cover connect
  (both auth plugins, TLS), metadata load, query, multi-result, cancel, grid edit
  round-trip, import/export round-trip. Skipped automatically if Docker isn't running.

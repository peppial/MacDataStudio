# MacDataStudio

MacDataStudio is a free, native macOS database tool for MySQL and MariaDB only. Its core is schema-aware SQL autocomplete: the editor knows your databases, tables, views and columns, and suggests them as you type. The rest of the app supports a daily query-and-edit workflow: connect (optionally through SSH), browse and edit table data, inspect structure, and import or export data.

## Features

- **Connections:** saved profiles with host, port, user, default database and SSL (off, required, or verify CA, with optional CA and client certificate files). Designed for MySQL 5.7 and 8.x and MariaDB 10.x and 11.x. Tested against MySQL 8.4 and MariaDB 11.4.
- **SSH tunnels:** per connection, through the system `/usr/bin/ssh`. Honors `~/.ssh/config`, the agent, jump hosts and your keys.
- **Schema browser:** connections, databases, tables and views in the sidebar, with refresh.
- **SQL editor with autocomplete:** context-aware suggestions for tables, columns, aliases, functions and keywords, matched to the connected server flavor. Run the statement under the cursor, the selection or the whole script. Cancel a running query. Multiple tabs per connection.
- **Results grid:** one tab per result set, NULLs shown distinctly, copy a cell (context menu) or rows (⌘C), and a row limit with a "fetch all" action.
- **Browse table data:** paged table view, sort by column header, and a WHERE filter.
- **Edit in the grid:** edit, add and delete rows. Changes stay pending until you Submit. A preview shows the exact SQL, and Submit runs it in one transaction. Editing needs a primary key or a unique NOT NULL key.
- **Table structure (read-only):** columns, indexes, foreign keys and `SHOW CREATE TABLE` DDL.
- **Export:** query results or a whole table to CSV, JSON or SQL INSERT statements. Full-table export streams rows.
- **Import:** CSV into an existing table with column mapping, inserted in batches inside a transaction. Run a `.sql` file, stopping on the first error and reporting the statement that failed.

## Requirements

- macOS 14 or later
- Apple Silicon (arm64)
- Command Line Tools (`xcode-select --install`). Full Xcode is not required.
- Homebrew, for building the bundled MariaDB Connector/C

## Build

```sh
scripts/build-deps.sh && scripts/bundle.sh
```

- `build-deps.sh` builds a static MariaDB Connector/C 3.4.12 into `vendor/`. It runs once and is skipped afterwards.
- `bundle.sh` builds the release binary, assembles `MacDataStudio.app` and signs it with the `MacDataStudio Dev` identity, or ad hoc if there is none.
- `make-signing-cert.sh` (run once) creates that self-signed identity in your login keychain. With it the app keeps one identity across rebuilds, so the Keychain's "Always Allow" answer sticks. Ad-hoc builds ask again after every rebuild.

The app ends up at `build/MacDataStudio.app`. Open it with `open build/MacDataStudio.app`, or drag it to `/Applications`.

## Tests

Unit tests need no server:

```sh
swift test --filter DataStudioCoreTests
```

Integration tests run against the Docker containers in `docker/compose.yml`:

```sh
docker compose -f docker/compose.yml up -d
swift test --filter IntegrationTests
```

| Service | Host port | Notes |
|---|---|---|
| MySQL 8.4 | `127.0.0.1:13306` | database `shop` |
| MariaDB 11.4 | `127.0.0.1:13307` | database `shop` |
| OpenSSH (tunnel tests) | `127.0.0.1:12222` | user `tunnel`, test key in `docker/ssh/` |

The integration tests skip automatically when Docker is not running. Stop the containers with `docker compose -f docker/compose.yml down`.

## Where data lives

- **Connection profiles:** `~/Library/Application Support/MacDataStudio/connections.json`. Passwords are never stored here.
- **Passwords:** the macOS Keychain, under the service `com.peppial.MacDataStudio`. This covers database passwords and SSH passwords.
- **Editor tabs:** saved under the same Application Support folder, in `tabs/`, and restored on relaunch.
- **Override:** set `DS_APPDATA_DIR` to a directory to use it instead of Application Support. Tests and smoke runs use this to keep your real data untouched.

## Known limits

- Last writer wins on non-key columns: a submitted edit overwrites whatever another client changed in the meantime.
- OpenSSL comes from Homebrew and is built for a newer macOS than the minimum; the app itself sets macOS 14 as its minimum OS.

## License

TBD.

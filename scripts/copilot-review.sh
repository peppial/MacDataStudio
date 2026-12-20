#!/bin/bash
# Usage: scripts/copilot-review.sh BASE_SHA  -- read-only Copilot review of BASE_SHA..HEAD
set -euo pipefail
BASE=${1:-}
[ -n "$BASE" ] || { echo "usage: $0 BASE_SHA" >&2; exit 2; }
cd "$(dirname "$0")/.."
copilot -s --no-ask-user \
  --allow-tool='shell(git diff:*)' --allow-tool='shell(git show:*)' --allow-tool='shell(git log:*)' \
  --deny-tool='write' \
  -p "Review the changes in git diff $BASE..HEAD in this repo (a native macOS MySQL/MariaDB client; design in docs/superpowers/specs/2026-12-19-datastudio-design.md). Report only real problems: bugs, crashes, data-loss or SQL-injection risks, threading issues, and departures from the design. For each: file:line, the problem, a concrete failure case. Say 'no issues' if there are none."

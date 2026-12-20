#!/bin/bash
# Usage: scripts/foundry-review.sh BASE_SHA  -- review BASE_SHA..HEAD with a model in the Azure AI Foundry project.
# Auth: FOUNDRY_API_KEY, else Keychain item "foundry-api-key", else the az CLI login (needs the "Azure AI User" role on the resource).
set -euo pipefail
BASE=${1:-}
[ -n "$BASE" ] || { echo "usage: $0 BASE_SHA" >&2; exit 2; }
cd "$(dirname "$0")/.."
ENDPOINT=${FOUNDRY_ENDPOINT:-https://matura.services.ai.azure.com/api/projects/Matura-proj}
MODEL=${FOUNDRY_MODEL:-gpt-5.6-terra}

PROMPT="Review this diff of a native macOS MySQL/MariaDB client (Swift). Report only real problems: bugs, crashes, data-loss or SQL-injection risks, threading issues, and departures from the design summary below. For each: file:line, the problem, a concrete failure case. Say 'no issues' if there are none.

## Design summary
$(sed -n '1,140p' docs/superpowers/specs/2026-12-19-datastudio-design.md)

## Diff ($BASE..HEAD)
$(git log --oneline "$BASE"..HEAD)
$(git diff -U10 "$BASE"..HEAD)"

KEY=${FOUNDRY_API_KEY:-$(security find-generic-password -s foundry-api-key -w 2>/dev/null || launchctl getenv FOUNDRY_API_KEY 2>/dev/null || true)}
HDR=$(mktemp) && chmod 600 "$HDR" && trap 'rm -f "$HDR"' EXIT # header in a private file, so the key is not in `ps`
if [ -n "$KEY" ]; then printf 'api-key: %s\n' "$KEY" > "$HDR"
else printf 'Authorization: Bearer %s\n' "$(az account get-access-token --resource https://ai.azure.com --query accessToken -o tsv)" > "$HDR"
fi
AUTH=(-H @"$HDR")

jq -n --arg m "$MODEL" --arg p "$PROMPT" '{model: $m, messages: [{role: "user", content: $p}]}' |
  curl -sS -m 600 "${AUTH[@]}" -H "Content-Type: application/json" -d @- "$ENDPOINT/openai/v1/chat/completions" |
  jq -r '.choices[0].message.content // ("Foundry error: " + (.error.message // tostring))'

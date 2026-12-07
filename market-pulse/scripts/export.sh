#!/usr/bin/env bash
# Re-export the Market Pulse dashboard and workflows from Datadog into market-pulse/.
#
# Usage:
#   DD_API_KEY=... DD_APP_KEY=... [DD_SITE=datadoghq.com] market-pulse/scripts/export.sh
#
# The application key needs the dashboards_read and workflows_read scopes.
# Keys are read from the environment only. They are passed to curl on stdin, so
# they never show up in the process list, and the export is aborted if anything
# that looks like a key ends up in the output.
#
# Requires bash, curl (7.55+) and jq (1.6+).

set -euo pipefail

: "${DD_API_KEY:?Set DD_API_KEY to a Datadog API key}"
: "${DD_APP_KEY:?Set DD_APP_KEY to a Datadog application key}"
DD_SITE="${DD_SITE:-datadoghq.com}"
API="https://api.${DD_SITE}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

DASHBOARD_ID="8eu-6pf-v7h"

# <output file name>:<workflow ID>
WORKFLOWS=(
  "stock-quotes-to-metrics:341f502d-6f3c-4d48-abed-65ec5e24691d"
  "connector-health-check:22849322-ce40-458d-855a-c4d16862de9b"
  "alpha-vantage-health-check:895c8bae-0fcc-4d74-a903-14d7ed471f1e"
  "news-sentiment-and-price-projections:1a30882e-2ee6-40c0-905a-440f7dcaef36"
  "sentiment-and-projection-per-ticker:b0204132-bf6e-426c-b279-e959acc1feaf"
)

for cmd in curl jq; do
  command -v "$cmd" >/dev/null || { echo "error: $cmd is required" >&2; exit 1; }
done

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/out/dashboards" "$tmp/out/workflows"

# dd_get PATH OUTFILE: GET a Datadog API path and save the response body.
dd_get() {
  local path="$1" out="$2" status
  status="$(printf 'DD-API-KEY: %s\nDD-APPLICATION-KEY: %s\n' "$DD_API_KEY" "$DD_APP_KEY" |
    curl -sS -H @- -H 'Accept: application/json' -o "$out" -w '%{http_code}' "${API}${path}")"
  if [[ "$status" != 2* ]]; then
    echo "error: GET ${path} returned HTTP ${status}:" >&2
    cat "$out" >&2
    echo >&2
    exit 1
  fi
}

# Dashboard: drop the read-only fields so the file can be POSTed to /api/v1/dashboard.
echo "Exporting dashboard ${DASHBOARD_ID}"
dd_get "/api/v1/dashboard/${DASHBOARD_ID}" "$tmp/dashboard.json"
jq 'del(.id, .author_handle, .author_name, .created_at, .modified_at, .url)' \
  "$tmp/dashboard.json" > "$tmp/out/dashboards/market-pulse.json"

# Workflows: keep name, description, tags and spec, wrapped as a POST /api/v2/workflows body.
for entry in "${WORKFLOWS[@]}"; do
  name="${entry%%:*}"
  id="${entry#*:}"
  echo "Exporting workflow ${id} -> workflows/${name}.json"
  dd_get "/api/v2/workflows/${id}" "$tmp/workflow.json"
  jq '{data: {type: "workflows", attributes: (
        .data.attributes | {name, description, tags, spec} | with_entries(select(.value != null))
      )}}' "$tmp/workflow.json" > "$tmp/out/workflows/${name}.json"
done

# Refuse to write anything containing the keys used here or a string shaped like a
# Datadog API key (32 hex chars) or application key (40 hex chars).
leaks=0
for f in "$tmp"/out/*/*.json; do
  rel="${f#"$tmp/out/"}"
  while IFS= read -r p; do
    echo "error: possible credential in ${rel} at .${p}" >&2
    leaks=1
  done < <(jq -r '
    paths(strings and (
      contains($ENV.DD_API_KEY) or contains($ENV.DD_APP_KEY)
      or test("\\b[0-9a-fA-F]{32}([0-9a-fA-F]{8})?\\b")
    )) | map(tostring) | join(".")' "$f")
done
if (( leaks )); then
  echo "Nothing was written. Remove the value(s) above from Datadog and re-run." >&2
  exit 1
fi

cp -R "$tmp/out/." "$ROOT/"
echo "Wrote dashboards/market-pulse.json and ${#WORKFLOWS[@]} workflows under ${ROOT}"

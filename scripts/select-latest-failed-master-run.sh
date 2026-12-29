#!/usr/bin/env bash
set -euo pipefail

repository="${1:-${GITHUB_REPOSITORY:-jonbaldie/varnish}}"

runs_json="$(
  gh run list \
    --repo "$repository" \
    --workflow docker.yml \
    --branch master \
    --event push \
    --status failure \
    --limit 100 \
    --json databaseId,createdAt,headBranch,event,conclusion
)"

printf '%s' "$runs_json" | python3 -c '
from datetime import datetime
import json
import sys

try:
    runs = json.load(sys.stdin)
except (json.JSONDecodeError, UnicodeDecodeError) as error:
    raise SystemExit(f"FAIL: could not decode workflow runs: {error}")

if not isinstance(runs, list):
    raise SystemExit("FAIL: GitHub returned a non-list workflow run result")

candidates = []
for run in runs:
    if not isinstance(run, dict):
        continue
    if (
        run.get("headBranch") != "master"
        or run.get("event") != "push"
        or run.get("conclusion") != "failure"
    ):
        continue
    run_id = run.get("databaseId")
    created_at = run.get("createdAt")
    if not isinstance(run_id, int) or run_id <= 0:
        raise SystemExit("FAIL: GitHub returned a failed master run with an invalid databaseId")
    if not isinstance(created_at, str):
        raise SystemExit(f"FAIL: failed master run {run_id} has no createdAt timestamp")
    try:
        timestamp = datetime.fromisoformat(created_at.replace("Z", "+00:00"))
    except ValueError:
        raise SystemExit(
            f"FAIL: failed master run {run_id} has invalid createdAt timestamp {created_at!r}"
        )
    candidates.append((timestamp, run_id))

if not candidates:
    raise SystemExit("FAIL: no failed master push run exists for docker.yml")

latest_timestamp = max(timestamp for timestamp, _ in candidates)
latest = [(timestamp, run_id) for timestamp, run_id in candidates if timestamp == latest_timestamp]
if len(latest) != 1:
    raise SystemExit(
        "FAIL: latest failed master push run is ambiguous "
        f"({len(latest)} runs share timestamp {latest_timestamp.isoformat()})"
    )

print(latest[0][1])
'

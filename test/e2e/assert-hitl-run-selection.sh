#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
selector="$repo_root/scripts/select-latest-failed-master-run.sh"
scratch="$repo_root/.hitl-run-selection-$$"
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch"

cat >"$scratch/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

expected=(
  run list
  --repo jonbaldie/varnish
  --workflow docker.yml
  --branch master
  --event push
  --status failure
  --limit 100
  --json databaseId,createdAt,headBranch,event,conclusion
)
if [ "$#" -ne "${#expected[@]}" ]; then
  printf 'unexpected gh argument count: %s\n' "$*" >&2
  exit 2
fi
for ((index = 0; index < "$#"; index++)); do
  position=$((index + 1))
  if [ "${!position}" != "${expected[$index]}" ]; then
    printf 'unexpected gh arguments: %s\n' "$*" >&2
    exit 2
  fi
done
cat "${FAKE_GH_RUNS:?FAKE_GH_RUNS must be set}"
EOF
chmod +x "$scratch/gh"

run_selector() {
  local json="$1"
  printf '%s' "$json" >"$scratch/runs.json"
  PATH="$scratch:$PATH" FAKE_GH_RUNS="$scratch/runs.json" \
    "$selector" jonbaldie/varnish
}

selected="$(run_selector '[
  {"databaseId":100,"createdAt":"2026-12-27T01:00:00Z","headBranch":"master","event":"push","conclusion":"failure"},
  {"databaseId":102,"createdAt":"2026-12-29T01:00:00Z","headBranch":"master","event":"push","conclusion":"failure"},
  {"databaseId":101,"createdAt":"2026-12-28T01:00:00Z","headBranch":"master","event":"push","conclusion":"failure"}
]')"
if [ "$selected" != "102" ]; then
  echo "FAIL: expected newest failed master run 102, got '$selected'" >&2
  exit 1
fi

if output="$(run_selector '[]' 2>&1)"; then
  echo "FAIL: empty workflow list unexpectedly succeeded with '$output'" >&2
  exit 1
fi
if [[ "$output" != *"no failed master push run"* ]]; then
  echo "FAIL: empty workflow list produced unexpected error: $output" >&2
  exit 1
fi

if output="$(run_selector '[
  {"databaseId":200,"createdAt":"2026-12-29T01:00:00Z","headBranch":"master","event":"push","conclusion":"failure"},
  {"databaseId":201,"createdAt":"2026-12-29T01:00:00+00:00","headBranch":"master","event":"push","conclusion":"failure"}
]' 2>&1)"; then
  echo "FAIL: tied newest workflow runs unexpectedly succeeded with '$output'" >&2
  exit 1
fi
if [[ "$output" != *"ambiguous"* ]] || [[ "$output" != *"2 runs"* ]]; then
  echo "FAIL: tied workflow runs produced unexpected error: $output" >&2
  exit 1
fi

echo "OK: selected unique newest failed master run and rejected no-result/ambiguous cases"

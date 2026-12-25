#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
runner="$repo_root/scripts/run-docker-gates.sh"
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

set +e
output="$(TMPDIR="$tmpdir" DOCKER_HOST=unix:///nonexistent/docker.sock bash "$runner" 2>&1)"
status=$?
set -e

if [ "$status" -eq 0 ]; then
  echo "FAIL: run-docker-gates.sh returned 0 when docker build failed"
  echo "$output"
  exit 1
fi

if echo "$output" | grep -q '=== safe gates PASSED ==='; then
  echo "FAIL: run-docker-gates.sh printed PASSED after build failure"
  echo "$output"
  exit 1
fi

if echo "$output" | grep -q '=== running gates'; then
  echo "FAIL: run-docker-gates.sh continued to gates after build failure"
  echo "$output"
  exit 1
fi

echo "$output" | grep -q 'Safe gates FAILED' || {
  echo "FAIL: run-docker-gates.sh did not report Safe gates FAILED"
  echo "$output"
  exit 1
}

echo "OK: run-docker-gates.sh propagates build failure without false PASS"

#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
runner="$repo_root/scripts/run-docker-gates.sh"
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
mkdir -p "$tmpdir/docker-config"

set +e
build_output="$(env -u DOCKER_CONTEXT -u BUILDX_BUILDER \
  TMPDIR="$tmpdir" \
  DOCKER_CONFIG="$tmpdir/docker-config" \
  DOCKER_HOST="unix://$tmpdir/missing-docker.sock" \
  bash "$runner" nonexistent-gate-target 2>&1)"
build_status=$?
set -e

if [ "$build_status" -eq 0 ]; then
  echo "FAIL: run-docker-gates.sh returned 0 when docker build failed"
  echo "$build_output"
  exit 1
fi

if echo "$build_output" | grep -q '=== safe gates PASSED ==='; then
  echo "FAIL: run-docker-gates.sh printed PASSED after build failure"
  echo "$build_output"
  exit 1
fi

if echo "$build_output" | grep -q '=== running gates'; then
  echo "FAIL: run-docker-gates.sh continued to gates after build failure"
  echo "$build_output"
  exit 1
fi

echo "$build_output" | grep -q 'Safe gates FAILED' || {
  echo "FAIL: run-docker-gates.sh did not report Safe gates FAILED on build error"
  echo "$build_output"
  exit 1
}

if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  set +e
  make_output="$(TMPDIR="$tmpdir" bash "$runner" nonexistent-gate-target 2>&1)"
  make_status=$?
  set -e

  if [ "$make_status" -eq 0 ]; then
    echo "FAIL: run-docker-gates.sh returned 0 when make failed"
    echo "$make_output"
    exit 1
  fi

  if echo "$make_output" | grep -q '=== safe gates PASSED ==='; then
    echo "FAIL: run-docker-gates.sh printed PASSED after make failure"
    echo "$make_output"
    exit 1
  fi

  echo "$make_output" | grep -q '=== running gates' || {
    echo "FAIL: make-failure check did not reach gate execution"
    echo "$make_output"
    exit 1
  }

  echo "$make_output" | grep -q 'Safe gates FAILED' || {
    echo "FAIL: run-docker-gates.sh did not report Safe gates FAILED on make error"
    echo "$make_output"
    exit 1
  }
fi

echo "OK: run-docker-gates.sh propagates build and gate failures without false PASS"

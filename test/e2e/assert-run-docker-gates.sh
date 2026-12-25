#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
runner="$repo_root/scripts/run-docker-gates.sh"
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
mkdir -p "$tmpdir/docker-config"

for bad_arg in "-n" "-j4" "IMAGE=override"; do
  set +e
  arg_output="$(TMPDIR="$tmpdir" bash "$runner" "$bad_arg" 2>&1)"
  arg_status=$?
  set -e
  if [ "$arg_status" -eq 0 ]; then
    echo "FAIL: run-docker-gates.sh accepted invalid target argument '$bad_arg'"
    echo "$arg_output"
    exit 1
  fi
  echo "$arg_output" | grep -q "invalid Make target" || {
    echo "FAIL: run-docker-gates.sh did not reject invalid target '$bad_arg' cleanly"
    echo "$arg_output"
    exit 1
  }
done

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

set +e
tee_output="$(env -u DOCKER_CONTEXT -u BUILDX_BUILDER \
  TMPDIR="$tmpdir/nonexistent-log-dir" \
  DOCKER_CONFIG="$tmpdir/docker-config" \
  DOCKER_HOST="unix://$tmpdir/missing-docker.sock" \
  bash "$runner" nonexistent-gate-target 2>&1)"
tee_status=$?
set -e

if [ "$tee_status" -eq 0 ]; then
  echo "FAIL: run-docker-gates.sh returned 0 when log write and build failed"
  echo "$tee_output"
  exit 1
fi

if echo "$tee_output" | grep -q '=== safe gates PASSED ==='; then
  echo "FAIL: run-docker-gates.sh printed PASSED when log write failed"
  echo "$tee_output"
  exit 1
fi

if echo "$tee_output" | grep -q 'diagnostics preserved'; then
  echo "FAIL: run-docker-gates.sh claimed diagnostics preserved when tee failed"
  echo "$tee_output"
  exit 1
fi

echo "$tee_output" | grep -q 'could not write diagnostics' || {
  echo "FAIL: run-docker-gates.sh did not report log write failure"
  echo "$tee_output"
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

  set +e
  tee_only_output="$(TMPDIR="$tmpdir/nonexistent-log-dir" bash "$runner" test-makefile-shell 2>&1)"
  tee_only_status=$?
  set -e

  if [ "$tee_only_status" -eq 0 ]; then
    echo "FAIL: run-docker-gates.sh returned 0 when tee failed after passing gate"
    echo "$tee_only_output"
    exit 1
  fi

  if echo "$tee_only_output" | grep -q '=== safe gates PASSED ==='; then
    echo "FAIL: run-docker-gates.sh printed PASSED when tee failed after passing gate"
    echo "$tee_only_output"
    exit 1
  fi

  echo "$tee_only_output" | grep -q '=== Test: Makefile shell compatibility PASSED ===' || {
    echo "FAIL: tee-only check did not pass the underlying gate"
    echo "$tee_only_output"
    exit 1
  }

  echo "$tee_only_output" | grep -q 'Safe gates FAILED: could not write diagnostics' || {
    echo "FAIL: run-docker-gates.sh did not report tee-only log write failure after passing gate"
    echo "$tee_only_output"
    exit 1
  }

  echo "OK: run-docker-gates.sh validates targets and propagates build, gate, and log failures"
else
  echo "INFO: skipping live-Docker make-failure and tee-only-failure checks (Docker daemon unavailable)"
  echo "OK: run-docker-gates.sh validates targets and propagates build and combined log failures (live-Docker checks skipped)"
fi

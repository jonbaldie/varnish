#!/usr/bin/env bash
# Safe full-gate runner for #176.
#
# Builds a disposable image tag, then runs the complete Docker gates serially
# with that tag. Every test container in the gates is already capped with
# --cpus/--memory/--pids-limit (daemon Varnish: 1 CPU / 2g / 512; short-lived
# checks and helpers: 1 CPU / 512m / 100; nginx/Python helpers: 256m/100) and
# every published test port is bound to 127.0.0.1. Compose services carry the
# same limits via deploy.resources.limits and publish on loopback only.
# The disposable image is removed on exit; output is teed to a log file so
# failure diagnostics are preserved.
set -euo pipefail

cd "$(dirname "$0")/.."

IMAGE="varnish-176-gates-$$:test"
LOG="${TMPDIR:-/tmp}/varnish-176-gates-$$.log"
TARGETS=("$@")
if [ "${#TARGETS[@]}" -eq 0 ]; then
  TARGETS=(test test-e2e-hard)
fi

for target in "${TARGETS[@]}"; do
  if [[ ! "$target" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    echo "Safe gates FAILED: invalid Make target '$target'" >&2
    exit 2
  fi
done

cleanup() {
  docker image rm -f "$IMAGE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "Safe gates: disposable image $IMAGE (log: $LOG)"
echo "Safe gates: serial run, COMPOSE_PARALLEL_LIMIT=1 make -j1 ${TARGETS[*]}"

set +e
(
  echo "=== building disposable image $IMAGE ==="
  docker build -t "$IMAGE" . || exit $?
  echo "=== running gates with IMAGE=$IMAGE VARNISH_IMAGE=$IMAGE ==="
  COMPOSE_PARALLEL_LIMIT=1 VARNISH_IMAGE="$IMAGE" make -j1 IMAGE="$IMAGE" -- "${TARGETS[@]}" || exit $?
) 2>&1 | tee "$LOG"
pipe_status=("${PIPESTATUS[@]}")
status=${pipe_status[0]}
tee_status=${pipe_status[1]}
set -e

if [ "$status" -ne 0 ] && [ "$tee_status" -ne 0 ]; then
  echo "Safe gates FAILED (exit $status); could not write diagnostics to $LOG (tee exit $tee_status)" >&2
  exit "$status"
fi
if [ "$status" -ne 0 ]; then
  echo "Safe gates FAILED (exit $status); diagnostics preserved in $LOG" >&2
  exit "$status"
fi
if [ "$tee_status" -ne 0 ]; then
  echo "Safe gates FAILED: could not write diagnostics to $LOG (exit $tee_status)" >&2
  exit "$tee_status"
fi
echo "=== safe gates PASSED ===" >> "$LOG"
echo "=== safe gates PASSED ==="
echo "Safe gates log: $LOG"

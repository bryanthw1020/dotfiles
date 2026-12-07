#!/usr/bin/env bash
# Context Lifecycle Policy A/B evaluation runner.
#
# Builds isolated Kilo configs for Arm A (main prompts, policy off) and Arm B
# (current branch prompts, policy on), starts an ephemeral OTLP collector, runs
# matched tasks in isolated /tmp Node 22 sandboxes, collects numeric metrics, and
# writes an anonymized summary to .tool-output/kilo/.
#
# Usage:
#   ./run-eval.sh --smoke            # 1 lightweight task, Arm B, OTLP receipt check
#   ./run-eval.sh --pilot            # 3 matched tasks, Arm A and Arm B
#   ./run-eval.sh --tasks 10         # first N tasks, Arm A and Arm B
#   ./run-eval.sh --smoke --no-otel  # skip Docker/OTLP
#   ./run-eval.sh --pilot --keep-raw # retain raw run artifacts outside the repo
#
# Environment overrides:
#   TASK_TIMEOUT=240        per-task seconds (default 240)
#   OTEL_IMAGE=image:tag    collector image (default pinned contrib image)
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(git -C "$SCRIPT_DIR/../.." rev-parse --show-toplevel)
TASKS_FILE="$SCRIPT_DIR/tasks.json"
OTEL_CONFIG="$SCRIPT_DIR/otel-collector-config.yaml"
SANDBOX_TEMPLATE="$SCRIPT_DIR/sandbox"
METRICS_PY="$SCRIPT_DIR/eval_metrics.py"

MODE=""
TASK_COUNT=3
TASK_TIMEOUT="${TASK_TIMEOUT:-240}"
OTEL_IMAGE="${OTEL_IMAGE:-otel/opentelemetry-collector-contrib:0.121.0}"
EVAL_MODEL="${EVAL_MODEL:-deepseek/deepseek-flash}"
OTEL_ENABLED=1
KEEP_RAW=0
OTEL_RESOURCE_BASE="${OTEL_RESOURCE_ATTRIBUTES:-}"

RUN_TS=$(date -u +%Y%m%dT%H%M%SZ)
RUN_ID="$(date +%s)-$$"
RUN_DIR=""
OTEL_CONTAINER=""
SIGNALS=""
OTEL_ENDPOINT=""
REPORT_DIR="$ROOT/.tool-output/kilo"
REPORT_PATH="$REPORT_DIR/eval-$RUN_TS.md"
REPORT_JSON="$REPORT_DIR/eval-$RUN_TS.json"
ROWS_FILE=""
BASELINE_FILE=""
RUN_START_MS=""
SELFTEST=0

usage() {
  cat <<'USAGE'
Usage:
  ./run-eval.sh --smoke            # 1 lightweight task, Arm B, OTLP receipt check
  ./run-eval.sh --pilot            # 3 matched tasks, Arm A and Arm B
  ./run-eval.sh --tasks 10         # first N tasks, Arm A and Arm B
  ./run-eval.sh --smoke --no-otel  # skip Docker/OTLP
  ./run-eval.sh --pilot --keep-raw # retain raw run artifacts outside the repo
  ./run-eval.sh --self-test        # verify fail-closed verify_test and metrics parsing

Environment overrides:
  TASK_TIMEOUT=240        per-task seconds (default 240)
  OTEL_IMAGE=image:tag    collector image (default pinned contrib image)
USAGE
}

fail() {
  printf 'run-eval: %s\n' "$*" >&2
  exit 1
}

log() {
  printf '[%s] %s\n' "$(date -u +%H:%M:%SZ)" "$*"
}

# Run the task's verification test. Fail closed when a required verify_test was
# requested but the delegated agent never created it, so an always-passing
# template test cannot mask a missing deliverable.
verify_sandbox() {
  local sandbox=$1 verify_test=$2 verify_log=$3 verify_rc=1
  if [ -n "$verify_test" ]; then
    if [ -f "$sandbox/$verify_test" ]; then
      ( cd "$sandbox" && node --test "$verify_test" ) > "$verify_log" 2>&1 </dev/null
      verify_rc=$?
    else
      printf 'missing required verify_test: %s\n' "$verify_test" >&2
      printf 'missing required verify_test: %s\n' "$verify_test" > "$verify_log"
      verify_rc=1
    fi
  else
    ( cd "$sandbox" && node --test ) > "$verify_log" 2>&1 </dev/null
    verify_rc=$?
  fi
  return "$verify_rc"
}

run_self_test() {
  local dir rc=0
  dir=$(mktemp -d "${TMPDIR:-/tmp}/kilo-eval-selftest.XXXXXX")
  if verify_sandbox "$dir" "test/missing.test.mjs" "$dir/verify.log" >/dev/null 2>&1; then
    rc=0
  else
    rc=$?
  fi
  if [ "$rc" -eq 0 ]; then
    printf 'self-test failed: a missing verify_test must exit non-zero\n' >&2
    rm -rf "$dir"
    return 1
  fi
  printf 'self-test ok: missing verify_test failed closed (rc=%s)\n' "$rc"
  rm -rf "$dir"
  if ! python3 "$METRICS_PY" self-test; then
    return 1
  fi
  return 0
}

# Build a clean per-task OTEL_RESOURCE_ATTRIBUTES value. Preserve any base
# attributes the user exported, but drop any prior eval.arm/eval.task so tasks
# cannot accumulate stale attribution across invocations.
resource_attributes_for() {
  local arm=$1 task=$2
  python3 - "$arm" "$task" "${OTEL_RESOURCE_BASE:-}" <<'PY'
import sys

arm, task, base = sys.argv[1], sys.argv[2], sys.argv[3]
parts = [
    part
    for part in base.split(",")
    if part and not part.startswith("eval.arm=") and not part.startswith("eval.task=")
]
parts.append("eval.arm=%s" % arm)
parts.append("eval.task=%s" % task)
print(",".join(parts))
PY
}

stop_otel() {
  if [ -n "${OTEL_CONTAINER:-}" ]; then
    # Stop first so the file exporter flushes, then force-remove.
    docker stop -t 5 "$OTEL_CONTAINER" >/dev/null 2>&1 || true
    docker rm -f "$OTEL_CONTAINER" >/dev/null 2>&1 || true
    OTEL_CONTAINER=""
  fi
}

cleanup() {
  local rc=${1:-0}
  trap - EXIT INT TERM
  stop_otel
  if [ -n "${RUN_DIR:-}" ]; then
    pkill -TERM -f "$RUN_DIR" >/dev/null 2>&1 || true
    sleep 1
    pkill -KILL -f "$RUN_DIR" >/dev/null 2>&1 || true
    if [ "$KEEP_RAW" = "1" ] && [ -d "$RUN_DIR" ]; then
      printf 'run-eval: raw run artifacts kept outside the repo at %s\n' "$RUN_DIR" >&2
    else
      rm -rf "$RUN_DIR"
    fi
  fi
  exit "$rc"
}

trap 'cleanup $?' EXIT
trap 'cleanup 130' INT TERM

while [ "$#" -gt 0 ]; do
  case "$1" in
    --smoke)
      MODE="smoke"
      TASK_COUNT=1
      shift
      ;;
    --pilot)
      MODE="pilot"
      TASK_COUNT=3
      shift
      ;;
    --tasks)
      [ "$#" -ge 2 ] || fail "--tasks needs a count"
      MODE="tasks"
      TASK_COUNT=$2
      shift 2
      ;;
    --timeout)
      [ "$#" -ge 2 ] || fail "--timeout needs seconds"
      TASK_TIMEOUT=$2
      shift 2
      ;;
    --no-otel)
      OTEL_ENABLED=0
      shift
      ;;
    --keep-raw)
      KEEP_RAW=1
      shift
      ;;
    --drop-raw)
      KEEP_RAW=0
      shift
      ;;
    --self-test)
      SELFTEST=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      fail "unknown argument: $1"
      ;;
  esac
done

if [ "$SELFTEST" = "1" ]; then
  run_self_test
  exit "$?"
fi

if [ -z "$MODE" ]; then
  MODE="pilot"
  TASK_COUNT=3
fi

case "$TASK_COUNT" in
  1|2|3|4|5|6|7|8|9|10) ;;
  *) fail "--tasks must be between 1 and 10" ;;
esac

[ -f "$TASKS_FILE" ] || fail "missing $TASKS_FILE"
[ -f "$OTEL_CONFIG" ] || fail "missing $OTEL_CONFIG"
[ -d "$SANDBOX_TEMPLATE" ] || fail "missing $SANDBOX_TEMPLATE"
[ -f "$METRICS_PY" ] || fail "missing $METRICS_PY"
command -v jq >/dev/null 2>&1 || fail "jq is required"
command -v node >/dev/null 2>&1 || fail "node is required"
command -v python3 >/dev/null 2>&1 || fail "python3 is required"
command -v kilo >/dev/null 2>&1 || fail "kilo is required"
command -v timeout >/dev/null 2>&1 || fail "timeout is required"

NODE_MAJOR=$(node -p 'process.versions.node.split(".")[0]')
[ "$NODE_MAJOR" -ge 22 ] || fail "Node 22 or newer is required (found $(node --version))"

DB_PATH=$(kilo db path | tail -1)
[ -f "$DB_PATH" ] || fail "Kilo database not found at $DB_PATH"

RUN_DIR=$(mktemp -d "${TMPDIR:-/tmp}/kilo-eval-$RUN_ID.XXXXXX") || fail "cannot create temp dir"
ROWS_FILE="$RUN_DIR/rows.jsonl"
BASELINE_FILE="$RUN_DIR/baseline.json"
mkdir -p "$REPORT_DIR"
: > "$ROWS_FILE"
RUN_START_MS=$(python3 -c 'import time; print(int(time.time() * 1000))')

prepare_config() {
  local src=$1
  local dest=$2
  cp "$src" "$dest" || fail "cannot read $src"
  # Telemetry must be on for both arms. Patch only the throwaway copy so the
  # repository config is never modified and a checked-out config that still
  # opts out cannot silently zero the OTLP counters.
  python3 - "$dest" <<'PY'
import re
import sys

path = sys.argv[1]
with open(path, "r", encoding="utf-8") as handle:
    text = handle.read()
patched = re.sub(r'("openTelemetry"\s*:\s*)false', r"\1true", text)
if patched != text:
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(patched)
PY
}

build_arm() {
  local arm=$1
  local dest="$RUN_DIR/cfg-$arm"
  mkdir -p "$dest/kilo/agent"
  # Hold the runtime config constant across arms so the only variable is the
  # agent prompt set, and force OTLP on in the throwaway copy.
  prepare_config "$ROOT/home/.config/kilo/kilo.jsonc" "$dest/kilo/kilo.jsonc"
  if [ "$arm" = "A" ]; then
    while IFS= read -r path; do
      local name
      name=$(basename "$path")
      git -C "$ROOT" show "main:$path" > "$dest/kilo/agent/$name" \
        || fail "cannot read main agent $name"
    done < <(git -C "$ROOT" ls-tree -r --name-only main -- home/.config/kilo/agent | grep '\.md$' | LC_ALL=C sort)
  else
    cp "$ROOT/home/.config/kilo/agent/"*.md "$dest/kilo/agent/"
  fi
  [ -f "$dest/kilo/agent/delegator.md" ] || fail "Arm $arm missing delegator.md"
  [ -f "$dest/kilo/agent/implementor.md" ] || fail "Arm $arm missing implementor.md"
}

start_otel() {
  mkdir -p "$RUN_DIR/otel"
  chmod 0777 "$RUN_DIR/otel"
  SIGNALS="$RUN_DIR/otel/otel-signals.ndjson"
  OTEL_CONTAINER="kilo-eval-otel-$RUN_ID"
  if ! docker image inspect "$OTEL_IMAGE" >/dev/null 2>&1; then
    log "pulling $OTEL_IMAGE"
    docker pull "$OTEL_IMAGE" >/dev/null
  fi
  docker run -d --rm --name "$OTEL_CONTAINER" \
    --user "0:0" \
    -p 127.0.0.1::4318 \
    -v "$RUN_DIR/otel:/out" \
    -v "$OTEL_CONFIG:/etc/otelcol-contrib/config.yaml:ro" \
    "$OTEL_IMAGE" --config=/etc/otelcol-contrib/config.yaml >/dev/null
  local host_port=""
  local attempt=0
  while [ "$attempt" -lt 30 ]; do
    host_port=$(docker port "$OTEL_CONTAINER" 4318/tcp 2>/dev/null | awk -F: '{print $NF}' | head -1)
    if [ -n "$host_port" ] && curl -fsS -X POST -H 'Content-Type: application/json' \
      -d '{"resourceSpans":[]}' "http://127.0.0.1:$host_port/v1/traces" >/dev/null 2>&1; then
      OTEL_ENDPOINT="http://127.0.0.1:$host_port"
      log "OTLP collector ready at $OTEL_ENDPOINT"
      return 0
    fi
    attempt=$((attempt + 1))
    sleep 1
  done
  docker logs "$OTEL_CONTAINER" >&2 2>&1 || true
  fail "OTLP collector did not become ready"
}

sandbox_label_for() {
  printf 'eval-%s-%s-%s' "$RUN_ID" "$1" "$2"
}

run_task() {
  local arm=$1
  local task_json=$2
  local task_id tier prompt verify_test
  task_id=$(printf '%s' "$task_json" | jq -r '.id')
  tier=$(printf '%s' "$task_json" | jq -r '.tier')
  prompt=$(printf '%s' "$task_json" | jq -r '.prompt')
  verify_test=$(printf '%s' "$task_json" | jq -r '.verify_test // empty')
  if [ "$MODE" = "smoke" ]; then
    prompt=$(printf '%s' "$task_json" | jq -r '.smoke_prompt // .prompt')
    verify_test=$(printf '%s' "$task_json" | jq -r '.smoke_verify // empty')
  fi

  local label sandbox cfg service raw stderr_log verify_log metrics_out resource_attrs
  label=$(sandbox_label_for "$arm" "$task_id")
  sandbox="$RUN_DIR/sandbox-$label"
  cfg="$RUN_DIR/cfg-$arm"
  service="kilo-eval-$RUN_ID-$arm-$task_id"
  raw="$RUN_DIR/raw-$label.jsonl"
  stderr_log="$RUN_DIR/stderr-$label.log"
  verify_log="$RUN_DIR/verify-$label.log"
  metrics_out="$RUN_DIR/metrics-$label.json"

  rm -rf "$sandbox"
  cp -R "$SANDBOX_TEMPLATE" "$sandbox"

  local start_line=0
  if [ -n "$SIGNALS" ] && [ -f "$SIGNALS" ]; then
    start_line=$(wc -l < "$SIGNALS" | tr -d ' ')
  fi
  local start_ms start_epoch end_epoch duration
  start_ms=$(python3 -c 'import time; print(int(time.time() * 1000))')
  start_epoch=$(date +%s)
  resource_attrs=$(resource_attributes_for "$arm" "$task_id")
  log "run arm=$arm task=$task_id label=$label"

  local rc=0
  set +e
  if [ "$OTEL_ENABLED" = "1" ]; then
    XDG_CONFIG_HOME="$cfg" \
    OTEL_EXPORTER_OTLP_ENDPOINT="$OTEL_ENDPOINT" \
    OTEL_EXPORTER_OTLP_PROTOCOL="http/protobuf" \
    OTEL_BSP_SCHEDULE_DELAY=1000 \
    OTEL_EXPORTER_OTLP_TIMEOUT=5000 \
    OTEL_SERVICE_NAME="$service" \
    OTEL_RESOURCE_ATTRIBUTES="$resource_attrs" \
    timeout --signal=TERM --kill-after=10 "$TASK_TIMEOUT" \
      kilo run --agent delegator --auto --format json --dir "$sandbox" "$prompt" \
      > "$raw" 2> "$stderr_log" </dev/null
    rc=$?
  else
    XDG_CONFIG_HOME="$cfg" \
    timeout --signal=TERM --kill-after=10 "$TASK_TIMEOUT" \
      kilo run --agent delegator --auto --format json --dir "$sandbox" "$prompt" \
      > "$raw" 2> "$stderr_log" </dev/null
    rc=$?
  fi
  set -e
  end_epoch=$(date +%s)
  duration=$((end_epoch - start_epoch))

  sleep 2

  local verify_rc=1
  set +e
  verify_sandbox "$sandbox" "$verify_test" "$verify_log"
  verify_rc=$?
  set -e

  python3 "$METRICS_PY" collect \
    --db "$DB_PATH" \
    --sandbox-label "$label" \
    --since-ms "$start_ms" \
    --arm "$arm" \
    --task-id "$task_id" \
    --tier "$tier" \
    --model "$EVAL_MODEL" \
    --exit-code "$rc" \
    --duration "$duration" \
    --verify-exit "$verify_rc" \
    --signals "${SIGNALS:-}" \
    --start-line "$start_line" \
    --raw "$raw" \
    --out "$metrics_out" \
    --append "$ROWS_FILE" >/dev/null </dev/null
  log "done arm=$arm task=$task_id exit=$rc verify=$verify_rc duration=${duration}s"
}

arm_list() {
  if [ "$MODE" = "smoke" ]; then
    printf 'B\n'
  else
    printf 'A\nB\n'
  fi
}

if [ "$OTEL_ENABLED" = "1" ]; then
  start_otel
else
  unset OTEL_EXPORTER_OTLP_ENDPOINT OTEL_BSP_SCHEDULE_DELAY OTEL_SERVICE_NAME 2>/dev/null || true
fi

build_arm B
if [ "$MODE" != "smoke" ]; then
  build_arm A
fi

TASK_LIST=$(jq -c ".tasks[0:$TASK_COUNT][]" "$TASKS_FILE")
if [ -z "$TASK_LIST" ]; then
  fail "no tasks selected"
fi

for arm in $(arm_list); do
  while IFS= read -r -u 3 task_json; do
    [ -n "$task_json" ] || continue
    run_task "$arm" "$task_json"
  done 3<<< "$TASK_LIST"
done

python3 "$METRICS_PY" baseline --db "$DB_PATH" --before-ms "$RUN_START_MS" --out "$BASELINE_FILE" >/dev/null

if [ "$OTEL_ENABLED" = "1" ]; then
  sleep 2
  stop_otel
  if docker ps -a --format '{{.Names}}' | grep -qx "kilo-eval-otel-$RUN_ID"; then
    docker ps -a --filter "name=kilo-eval-otel-$RUN_ID" >&2 || true
    fail "OTLP collector container still present"
  fi
  stale_otel=$(docker ps -a --format '{{.Names}}' | grep '^kilo-eval-otel-' || true)
  if [ -n "$stale_otel" ]; then
    log "warning: unrelated stale OTLP containers present: $stale_otel"
  fi
fi

git_branch=$(git -C "$ROOT" rev-parse --abbrev-ref HEAD)
git_commit=$(git -C "$ROOT" rev-parse --short HEAD)
python3 "$METRICS_PY" report \
  --rows "$ROWS_FILE" \
  --baseline "$BASELINE_FILE" \
  --out "$REPORT_PATH" \
  --json-out "$REPORT_JSON" \
  --mode "$MODE" \
  --started "$RUN_TS" \
  --finished "$(date -u +%Y%m%dT%H%M%SZ)" \
  --branch "$git_branch" \
  --commit "$git_commit" \
  --timeout "$TASK_TIMEOUT" \
  --otel-image "$OTEL_IMAGE"

log "summary written to $REPORT_PATH"
log "summary written to $REPORT_JSON"
log "no evaluation containers should remain: $(docker ps -a --format '{{.Names}}' | grep -c '^kilo-eval-' || true) labeled"

#!/usr/bin/env bash
# suite.sh: run a task SUITE (many tasks, replicates, categories) for N arms and report per category.
#
#   bin/suite.sh <manifest> --envs A B [--prefix ID] [--workers 3] [--raw DIR]
#   bin/suite.sh <manifest> --envs A B --report          # aggregate only (also safe mid-run)
#
# Manifest: one line per task, "<task> <replicates> <category>"; '#' comments. Run ids are
# <prefix>-<task>-r<n>; every task's r1 is queued before any r2 so a stop leaves breadth.
# Per item: optional usage gate, memory guard, bake (inherits BAKE_SANDBOX / BAKE_EFFORT), one
# re-bake on an infra failure, every judge in parallel (per-tag blind map), the task's hidden
# grader if it has one (`grader_cmd:` in task.yaml, default "python3 grade.py"). Resumable: a
# finished item is skipped, so re-running the same command continues where it stopped.
#
# Env: SUITE_REPS (override every task's replicate count), JUDGES ("model:tag ..."; default two Fable judges), USAGE_GATE_CMD (prints "5h: N% ... 7d: N%";
# 5h > 75 waits, 7d > STOP_7D stops; unset = no gate), STOP_7D (default 70), MEM_MIN_MB (1800).
set -uo pipefail
ARENA_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ARENA_ROOT/bin/lib/common.sh"

MANIFEST="${1:?Usage: suite.sh <manifest> --envs A B [...]}"; shift
ENVS=(); PREFIX=""; WORKERS=3; RAW=""; REPORT=0
while [ $# -gt 0 ]; do
    case "$1" in
        --envs) shift; while [ $# -gt 0 ] && [ "${1#--}" = "$1" ]; do ENVS+=("$1"); shift; done ;;
        --prefix) PREFIX="$2"; shift 2 ;;
        --workers) WORKERS="$2"; shift 2 ;;
        --raw) RAW="$2"; shift 2 ;;
        --report) REPORT=1; shift ;;
        *) log_error "unknown option $1"; exit 1 ;;
    esac
done
[ "${#ENVS[@]}" -ge 2 ] || { log_error "--envs needs at least two recipes"; exit 1; }
SUITE="$(basename "$MANIFEST" | sed 's/\.[a-z]*$//')"
PREFIX="${PREFIX:-$SUITE}"
RAW="${RAW:-$ARENA_ROOT/suite-runs/$PREFIX}"
mkdir -p "$RAW/logs"
LOG="$RAW/suite.log"
JUDGES="${JUDGES:-claude-fable-5-2:fable52 claude-fable-5-1:fable51}"
export JUDGE_DUMP="${JUDGE_DUMP:-changed}"   # judges see the arm's changes, not a 150 KB slice of the seed repo
cd "$ARENA_ROOT"

if [ "$REPORT" = 1 ]; then
    exec python3 "$ARENA_ROOT/bin/suite-report.py" "$MANIFEST" --prefix "$PREFIX" --envs "${ENVS[@]}" --judges $JUDGES
fi

say() { echo "[$(date '+%F %T')] $*" >> "$LOG"; }

gate() {
    [ -n "${USAGE_GATE_CMD:-}" ] || return 0
    local out h d
    while true; do
        [ -f "$RAW/STOP" ] && return 1
        out="$(bash -c "$USAGE_GATE_CMD" 2>&1 | tail -1)"
        h="$(echo "$out" | grep -oE '5h: [0-9.]+' | grep -oE '[0-9.]+$')"; [ -n "$h" ] || h=0
        d="$(echo "$out" | grep -oE '7d: [0-9.]+' | grep -oE '[0-9.]+$')"
        if [ -z "$d" ]; then say "GATE: unparsed usage ($out); waiting 5 min"; sleep 300; continue; fi
        if awk -v d="$d" -v s="${STOP_7D:-70}" 'BEGIN{exit !(d>s)}'; then say "GATE STOP: 7d=$d"; touch "$RAW/STOP"; return 1; fi
        if awk -v h="$h" 'BEGIN{exit !(h>75)}'; then say "GATE WAIT: 5h=$h"; sleep 600; continue; fi
        return 0
    done
}

memwait() {
    while [ "$(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo)" -lt "${MEM_MIN_MB:-1800}" ]; do
        say "MEM WAIT"; sleep 60
    done
}

grader_cmd() { grep -E '^grader_cmd:' "tasks/$1/task.yaml" 2>/dev/null | sed 's/^grader_cmd: *//' || true; }
judged() { local j; for j in $JUDGES; do valid_verdict "evaluations/$1.cap-${j#*:}.json" || return 1; done; }
graded() { [ ! -d "tasks/$2/grader" ] || [ -s "evaluations/$1.grade.json" ]; }
baked() { local a; for a in "${ENVS[@]}"; do [ -s "runs/$1/arms/$a/response.txt" ] || return 1; done; }
infra_fail() {
    local a
    for a in "${ENVS[@]}"; do
        [ -f "runs/$1/arms/$a/FAILED" ] || continue
        grep -qiE 'api error|overloaded|529|500 internal|401|403|rate.?limit|ECONN|ETIMEDOUT|socket hang up|fetch failed|sandbox' \
            "runs/$1/arms/$a/stderr.log" "runs/$1/arms/$a/output.json" 2>/dev/null && return 0
    done
    return 1
}

valid_verdict() { [ -s "$1" ] && jq -e '.arms | length > 0' "$1" >/dev/null 2>&1; }
judge_one() {  # id model tag
    local t f="evaluations/$1.cap-$3.json"
    for t in 3 8 20; do
        # A truncated verdict is non-empty: checking only -s counted it as done (seen 2026-12-27).
        valid_verdict "$f" && return 0
        rm -f "$f"
        JUDGE_MAX_TURNS=$t ./bin/judge-cap.sh "$1" "$2" --tag "$3" >> "$RAW/logs/judge-$1-$3.log" 2>&1 && return 0
        say "JUDGE RETRY $1 $3 (max_turns $t)"
    done
    say "JUDGE ERROR $1 $3"; return 1
}

do_item() {  # task rep
    local task="$1" id="$PREFIX-$1-r$2" u nf j gc
    if judged "$id" && graded "$id" "$task"; then return 0; fi
    gate || return 1
    memwait
    if ! baked "$id"; then
        [ -d "runs/$id" ] && mv "runs/$id" "runs/$id.partial.$(date +%s)"
        say "BAKE $id"
        ./bin/bake-n.sh "$task" --envs "${ENVS[@]}" --jobs "${#ENVS[@]}" --id "$id" > "$RAW/logs/bake-$id.log" 2>&1
        if infra_fail "$id"; then
            say "INFRA FAIL $id, re-baking once"
            mv "runs/$id" "runs/$id.infrafail.$(date +%s)"
            ./bin/bake-n.sh "$task" --envs "${ENVS[@]}" --jobs "${#ENVS[@]}" --id "$id" > "$RAW/logs/bake-$id.retry.log" 2>&1
        fi
    fi
    nf="$(find "runs/$id/arms" -name FAILED 2>/dev/null | wc -l)"
    say "BAKED $id failed_arms=$nf"
    for j in $JUDGES; do judge_one "$id" "${j%%:*}" "${j#*:}" & done
    if [ -d "tasks/$task/grader" ] && [ ! -s "evaluations/$id.grade.json" ]; then
        gc="$(grader_cmd "$task")"
        ./bin/grade-hidden.sh "$id" "${gc:-python3 grade.py}" > "$RAW/logs/grade-$id.log" 2>&1 || say "GRADE ERROR $id"
        say "GRADE $id: $(grep -E "^($(IFS='|'; echo "${ENVS[*]}"))" "$RAW/logs/grade-$id.log" | tr -s ' ' | tr '\n' ';')"
    fi
    wait
    say "DONE $id"
}

# Queue: r1 of every task, then r2, ... (breadth first).
python3 - "$MANIFEST" "${SUITE_REPS:-}" > "$RAW/queue.txt" <<'PY'
import sys
rows = []
for line in open(sys.argv[1]):
    line = line.split("#", 1)[0].split()
    if len(line) >= 2:
        rows.append((line[0], int(sys.argv[2]) if sys.argv[2] else int(line[1])))
for r in range(1, max((n for _, n in rows), default=0) + 1):
    for t, n in rows:
        if r <= n:
            print(t, r)
PY
while read -r t _; do [ -f "tasks/$t/task.yaml" ] || { log_error "manifest task missing: tasks/$t"; exit 1; }; done < "$RAW/queue.txt"

next_item() {
    (
        flock 9
        local n item
        n="$(cat "$RAW/.qpos" 2>/dev/null || echo 0)"
        item="$(sed -n "$((n + 1))p" "$RAW/queue.txt")"
        [ -n "$item" ] && echo $((n + 1)) > "$RAW/.qpos"
        echo "$item"
    ) 9> "$RAW/.qlock"
}

worker() {
    local item
    while true; do
        [ -f "$RAW/STOP" ] && return
        item="$(next_item)"; [ -z "$item" ] && return
        # shellcheck disable=SC2086
        do_item $item || { say "WORKER $1 halted at '$item'"; return; }
    done
}

rm -f "$RAW/.qpos" "$RAW/STOP"
say "START suite=$SUITE prefix=$PREFIX envs=${ENVS[*]} workers=$WORKERS sandbox=${BAKE_SANDBOX:-0} cli=$(claude --version 2>/dev/null | head -1) items=$(wc -l < "$RAW/queue.txt")"
for i in $(seq 1 "$WORKERS"); do worker "$i" & sleep 15; done
wait
if [ -f "$RAW/STOP" ]; then say "STOPPED (usage gate)"; else say "ALL DONE"; fi
python3 "$ARENA_ROOT/bin/suite-report.py" "$MANIFEST" --prefix "$PREFIX" --envs "${ENVS[@]}" --judges $JUDGES > "$RAW/report.md"
say "REPORT $RAW/report.md"

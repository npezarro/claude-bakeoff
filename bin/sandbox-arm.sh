#!/usr/bin/env bash
# sandbox-arm.sh: operator side of a sandboxed arm. Called by platforms/cli.sh when
# BAKE_SANDBOX_USER is set (bake-n.sh sets it per arm when BAKE_SANDBOX=1).
#
# Why: an isolated CLAUDE_CONFIG_DIR stops host guidance from loading, but a bypass-mode arm still
# runs as the operator and can read anything the operator can: private repos, memory, and the
# task's own task.yaml (answer key). Tasks built from the operator's real history make that a real
# contamination path. Here the arm runs as a separate unprivileged user who cannot traverse the
# operator's home; the workspace crosses the boundary only as tar streams.
#
# Usage: sandbox-arm.sh <workspace_dir>   env: BAKE_SANDBOX_USER, BAKE_PROMPT, BAKE_MODEL,
#        BAKE_EFFORT, BAKE_MAX_TURNS, BAKE_DISALLOWED_TOOLS. stdout: the CLI's JSON.
set -uo pipefail
WS="${1:?workspace}"
U="${BAKE_SANDBOX_USER:?BAKE_SANDBOX_USER}"
INNER=/opt/bakeoff-cli/sandbox-inner.sh
DIS="${BAKE_DISALLOWED_TOOLS-PushNotification,RemoteTrigger,CronCreate,CronDelete,SendMessage}"
as() { sudo -n -u "$U" "$@"; }

UHOME="$(getent passwd "$U" | cut -d: -f6)"
[ -n "$UHOME" ] && [ -x "$INNER" ] || { echo '{"is_error":true,"result":"sandbox not installed (run bin/sandbox-setup.sh)"}'; exit 1; }
as mkdir -p "$UHOME/runs"
R="$(as mktemp -d "$UHOME/runs/arm-XXXXXX")" || { echo '{"is_error":true,"result":"sandbox: mktemp failed"}'; exit 1; }
as mkdir -p "$R/ws" "$R/cfg"
tar -C "$WS" -cf - . | as tar -C "$R/ws" -xf -
# The recipe as user-level instructions (bake-n.sh); the workspace keeps its own project CLAUDE.md.
[ -n "${BAKE_USER_CLAUDE_MD:-}" ] && [ -f "$BAKE_USER_CLAUDE_MD" ] && as sh -c 'cat > "$1/cfg/CLAUDE.md"' _ "$R" < "$BAKE_USER_CLAUDE_MD"

printf '%s' "${BAKE_PROMPT:?BAKE_PROMPT}" | as "$INNER" "$R" "${BAKE_MODEL:-}" "${BAKE_EFFORT:-}" "${BAKE_MAX_TURNS:-10}" "$DIS"
rc=$?

# Mirror the arm's final workspace back (deletions included), then its transcript.
find "$WS" -mindepth 1 -delete
as tar -C "$R/ws" -cf - . | tar -C "$WS" -xf -
mkdir -p "$WS/../transcript"
as sh -c 'cd "$1/cfg/projects" 2>/dev/null && find . -name "*.jsonl" | tar -cf - -T -' _ "$R" \
  | tar -C "$WS/../transcript" -xf - --transform 's#.*/##' 2>/dev/null
as rm -rf "$R"
exit $rc

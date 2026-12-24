#!/usr/bin/env bash
# sandbox-inner.sh: run ONE bakeoff arm as an unprivileged sandbox user.
#
# Installed root-owned at /opt/bakeoff-cli/sandbox-inner.sh (bin/sandbox-setup.sh) and invoked by
# bin/sandbox-arm.sh through `sudo -n -u <sandbox user>`. The sandbox user is not in the
# operator's group, so nothing under the operator's home (private repos, memory, task answer keys,
# other runs) is readable from inside the arm. Network is unchanged: web search and fetch work.
#
# Usage (as the sandbox user): sandbox-inner.sh <rundir> <model> <effort> <max_turns> <disallowed>
#   <rundir>/ws is the workspace (already populated); the prompt arrives on stdin.
set -uo pipefail
R="$1"; MODEL="$2"; EFFORT="$3"; TURNS="$4"; DIS="$5"
CLAUDE_BIN="${SANDBOX_CLAUDE_BIN:-/opt/bakeoff-cli/current/node_modules/.bin/claude}"
REAL_HOME="$(getent passwd "$(id -un)" | cut -d: -f6)"

# Subscription auth as a setup-token (no refresh token, so nothing here can rotate the operator's
# login). The file is mode 600 and owned by this sandbox user.
set -a; . "$REAL_HOME/oauth.env"; set +a

export HOME="$R/home" CLAUDE_CONFIG_DIR="$R/cfg" ENABLE_CLAUDEAI_MCP_SERVERS=false DISABLE_AUTOUPDATER=1
# A dev-machine toolchain: the shared Python env (pytest, numpy, pyyaml, gymnasium) comes first.
[ -d /opt/bakeoff-cli/pyenv/bin ] && export PATH="/opt/bakeoff-cli/pyenv/bin:$PATH"
mkdir -p "$HOME" "$CLAUDE_CONFIG_DIR"
cd "$R/ws" || { echo '{"is_error":true,"result":"sandbox: no workspace"}'; exit 1; }

args=(--print --max-turns "$TURNS" --output-format json --dangerously-skip-permissions
      --strict-mcp-config --mcp-config '{"mcpServers":{}}')
[ -n "$DIS" ] && args+=(--disallowedTools "$DIS")
[ -n "$MODEL" ] && args+=(--model "$MODEL")
[ -n "$EFFORT" ] && args+=(--effort "$EFFORT")
exec "$CLAUDE_BIN" "${args[@]}"

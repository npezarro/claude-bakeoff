#!/usr/bin/env bash
# sandbox-setup.sh: one-time ROOT setup for sandboxed arms (BAKE_SANDBOX=1).
#
#   sudo bash bin/sandbox-setup.sh <operator-user> <claude-code-version>
#
# Creates two unprivileged users (bakearm1, bakearm2: one per arm slot, so two arms of the same
# bake cannot read each other's workspace either), installs a pinned Claude Code under
# /opt/bakeoff-cli/<version> (+ `current` link) and the root-owned inner runner, and lets ONLY the
# operator run commands as those two users. The operator's home must not be world- or
# other-group-traversable (mode 750 or tighter); the script refuses otherwise.
# Then, as the operator, give each arm user the setup-token env file:
#   for u in bakearm1 bakearm2; do sudo -n -u $u sh -c 'umask 077; cat > ~/oauth.env' < ~/.config/claude-bakeoff/oauth.env; done
set -euo pipefail
OP="${1:?operator user}"; VER="${2:?claude code version, e.g. 2.1.358}"
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
OPHOME="$(getent passwd "$OP" | cut -d: -f6)"
mode="$(stat -c %a "$OPHOME")"
case "$mode" in 700|750|710) ;; *) echo "refusing: $OPHOME is mode $mode; the arms could read it" >&2; exit 1 ;; esac

mkdir -p /srv/bakeoff && chmod 755 /srv/bakeoff
for u in bakearm1 bakearm2; do
  id "$u" >/dev/null 2>&1 || useradd --system --create-home --home-dir "/srv/bakeoff/$u" --shell /bin/bash "$u"
  chmod 700 "/srv/bakeoff/$u"
  if id -nG "$u" | tr ' ' '\n' | grep -qx "$(id -gn "$OP")"; then echo "refusing: $u is in $OP's group" >&2; exit 1; fi
done

if [ ! -x "/opt/bakeoff-cli/$VER/node_modules/.bin/claude" ]; then
  mkdir -p "/opt/bakeoff-cli/$VER"
  npm install --prefix "/opt/bakeoff-cli/$VER" --no-audit --no-fund "@anthropic-ai/claude-code@$VER" >/dev/null
fi
chmod -R a+rX /opt/bakeoff-cli
ln -sfn "/opt/bakeoff-cli/$VER" /opt/bakeoff-cli/current
install -m 755 -o root -g root "$(dirname "$(readlink -f "$0")")/sandbox-inner.sh" /opt/bakeoff-cli/sandbox-inner.sh

f=/etc/sudoers.d/bakeoff-sandbox
printf '# claude-bakeoff sandboxed arms: the operator may act as the two arm users and nobody else.\n%s ALL=(bakearm1,bakearm2) NOPASSWD: ALL\n' "$OP" > "$f.tmp"
chmod 440 "$f.tmp"
visudo -cf "$f.tmp" >/dev/null && mv "$f.tmp" "$f"
echo "sandbox ready: users bakearm1 bakearm2, CLI $(/opt/bakeoff-cli/current/node_modules/.bin/claude --version), sudoers $f"

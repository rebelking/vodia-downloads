#!/usr/bin/env bash
# Vodia MCP v0.14.9.95 - fix the 502 on /mcp (ChatGPT, Codex, Grok)
#   Caddy was still sending /mcp to an old helper on port 3113 that no longer runs.
#   This sends /mcp straight to the MCP on port 3100, and moves the helper's only job into the MCP:
#   the old shared token is still refused on /mcp when it comes from the internet.
#   Also: clearer Codex steps on /setup.
#   sudo bash this-script --dry-run   (default, changes nothing)
#   sudo bash this-script --apply
set -Eeuo pipefail
MODE="${1:---dry-run}"
[[ "$MODE" == "--dry-run" || "$MODE" == "--apply" ]] || { echo "Usage: sudo bash $0 [--dry-run|--apply]" >&2; exit 2; }
[[ ${EUID} -eq 0 ]] || { echo "Run as root/sudo." >&2; exit 1; }
APP="${VODIA_MCP_APP_DIR:-/opt/vodia-mcp}"
FROM_VER="0.14.9.94"; TO_VER="0.14.9.95"
URL="${VODIA_MCP_LOCAL_URL:-http://127.0.0.1:3100}"
OLD=(version.js auth.js setup/app.js)
CADDY="${VODIA_MCP_CADDY_DIR:-/etc/caddy}"; ENV_FILE="${VODIA_MCP_ENV_FILE:-/etc/vodia-mcp.env}"; HELPER=vodia-public-mcp-gateway
OLD_PORT='(127\.0\.0\.1|localhost):3113'; CFILES=(); CADDY_CHANGED=0
BACKUP="${VODIA_MCP_BACKUP_ROOT:-/var/backups}/vodia-mcp-v${TO_VER}-mcp-route-$(date -u +%Y%m%d-%H%M%S)"
TMP="$(mktemp -d)"; INSTALLED=0
finish(){
  local rc=$?; trap - EXIT
  if (( INSTALLED && rc != 0 )); then
    echo "ROLLBACK: restoring v${FROM_VER} files..." >&2
    for f in "${OLD[@]}"; do cp -a "$BACKUP/$f" "$APP/$f" || true; done
    for i in "${!CFILES[@]}"; do (( CADDY_CHANGED )) && cat "$BACKUP/caddy/$i" > "${CFILES[$i]}" || true; done
    systemctl restart vodia-mcp || true
    if (( CADDY_CHANGED )); then systemctl reload caddy || true; fi
    echo "ROLLED BACK. Backup kept at $BACKUP" >&2
  fi
  rm -rf "$TMP"; exit "$rc"
}
trap finish EXIT
fail(){ echo "FAIL: $*" >&2; exit 1; }
echo "=== Vodia MCP v${TO_VER} - fix the /mcp address (${MODE#--}) ==="
echo "[1/5] Check the installed version and files"
for c in python3 node curl systemctl install caddy; do command -v "$c" >/dev/null 2>&1 || fail "$c is required"; done
for f in "${OLD[@]}"; do [[ -f "$APP/$f" ]] || fail "missing $APP/$f"; done
grep -Eq "CONNECTOR_VERSION[[:space:]]*=[[:space:]]*[\"']${FROM_VER//./\\.}[\"']" "$APP/version.js" || fail "expected v${FROM_VER} in $APP/version.js"
systemctl is-active --quiet vodia-mcp || fail "vodia-mcp is not active"
curl -fsS "$URL/health" | grep -q '"oauthEnabled":true' || fail "email sign-in is not enabled on this server"
[[ -f "$CADDY/Caddyfile" ]] || fail "missing $CADDY/Caddyfile"
systemctl is-active --quiet caddy || fail "caddy is not active"
PUB="$(sed -nE "s/^PUBLIC_BASE_URL=[\"']?([^\"' ]+)[\"']?[[:space:]]*$/\1/p" "$ENV_FILE" | tail -1)"; PUB="${PUB%/}"
[[ "$PUB" =~ ^https://([^/:]+)(:([0-9]+))?$ ]] || fail "PUBLIC_BASE_URL not found in $ENV_FILE"
HOST="${BASH_REMATCH[1]}"; PORT="${BASH_REMATCH[3]:-443}"
# Asks Caddy on this server for a page, the same way an AI app would. A working /mcp answers 401 until someone signs in.
ask(){ curl -sk --noproxy '*' -m 15 -o /dev/null -w '%{http_code}' --resolve "$HOST:$PORT:127.0.0.1" "$@" || true; }
asmcp(){ ask -X POST -H 'content-type: application/json' -H 'accept: application/json, text/event-stream' -d '{"jsonrpc":"2.0","id":1,"method":"ping"}' "$PUB/mcp"; }
BEFORE="$(asmcp)"; echo "$PUB/mcp answers $BEFORE now (502 is the problem, 401 is correct)"
while IFS= read -r f; do CFILES+=("$(readlink -f "$f")"); done < <(grep -rlE --include=Caddyfile --include='*.caddy' "$OLD_PORT" "$CADDY" || true)
(( ${#CFILES[@]} )) || [[ "$BEFORE" == 401 ]] || fail "no Caddy file mentions port 3113, so this is a different problem. Nothing was changed."
caddy validate --adapter caddyfile --config "$CADDY/Caddyfile" >"$TMP/caddy.log" 2>&1 || { tail -5 "$TMP/caddy.log" >&2; fail "the current Caddy setup has an error"; }
echo PASS
echo "[2/5] Stage the changes - no live changes"
mkdir "$TMP/setup"
for f in "${OLD[@]}"; do cp "$APP/$f" "$TMP/$f"; done
python3 - "$TMP" "$FROM_VER" "$TO_VER" <<'PY'
from pathlib import Path
import sys
root, old_v, new_v = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
def patch(name, pairs):
    p = root / name; s = p.read_text()
    for label, old, new in pairs:
        if s.count(old) != 1: raise SystemExit(f"PATCH ERROR: {name}: {label}: expected 1 match, found {s.count(old)}")
        s = s.replace(old, new, 1)
    p.write_text(s)
patch("version.js", [("version", old_v, new_v)])
patch("auth.js", [("shared token", "      if (service.config.legacyEnabled && legacyTokens.some(", """      // Caddy adds x-forwarded-for, so it marks a request from the internet. There, /mcp takes personal sign-ins only.
      const sharedTokenAllowed = service.config.legacyEnabled && !(accessMode === "read" && req.headers["x-forwarded-for"]);
      if (sharedTokenAllowed && legacyTokens.some(""")])
a = """    codex: [["Add Vodia", h("div", { className: "stack" }, say("Run this on the computer where you use Codex."), copyBox("""
b = """["Sign in", h("div", { className: "stack" }, say("If your browser didn\\u2019t open by itself, run this too."), copyBox("""
patch("setup/app.js", [
("codex add", a, """    codex: [["Add Vodia", h("div", { className: "stack" }, say("Open PowerShell on Windows, or Terminal on a Mac, and run this. Don\\u2019t paste it into the Codex chat."), copyBox("""),
("codex sign in", b, """["Sign in", h("div", { className: "stack" }, say("If your browser didn\\u2019t open by itself, run this in the same window. In the Codex app, you can click Authenticate under Settings, MCP servers instead."), copyBox("""),
("codex approve", 'approve("Approve in the browser window.")', 'approve("Approve in the browser window, then restart Codex.")'),
])
PY
for f in version.js auth.js setup/app.js; do node --check "$TMP/$f" >/dev/null || fail "$f failed the syntax check"; done
if (( ${#CFILES[@]} )); then
  cp -rL "$CADDY" "$TMP/caddy"
  find "$TMP/caddy" -type f \( -name Caddyfile -o -name '*.caddy' \) -exec sed -i -E "s/$OLD_PORT/\1:3100/g; s#(import[[:space:]]+)$CADDY/#\1$TMP/caddy/#" {} +
  caddy validate --adapter caddyfile --config "$TMP/caddy/Caddyfile" >"$TMP/caddy.log" 2>&1 || { tail -5 "$TMP/caddy.log" >&2; fail "the new Caddy setup did not pass its check"; }
  echo "Caddy change, in ${#CFILES[@]} file(s): port 3113 becomes 3100"
  grep -nE "$OLD_PORT" "${CFILES[@]}"
fi
echo PASS
if [[ "$MODE" == "--dry-run" ]]; then echo "DRY RUN PASSED. Nothing was changed. Run again with --apply to install."; exit 0; fi
echo "[3/5] Back up"
mkdir -p "$BACKUP/setup" "$BACKUP/caddy"; chmod 700 "$BACKUP"
for f in "${OLD[@]}"; do cp -a "$APP/$f" "$BACKUP/$f"; done
for i in "${!CFILES[@]}"; do cp -a "${CFILES[$i]}" "$BACKUP/caddy/$i"; done
echo "PASS: $BACKUP"
echo "[4/5] Install and restart"
INSTALLED=1
for f in "${OLD[@]}"; do install -o root -g root -m 0644 "$TMP/$f" "$APP/$f"; done
systemctl restart vodia-mcp
echo PASS
echo "[5/5] Health check"
OK=0
for _ in {1..30}; do
  if curl -fsS "$URL/health" 2>/dev/null | grep -qF "\"$TO_VER\"" && curl -fsS "$URL/setup-assets/app.js" 2>/dev/null | grep -q PowerShell; then OK=1; break; fi
  sleep 1
done
(( OK )) || fail "the server did not come back healthy on v${TO_VER}"
if (( ${#CFILES[@]} )); then
  CADDY_CHANGED=1
  for f in "${CFILES[@]}"; do sed -E "s/$OLD_PORT/\1:3100/g" "$f" > "$TMP/one"; cat "$TMP/one" > "$f"; done
  caddy validate --adapter caddyfile --config "$CADDY/Caddyfile" >/dev/null 2>&1 || fail "Caddy refused the new setup"
  systemctl reload caddy
fi
AFTER=000
for _ in {1..10}; do AFTER="$(asmcp)"; [[ "$AFTER" == 401 ]] && break; sleep 1; done
[[ "$AFTER" == 401 ]] || fail "$PUB/mcp still answers $AFTER instead of 401"
[[ "$(ask "$PUB/setup")" == 200 && "$(ask -X POST "$PUB/mcp-admin")" == 401 ]] || fail "/setup or /mcp-admin stopped answering through Caddy"
INSTALLED=0
if systemctl cat "$HELPER" >/dev/null 2>&1; then systemctl disable --now "$HELPER" >/dev/null 2>&1 || true; fi
echo PASS
echo "$PUB/mcp answered $BEFORE before and $AFTER now."
echo
echo "v${TO_VER} installed. Now connect ChatGPT, Codex or Grok again."

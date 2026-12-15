#!/usr/bin/env bash
# Vodia MCP v0.14.9.92 - background for the setup page
#   Adds a faint voice waveform and call-quality lines behind the cards at /setup.
#   Decoration only: no change to sign-in, accounts, the PBX login or Claude.
#   sudo bash this-script --dry-run   (default, changes nothing)
#   sudo bash this-script --apply
set -Eeuo pipefail
MODE="${1:---dry-run}"
[[ "$MODE" == "--dry-run" || "$MODE" == "--apply" ]] || { echo "Usage: sudo bash $0 [--dry-run|--apply]" >&2; exit 2; }
[[ ${EUID} -eq 0 ]] || { echo "Run as root/sudo." >&2; exit 1; }
APP="${VODIA_MCP_APP_DIR:-/opt/vodia-mcp}"
FROM_VER="0.14.9.91"; TO_VER="0.14.9.92"
URL="${VODIA_MCP_LOCAL_URL:-http://127.0.0.1:3100}"
OLD=(version.js setup/styles.css)
NEW=(setup/background-setup.svg)
BACKUP="${VODIA_MCP_BACKUP_ROOT:-/var/backups}/vodia-mcp-v${TO_VER}-setup-background-$(date -u +%Y%m%d-%H%M%S)"
TMP="$(mktemp -d)"; INSTALLED=0
finish(){
  local rc=$?; trap - EXIT
  if (( INSTALLED && rc != 0 )); then
    echo "ROLLBACK: restoring v${FROM_VER} files..." >&2
    for f in "${OLD[@]}"; do cp -a "$BACKUP/$f" "$APP/$f" || true; done
    systemctl restart vodia-mcp || true
    echo "ROLLED BACK. Backup kept at $BACKUP" >&2
  fi
  rm -rf "$TMP"; exit "$rc"
}
trap finish EXIT
fail(){ echo "FAIL: $*" >&2; exit 1; }
echo "=== Vodia MCP v${TO_VER} - setup page background (${MODE#--}) ==="
echo "[1/5] Check the installed version and files"
for c in python3 node curl systemctl install; do command -v "$c" >/dev/null 2>&1 || fail "$c is required"; done
for f in "${OLD[@]}"; do [[ -f "$APP/$f" ]] || fail "missing $APP/$f"; done
grep -Eq "CONNECTOR_VERSION[[:space:]]*=[[:space:]]*[\"']${FROM_VER//./\\.}[\"']" "$APP/version.js" || fail "expected v${FROM_VER} in $APP/version.js"
systemctl is-active --quiet vodia-mcp || fail "vodia-mcp is not active"
curl -fsS "$URL/health" | grep -q '"oauthEnabled":true' || fail "email sign-in is not enabled on this server"
echo PASS
echo "[2/5] Stage the changes - no live changes"
mkdir "$TMP/setup"
for f in "${OLD[@]}"; do cp "$APP/$f" "$TMP/$f"; done
cat > "$TMP/setup/styles.css" <<'FILE1'
*{box-sizing:border-box}[hidden]{display:none!important}
body{margin:0;background:#0c1119;color:#f3f6fa;font:16px/1.5 Inter,system-ui,sans-serif}
header{display:flex;flex-wrap:wrap;gap:12px 32px;justify-content:space-between;align-items:center;padding:20px 40px;border-bottom:1px solid #2c394d}
header strong{font-size:20px}#top{display:flex;flex-wrap:wrap;gap:8px 20px;align-items:center;font-size:15px}
main{max-width:880px;margin:0 auto;padding:44px 40px 72px}main.narrow{max-width:540px}
h1{margin:0 0 8px;font-size:34px;line-height:1.2;letter-spacing:-.01em}h2{margin:0;font-size:20px;line-height:1.3}p{margin:0}
.lead{color:#a9b6c9;font-size:17px;margin-bottom:28px}.muted{color:#a9b6c9;font-size:15px}.small{font-size:14px}
.card{background:#161e2b;border:1px solid #2c394d;border-radius:16px;padding:28px;margin-bottom:20px}
.head{display:flex;flex-wrap:wrap;gap:16px;align-items:center}.head>.text{flex:1 1 280px;min-width:0}
.badge{flex:none;width:36px;height:36px;border-radius:50%;display:grid;place-items:center;font-weight:700;background:#263246}
.badge.now{background:#d71920}.badge.ok{background:#17382d;color:#4ade9a}.badge.bad{background:#4a2028;color:#ff9a9a}
form,.stack{display:flex;flex-direction:column;gap:20px}.head+form,.head+.stack,.stack+form,form+.stack{margin-top:24px}.stack:empty{display:none}
.row{display:flex;flex-wrap:wrap;gap:12px 16px;align-items:flex-end}.head+div{margin-top:16px}.row>.grow{flex:1 1 240px;min-width:0}
label{display:block;font-weight:600;font-size:15px;margin-bottom:8px}
input,select{width:100%;height:48px;padding:0 14px;border-radius:10px;border:1px solid #51627c;background:#0c1119;color:#f3f6fa;font:400 16px Inter,system-ui,sans-serif}
.hint{color:#a9b6c9;font-size:14px;margin-top:8px}
button,.button{display:inline-flex;align-items:center;justify-content:center;min-height:48px;padding:0 22px;border-radius:10px;border:1px solid #51627c;background:transparent;color:#f3f6fa;font:600 16px Inter,system-ui,sans-serif;text-decoration:none;cursor:pointer}
button.main,.button.main{background:#d71920;border-color:#d71920}button:disabled{opacity:.6;cursor:default}
button.link{min-height:44px;padding:0 4px;border:0;text-decoration:underline;font-size:15px}
a{color:#f3f6fa}:focus-visible{outline:3px solid #8ab8ff;outline-offset:2px}
.msg{border-radius:10px;padding:14px 16px;font-size:15px}.msg.bad{background:#4a2028;color:#ffd0d0}.msg.good{background:#17382d;color:#b8f5d6}.msg.note{background:#0c1119;color:#a9b6c9}.msg b{color:#f3f6fa}
ul.people{list-style:none;margin:0;padding:0}ul.people li{display:flex;flex-wrap:wrap;gap:4px 16px;align-items:center;padding:10px 0;border-top:1px solid #2c394d}
ul.people .who{flex:1 1 220px;min-width:0;font-weight:600;overflow-wrap:anywhere}ul.people select{width:180px;height:44px}ul.people .role{width:180px;color:#a9b6c9}
ol.steps{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:26px}ol.steps>li{display:flex;gap:16px}ol.steps>li>div:last-child{flex:1;min-width:0}ol.steps h2{font-size:17px;line-height:36px}
body.door{background:#0c1119 url(/setup-assets/background.svg) center/cover no-repeat fixed}
@media(min-width:1200px){body:not(.door):has(.card){background:#0c1119 url(/setup-assets/background-setup.svg) center/cover no-repeat fixed}}
.or{display:flex;align-items:center;gap:14px;color:#a9b6c9;font-size:15px}.or::before,.or::after{content:"";flex:1;height:1px;background:#2c394d}
button.wide,.door form button.main{width:100%}details summary{cursor:pointer;font-weight:600;min-height:44px;display:flex;align-items:center;gap:12px}details summary::before{content:"+";font-size:20px;width:14px}details[open] summary::before{content:"-"}
details+details{border-top:1px solid #2c394d}details .stack{padding:8px 0 24px}details ol{margin:0;padding-left:22px;color:#a9b6c9;font-size:15px}details li{margin-bottom:6px}.on{color:#4ade9a;font-weight:600;font-size:15px}
@media(max-width:600px){header{padding:16px 20px}main{padding:28px 20px 56px}h1{font-size:28px}.card{padding:20px}}
FILE1
cat > "$TMP/setup/background-setup.svg" <<'FILE2'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1600 1000" preserveAspectRatio="xMidYMid slice" fill="none" stroke-linecap="round" stroke-linejoin="round">
<path stroke="#7f93b3" stroke-width="4" opacity=".24" d="M8 484V516M20 470V530M32 433V567M44 440V560M56 418V582M68 439V561M80 464V536M92 455V545M104 457V543M116 418V582M128 415V585M140 403V597M152 385V615M164 387V613M176 451V549M188 469V531M200 472V528M212 460V540M224 449V551M236 442V558M248 426V574M260 471V529M272 476V524M284 494V506M296 497V503"/>
<g stroke="#7f93b3" stroke-width="2" opacity=".13"><path d="M1310 370H1610"/><path d="M1310 530H1610"/><path d="M1310 690H1610"/></g>
<g stroke="#7f93b3" stroke-width="2.5" opacity=".3">
<path d="M1310 494C1325 494 1325 500 1340 500C1355 500 1355 478 1370 478C1385 478 1385 496 1400 496C1415 496 1415 486 1430 486C1445 486 1445 452 1460 452C1475 452 1475 490 1490 490C1505 490 1505 498 1520 498C1535 498 1535 482 1550 482C1565 482 1565 496 1580 496C1595 496 1595 490 1610 490"/>
<path d="M1314 690V672M1329 690V660M1344 690V668M1359 690V646M1374 690V664M1389 690V674M1404 690V656M1419 690V628M1434 690V650M1449 690V666M1464 690V672M1479 690V662M1494 690V640M1509 690V658M1524 690V670M1539 690V664M1554 690V652M1569 690V668M1584 690V674M1599 690V662"/></g>
<g stroke="#d71920" stroke-width="2.5" opacity=".75"><path d="M1310 336C1325 336 1325 328 1340 328C1355 328 1355 334 1370 334C1385 334 1385 318 1400 318C1415 318 1415 326 1430 326C1445 326 1445 350 1460 350C1475 350 1475 322 1490 322C1505 322 1505 316 1520 316"/><circle cx="1520" cy="316" r="9" fill="#d71920"/></g></svg>
FILE2
python3 - "$TMP" "$FROM_VER" "$TO_VER" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1]) / "version.js"; s = p.read_text()
if s.count(sys.argv[2]) != 1: raise SystemExit("PATCH ERROR: version.js")
p.write_text(s.replace(sys.argv[2], sys.argv[3], 1))
PY
for f in version.js; do node --check "$TMP/$f" >/dev/null || fail "$f failed the syntax check"; done
echo PASS
if [[ "$MODE" == "--dry-run" ]]; then echo "DRY RUN PASSED. Nothing was changed. Run again with --apply to install."; exit 0; fi
echo "[3/5] Back up"
mkdir -p "$BACKUP/setup"; chmod 700 "$BACKUP"
for f in "${OLD[@]}"; do cp -a "$APP/$f" "$BACKUP/$f"; done
echo "PASS: $BACKUP"
echo "[4/5] Install and restart"
INSTALLED=1
for f in "${NEW[@]}" "${OLD[@]}"; do install -o root -g root -m 0644 "$TMP/$f" "$APP/$f"; done
systemctl restart vodia-mcp
echo PASS
echo "[5/5] Health check"
OK=0
for _ in {1..30}; do
  if curl -fsS "$URL/health" 2>/dev/null | grep -qF "\"$TO_VER\"" && curl -fsS "$URL/setup" 2>/dev/null | grep -q signin.js && curl -fsS "$URL/setup-assets/background-setup.svg" >/dev/null 2>&1 \
    && [[ "$(curl -s -o /dev/null -w '%{http_code}' "$URL/setup-api/state")" == 401 ]]; then OK=1; break; fi
  sleep 1
done
(( OK )) || fail "the server did not come back healthy on v${TO_VER}"
INSTALLED=0
echo PASS
echo
echo "v${TO_VER} installed. Refresh /setup to see the new background."

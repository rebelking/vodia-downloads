#!/usr/bin/env bash
# Vodia MCP v0.14.9.94 - moving background, dark and light mode
#   Vodia logo, sound waves behind the setup, sign-in and approval pages, and a dark/light button.
#   Looks only: accounts, sign-in, the PBX login and connected AI apps are not changed.
#   sudo bash this-script --dry-run   (default, changes nothing)
#   sudo bash this-script --apply
set -Eeuo pipefail
MODE="${1:---dry-run}"
[[ "$MODE" == "--dry-run" || "$MODE" == "--apply" ]] || { echo "Usage: sudo bash $0 [--dry-run|--apply]" >&2; exit 2; }
[[ ${EUID} -eq 0 ]] || { echo "Run as root/sudo." >&2; exit 1; }
APP="${VODIA_MCP_APP_DIR:-/opt/vodia-mcp}"
FROM_VER="0.14.9.93"; TO_VER="0.14.9.94"
URL="${VODIA_MCP_LOCAL_URL:-http://127.0.0.1:3100}"
OLD=(version.js auth.js setup/index.html setup/styles.css)
NEW=(setup/look.css setup/look.js)
BACKUP="${VODIA_MCP_BACKUP_ROOT:-/var/backups}/vodia-mcp-v${TO_VER}-look-$(date -u +%Y%m%d-%H%M%S)"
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
echo "=== Vodia MCP v${TO_VER} - new look (${MODE#--}) ==="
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
cat > "$TMP/setup/index.html" <<'FILE1'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Vodia MCP</title>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&display=swap">
<link rel="stylesheet" href="/setup-assets/look.css">
<link rel="stylesheet" href="/setup-assets/styles.css">
<script src="/setup-assets/look.js"></script>
</head>
<body>
<header><div class="brand"><svg viewBox="0 0 205.87 100.71" xmlns="http://www.w3.org/2000/svg" role="img" aria-label="Vodia" class="logo"><circle class="vl-red" cx="155.09" cy="45.22" r="6.45"/><circle class="vl-red" cx="193.59" cy="12.28" r="12.28"/><circle class="vl-red" cx="184.98" cy="36.61" r="9.71"/><circle class="vl-red" cx="165.39" cy="30.43" r="7.64"/><path class="vl-ink" d="M104.85,56.91L84.68,115.48H69.73L49.8,56.91H64L76.22,97.67a29.24,29.24,0,0,1,1.18,5.84h0.25a33,33,0,0,1,1.27-6L91,56.91h13.8Z" transform="translate(-49.8 -15.79)"/><path class="vl-ink" d="M120.11,116.5q-10.46,0-16.44-5.86t-6-15.91q0-10.37,6.21-16.23t16.79-5.86q10.41,0,16.34,5.86T142.94,94q0,10.41-6.11,16.46T120.11,116.5Zm0.33-34a8.61,8.61,0,0,0-7.11,3.14q-2.53,3.15-2.53,8.9,0,12,9.72,12,9.27,0,9.27-12.38Q129.79,82.52,120.44,82.52Z" transform="translate(-49.8 -15.79)"/><path class="vl-ink" d="M190.24,115.48H177.33v-5.76h-0.16q-4.41,6.78-12.95,6.78A15.85,15.85,0,0,1,151.6,111q-4.78-5.53-4.78-15.46,0-10.37,5.27-16.62a17.18,17.18,0,0,1,13.8-6.25q8.09,0,11.27,5.8h0.16V53.56h12.91v61.92ZM177.57,95.14V92a9.9,9.9,0,0,0-2.37-6.78,8.37,8.37,0,0,0-12.87.67q-2.41,3.37-2.41,9.25,0,5.51,2.33,8.5a8.27,8.27,0,0,0,12.84-.16A13.11,13.11,0,0,0,177.57,95.14Z" transform="translate(-49.8 -15.79)"/><rect class="vl-ink" x="147.3" y="57.86" width="12.91" height="41.82"/><path class="vl-ink" d="M251.67,115.48H239.45v-6h-0.16a13.63,13.63,0,0,1-12.46,7q-6.09,0-9.58-3.45a12.37,12.37,0,0,1-3.49-9.21q0-12.17,14.42-14l11.35-1.51q0-6.86-7.43-6.86a25.38,25.38,0,0,0-14.21,4.45V76.15a32,32,0,0,1,7.37-2.45,38.75,38.75,0,0,1,8.52-1.06q17.89,0,17.89,17.85v25Zm-12.13-17V95.67l-7.6,1q-6.29.82-6.29,5.68a4.69,4.69,0,0,0,1.53,3.61,5.89,5.89,0,0,0,4.15,1.41,7.64,7.64,0,0,0,5.92-2.51A9.07,9.07,0,0,0,239.54,98.49Z" transform="translate(-49.8 -15.79)"/></svg><strong>MCP</strong></div><div id="top"></div></header>
<main id="main"><p class="muted">Loading&hellip;</p></main>
<noscript>This page needs JavaScript.</noscript>
<script src="/setup-assets/signin.js"></script>
<script src="/setup-assets/app.js"></script>
</body>
</html>
FILE1
cat > "$TMP/setup/styles.css" <<'FILE2'
*{box-sizing:border-box}[hidden]{display:none!important}
body{margin:0;min-height:100vh;color:var(--ink);font:16px/1.5 Inter,system-ui,sans-serif}
header{display:flex;flex-wrap:wrap;gap:12px 32px;justify-content:space-between;align-items:center;padding:20px 40px;border-bottom:1px solid var(--line)}
header strong{font-size:20px}#top{display:flex;flex-wrap:wrap;gap:8px 20px;align-items:center;font-size:15px}
main{max-width:880px;margin:0 auto;padding:44px 40px 72px}main.narrow{max-width:540px}
h1{margin:0 0 8px;font-size:34px;line-height:1.2;letter-spacing:-.01em}h2{margin:0;font-size:20px;line-height:1.3}p{margin:0}
.lead{color:var(--muted);font-size:17px;margin-bottom:28px}.muted{color:var(--muted);font-size:15px}.small{font-size:14px}
.card{background:var(--card);border:1px solid var(--line);border-radius:16px;padding:28px;margin-bottom:20px}
.head{display:flex;flex-wrap:wrap;gap:16px;align-items:center}.head>.text{flex:1 1 280px;min-width:0}
.badge{flex:none;width:36px;height:36px;border-radius:50%;display:grid;place-items:center;font-weight:700;background:var(--chip)}
.badge.now{background:#d71920;color:#fff}.badge.ok{background:var(--ok-bg);color:var(--ok)}.badge.bad{background:var(--bad-bg);color:var(--bad)}
form,.stack{display:flex;flex-direction:column;gap:20px}.head+form,.head+.stack,.stack+form,form+.stack{margin-top:24px}.stack:empty{display:none}
.row{display:flex;flex-wrap:wrap;gap:12px 16px;align-items:flex-end}.head+div{margin-top:16px}.row>.grow{flex:1 1 240px;min-width:0}
label{display:block;font-weight:600;font-size:15px;margin-bottom:8px}
input,select{width:100%;height:48px;padding:0 14px;border-radius:10px;border:1px solid var(--edge);background:var(--bg);color:var(--ink);font:400 16px Inter,system-ui,sans-serif}
.hint{color:var(--muted);font-size:14px;margin-top:8px}
button,.button{display:inline-flex;align-items:center;justify-content:center;min-height:48px;padding:0 22px;border-radius:10px;border:1px solid var(--edge);background:transparent;color:var(--ink);font:600 16px Inter,system-ui,sans-serif;text-decoration:none;cursor:pointer}
button.main,.button.main{background:#d71920;border-color:#d71920;color:#fff}button:disabled{opacity:.6;cursor:default}
button.link{min-height:44px;padding:0 4px;border:0;text-decoration:underline;font-size:15px}
a{color:var(--ink)}:focus-visible{outline:3px solid var(--focus);outline-offset:2px}
.msg{border-radius:10px;padding:14px 16px;font-size:15px}.msg.bad{background:var(--bad-bg);color:var(--bad-ink)}.msg.good{background:var(--ok-bg);color:var(--ok-ink)}.msg.note{background:var(--bg);color:var(--muted)}.msg b{color:var(--ink)}
ul.people{list-style:none;margin:0;padding:0}ul.people li{display:flex;flex-wrap:wrap;gap:4px 16px;align-items:center;padding:10px 0;border-top:1px solid var(--line)}
ul.people .who{flex:1 1 220px;min-width:0;font-weight:600;overflow-wrap:anywhere}ul.people select{width:180px;height:44px}ul.people .role{width:180px;color:var(--muted)}
ol.steps{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:26px}ol.steps>li{display:flex;gap:16px}ol.steps>li>div:last-child{flex:1;min-width:0}ol.steps h2{font-size:17px;line-height:36px}
.apps{display:flex;flex-wrap:wrap;gap:10px}.apps button{flex:1 1 150px;gap:10px;padding:0 14px}.apps button[aria-pressed=true]{background:var(--chip);border-color:var(--ink)}.apps .on{font-size:14px}.steps .stack{gap:12px}
.or{display:flex;align-items:center;gap:14px;color:var(--muted);font-size:15px}.or::before,.or::after{content:"";flex:1;height:1px;background:var(--line)}
button.wide,.door form button.main{width:100%}details summary{cursor:pointer;font-weight:600;min-height:44px;display:flex;align-items:center;gap:12px}details summary::before{content:"+";font-size:20px;width:14px}details[open] summary::before{content:"-"}
details+details{border-top:1px solid var(--line)}details .stack{padding:8px 0 24px}details ol{margin:0;padding-left:22px;color:var(--muted);font-size:15px}details li{margin-bottom:6px}.on{color:var(--ok);font-weight:600;font-size:15px}
@media(max-width:600px){header{padding:16px 20px}main{padding:28px 20px 56px}h1{font-size:28px}.card{padding:20px}}
header{background:var(--bg)}#top{margin-left:auto}
button:not(.main):not(.link),.button:not(.main){background-color:var(--card)}.apps button[aria-pressed=true]{background:var(--chip)}

main>p.muted{width:fit-content;background:var(--bg);border-radius:10px;padding:8px 12px;margin-left:-12px}
FILE2
cat > "$TMP/setup/look.css" <<'FILE3'
/* Colors for dark and light, the moving background and the button that switches them. */
:root{color-scheme:dark;--bg:#0c1119;--ink:#f3f6fa;--muted:#a9b6c9;--line:#2c394d;--card:#161e2b;--edge:#51627c;--chip:#263246;--ok-bg:#17382d;--ok:#4ade9a;--ok-ink:#b8f5d6;--bad-bg:#4a2028;--bad:#ff9a9a;--bad-ink:#ffd0d0;--focus:#8ab8ff;--wave-1:#1b2740;--wave-2:#4a1726;--wave-3:#8f1822;--wave-4:#d71920}
@media(prefers-color-scheme:light){:root:not([data-theme=dark]){color-scheme:light;--bg:#f5f4f2;--ink:#14181f;--muted:#525b6a;--line:#dddad5;--card:#fff;--edge:#848c99;--chip:#e9e7e3;--ok-bg:#dcf2e6;--ok:#0a6b42;--ok-ink:#0b5536;--bad-bg:#fde4e4;--bad:#a3141c;--bad-ink:#7d1218;--focus:#1d5fd1;--wave-1:#e2e3ea;--wave-2:#f6cfcd;--wave-3:#ee8d8b;--wave-4:#d71920}}
:root[data-theme=light]{color-scheme:light;--bg:#f5f4f2;--ink:#14181f;--muted:#525b6a;--line:#dddad5;--card:#fff;--edge:#848c99;--chip:#e9e7e3;--ok-bg:#dcf2e6;--ok:#0a6b42;--ok-ink:#0b5536;--bad-bg:#fde4e4;--bad:#a3141c;--bad-ink:#7d1218;--focus:#1d5fd1;--wave-1:#e2e3ea;--wave-2:#f6cfcd;--wave-3:#ee8d8b;--wave-4:#d71920}
html{background:var(--bg)}body{position:relative;z-index:0}
#look{position:fixed;inset:0;width:100%;height:100%;z-index:-1;pointer-events:none}
#theme{display:inline-flex;align-items:center;border-radius:10px;border:1px solid var(--edge);color:var(--ink);font-family:inherit;font-weight:600;cursor:pointer;gap:8px;min-height:44px;padding:0 14px;font-size:15px;background:var(--card)}
@media(max-width:600px){#theme span{display:none}#theme{padding:0 12px}}
.brand{display:flex;align-items:flex-end;gap:10px}.logo{display:block;height:38px;width:auto}.logo .vl-red{fill:#e2231a}.logo .vl-ink{fill:var(--ink)}header .brand strong{font-size:20px;line-height:1;font-weight:600;color:var(--muted)}
FILE3
cat > "$TMP/setup/look.js" <<'FILE4'
// Moving background and the dark/light button. Decoration only: nothing here reads PBX data.
(() => {
  const root = document.documentElement;
  const read = (key) => { try { return localStorage.getItem(key); } catch { return null; } };
  const save = (key, value) => { try { localStorage.setItem(key, value); } catch {} };
  const system = matchMedia("(prefers-color-scheme: light)");
  const theme = () => root.dataset.theme || (system.matches ? "light" : "dark");
  if (read("vodia-theme")) root.dataset.theme = read("vodia-theme");

  const still = matchMedia("(prefers-reduced-motion: reduce)");
  const canvas = document.createElement("canvas"), g = canvas.getContext("2d");
  canvas.id = "look"; canvas.setAttribute("aria-hidden", "true");
  let W = 0, H = 0, waves = [];
  const TAU = Math.PI * 2;

  // Layers of sound rolling along the bottom of the page.
  function sound(t) {
    waves.forEach((color, i) => {
      const base = H * (0.5 + i * 0.125), tall = H * (0.1 - i * 0.014), speed = 0.22 + i * 0.09, size = W / (1.35 + i * 0.35);
      g.beginPath(); g.moveTo(0, H);
      for (let x = 0; x <= W + 12; x += 12) { const p = x / size * TAU; g.lineTo(x, base + Math.sin(p + t * speed) * tall * (0.7 + 0.3 * Math.sin(t * 0.3 + i)) + Math.sin(p * 2.3 - t * speed * 1.6 + i) * tall * 0.4); }
      g.lineTo(W, H); g.closePath(); g.globalAlpha = 1; g.fillStyle = color; g.fill();
    });
  }

  let last = 0, clock = 2.6, frame = 0;
  function draw() { g.globalAlpha = 1; g.clearRect(0, 0, W, H); sound(clock); }
  function tick(now) { frame = requestAnimationFrame(tick); if (now - last < 30) return; clock += Math.min(0.1, (now - last) / 1000); last = now; draw(); }
  function play() { cancelAnimationFrame(frame); draw(); if (!still.matches && !document.hidden) frame = requestAnimationFrame(tick); }
  function colors() { const css = getComputedStyle(root), get = (name) => css.getPropertyValue(name).trim(); waves = [1, 2, 3, 4].map((i) => get("--wave-" + i)); }
  function size() { const ratio = Math.min(devicePixelRatio || 1, 1.5); W = innerWidth; H = innerHeight; canvas.width = W * ratio; canvas.height = H * ratio; g.setTransform(ratio, 0, 0, ratio, 0, 0); draw(); }

  function button() {
    const el = document.createElement("button"); el.type = "button"; el.id = "theme";
    const sun = '<circle cx="12" cy="12" r="4.5"/><path d="M12 2v2.5M12 19.5V22M2 12h2.5M19.5 12H22M4.9 4.9l1.8 1.8M17.3 17.3l1.8 1.8M4.9 19.1l1.8-1.8M17.3 6.7l1.8-1.8"/>', moon = '<path d="M20 14.5A8.5 8.5 0 0 1 9.5 4 8.5 8.5 0 1 0 20 14.5Z"/>';
    const paint = () => { const light = theme() === "light"; el.innerHTML = `<svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${light ? moon : sun}</svg><span>${light ? "Dark" : "Light"}</span>`; el.setAttribute("aria-label", `Switch to ${light ? "dark" : "light"} mode`); };
    el.addEventListener("click", () => { root.dataset.theme = theme() === "light" ? "dark" : "light"; save("vodia-theme", root.dataset.theme); });
    const changed = () => { paint(); colors(); draw(); };
    new MutationObserver(changed).observe(root, { attributes: true, attributeFilter: ["data-theme"] }); system.addEventListener("change", changed);
    paint(); return el;
  }
  function start() {
    document.body.prepend(canvas); document.querySelector("header")?.append(button());
    colors(); size(); play();
    addEventListener("resize", size); document.addEventListener("visibilitychange", play); still.addEventListener("change", play);
  }
  document.readyState === "loading" ? addEventListener("DOMContentLoaded", start) : start();
})();
FILE4
python3 - "$TMP" "$FROM_VER" "$TO_VER" <<'PY'
from pathlib import Path
import sys
root, old_v, new_v = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
def once(s, text, name):
    if s.count(text) != 1: raise SystemExit(f"PATCH ERROR: {name}: expected 1 match, found {s.count(text)}")
p = root / "version.js"; s = p.read_text(); once(s, old_v, "version.js"); p.write_text(s.replace(old_v, new_v, 1))
p = root / "auth.js"; s = p.read_text()
start = "\nexport function page(title, body) {\n"; once(s, start, "auth.js page"); a = s.index(start); b = s.index("\n}\n", a) + 3
if b - a > 4000: raise SystemExit("PATCH ERROR: auth.js page: unexpected size")
s = s[:a] + """
export function page(title, body) {
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${escapeHtml(title)}</title><link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter:wght@400;600;700&display=swap"><link rel="stylesheet" href="/setup-assets/look.css"><script src="/setup-assets/look.js"></script><style>
  body{margin:0;min-height:100vh;color:var(--ink);font:16px/1.5 Inter,system-ui,-apple-system,Segoe UI,sans-serif}header{display:flex;justify-content:space-between;align-items:center;padding:20px 40px;background:var(--bg);border-bottom:1px solid var(--line)}header strong{font-size:20px}.card{box-sizing:border-box;width:calc(100% - 32px);max-width:460px;margin:6vh auto;padding:32px;border:1px solid var(--line);border-radius:16px;background:var(--card)}h1{margin-top:0}label{display:block;margin:16px 0 6px;font-weight:600;font-size:15px}input{box-sizing:border-box;width:100%;height:48px;padding:0 14px;border:1px solid var(--edge);border-radius:10px;background:var(--bg);color:var(--ink);font:400 16px Inter,system-ui,sans-serif}main button{margin-top:20px;min-height:48px;padding:11px 18px;border:1px solid #d71920;border-radius:10px;background:#d71920;color:#fff;font:600 16px Inter,system-ui,sans-serif;cursor:pointer}main .secondary{margin-left:8px;border-color:var(--edge);background:var(--card);color:var(--ink)}a{color:var(--ink)}:focus-visible{outline:3px solid var(--focus);outline-offset:2px}form button:only-of-type,main .other{width:100%}main .other,.button{box-sizing:border-box;border:1px solid var(--edge);background:var(--card);color:var(--ink)}main .other{margin-top:12px}.button{display:inline-block;padding:11px 22px;border-radius:10px;font-weight:600;text-decoration:none}#signin{margin-top:22px;padding-top:10px;border-top:1px solid var(--line)}.error{padding:10px 14px;border-radius:10px;background:var(--bad-bg);color:var(--bad-ink)}.muted{color:var(--muted)}.scope{background:var(--chip);padding:10px 14px;border-radius:10px;font-weight:600}@media(max-width:600px){header{padding:16px 20px}.card{padding:24px;margin:24px auto}}</style></head><body><header><div class="brand"><svg viewBox="0 0 205.87 100.71" xmlns="http://www.w3.org/2000/svg" role="img" aria-label="Vodia" class="logo"><circle class="vl-red" cx="155.09" cy="45.22" r="6.45"/><circle class="vl-red" cx="193.59" cy="12.28" r="12.28"/><circle class="vl-red" cx="184.98" cy="36.61" r="9.71"/><circle class="vl-red" cx="165.39" cy="30.43" r="7.64"/><path class="vl-ink" d="M104.85,56.91L84.68,115.48H69.73L49.8,56.91H64L76.22,97.67a29.24,29.24,0,0,1,1.18,5.84h0.25a33,33,0,0,1,1.27-6L91,56.91h13.8Z" transform="translate(-49.8 -15.79)"/><path class="vl-ink" d="M120.11,116.5q-10.46,0-16.44-5.86t-6-15.91q0-10.37,6.21-16.23t16.79-5.86q10.41,0,16.34,5.86T142.94,94q0,10.41-6.11,16.46T120.11,116.5Zm0.33-34a8.61,8.61,0,0,0-7.11,3.14q-2.53,3.15-2.53,8.9,0,12,9.72,12,9.27,0,9.27-12.38Q129.79,82.52,120.44,82.52Z" transform="translate(-49.8 -15.79)"/><path class="vl-ink" d="M190.24,115.48H177.33v-5.76h-0.16q-4.41,6.78-12.95,6.78A15.85,15.85,0,0,1,151.6,111q-4.78-5.53-4.78-15.46,0-10.37,5.27-16.62a17.18,17.18,0,0,1,13.8-6.25q8.09,0,11.27,5.8h0.16V53.56h12.91v61.92ZM177.57,95.14V92a9.9,9.9,0,0,0-2.37-6.78,8.37,8.37,0,0,0-12.87.67q-2.41,3.37-2.41,9.25,0,5.51,2.33,8.5a8.27,8.27,0,0,0,12.84-.16A13.11,13.11,0,0,0,177.57,95.14Z" transform="translate(-49.8 -15.79)"/><rect class="vl-ink" x="147.3" y="57.86" width="12.91" height="41.82"/><path class="vl-ink" d="M251.67,115.48H239.45v-6h-0.16a13.63,13.63,0,0,1-12.46,7q-6.09,0-9.58-3.45a12.37,12.37,0,0,1-3.49-9.21q0-12.17,14.42-14l11.35-1.51q0-6.86-7.43-6.86a25.38,25.38,0,0,0-14.21,4.45V76.15a32,32,0,0,1,7.37-2.45,38.75,38.75,0,0,1,8.52-1.06q17.89,0,17.89,17.85v25Zm-12.13-17V95.67l-7.6,1q-6.29.82-6.29,5.68a4.69,4.69,0,0,0,1.53,3.61,5.89,5.89,0,0,0,4.15,1.41,7.64,7.64,0,0,0,5.92-2.51A9.07,9.07,0,0,0,239.54,98.49Z" transform="translate(-49.8 -15.79)"/></svg><strong>MCP</strong></div></header><main class="card">${body}</main></body></html>`;
}
""" + s[b:]
old = '`<h1>Vodia MCP</h1><p class="muted">Sign in to continue'; once(s, old, "auth.js heading"); s = s.replace(old, '`<h1>Sign in</h1><p class="muted">Sign in to continue', 1)
p.write_text(s)
PY
for f in version.js auth.js setup/look.js; do node --check "$TMP/$f" >/dev/null || fail "$f failed the syntax check"; done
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
  if curl -fsS "$URL/health" 2>/dev/null | grep -qF "\"$TO_VER\"" && curl -fsS "$URL/setup" 2>/dev/null | grep -q signin.js && curl -fsS "$URL/setup-assets/look.js" 2>/dev/null | grep -q vodia-theme && curl -fsS "$URL/setup-assets/look.css" >/dev/null 2>&1 \
    && [[ "$(curl -s -o /dev/null -w '%{http_code}' "$URL/setup-api/state")" == 401 ]]; then OK=1; break; fi
  sleep 1
done
(( OK )) || fail "the server did not come back healthy on v${TO_VER}"
INSTALLED=0
echo PASS
echo
echo "v${TO_VER} installed. Refresh /setup to see it."

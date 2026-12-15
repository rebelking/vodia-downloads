#!/usr/bin/env bash
# Makes a clean copy of the Vodia MCP code and checks it for anything private.
# Changes nothing in /opt/vodia-mcp and sends nothing anywhere. Found secrets are never printed, only where they are.
#   sudo bash this-script
set -Eeuo pipefail
[[ ${EUID} -eq 0 ]] || { echo "Run as root/sudo." >&2; exit 1; }
export APP="${VODIA_MCP_APP_DIR:-/opt/vodia-mcp}" OUT="${VODIA_MCP_PACKAGE_DIR:-/root/vodia-mcp-package}"
export SECRET_FILES="${VODIA_MCP_SECRET_FILES:-/etc/vodia-mcp.env /root/vodia-mcp-credentials.txt /var/lib/vodia-mcp/*.key}"
python3 -I - <<'PY'
import base64, collections, glob, hashlib, os, re, shutil, sys
from pathlib import Path
app, out = Path(os.environ["APP"]), Path(os.environ["OUT"])
marker = out / ".vodia-mcp-package"
if out.exists():
    if not marker.exists(): sys.exit(f"FAIL: {out} already exists and was not made by this script. Nothing was changed.")
    shutil.rmtree(out)
old = re.compile(r"(\.pre-|\.bak|\.before-|\.orig$|~$)|^upgrade-vodia-mcp-.*\.sh$")
never = re.compile(r"(\.env($|\.(?!example$))|\.key$|\.pem$|\.enc$|\.log$|\.db($|[-.])|\.sqlite|\.jsonl$|\.tgz$|\.zip$|credentials.*\.txt$)", re.I)
left = collections.Counter(); kept = []
for root, dirs, files in os.walk(app):
    dirs[:] = sorted(d for d in dirs if d not in ("node_modules", ".git"))
    for f in sorted(files):
        p = Path(root, f); rel = p.relative_to(app)
        if p.is_symlink(): left["links"] += 1; continue
        if old.search(f): left["old copies and old upgrade scripts"] += 1; continue
        if never.search(f): left["private file types"] += 1; continue
        (out / rel).parent.mkdir(parents=True, exist_ok=True); shutil.copyfile(p, out / rel); kept.append(rel)
marker.parent.mkdir(parents=True, exist_ok=True); marker.write_text("made by check-vodia-mcp-package.sh\n"); out.chmod(0o700)
print(f"[1/3] Clean copy: {len(kept)} files in {out}")
for k, n in left.items(): print(f"      left out {n} {k}")

# The real secrets on this server, looked for exactly and in base64.
real = {}
for pattern in os.environ["SECRET_FILES"].split():
    for name in glob.glob(pattern):
        data = Path(name).read_bytes()
        if name.endswith(".key"):
            for form in (data.strip(), data.hex().encode(), base64.b64encode(data)):
                if len(form) >= 12: real[form] = Path(name).name
            continue
        for line in data.decode("utf-8", "replace").splitlines():
            m = re.match(r"\s*(?:export\s+)?([A-Za-z][\w .-]*?)\s*[=:]\s*(.+?)\s*$", line)
            if not m: continue
            label, value = m[1], m[2].strip("'\"")
            if not re.search(r"pass|secret|token|key|credential", label, re.I): continue
            if len(value) < 8 or value.startswith(("/", "http")) or value.lower() in ("password", "disabled"): continue
            for v in [value] + [x.strip() for x in value.split(",") if len(x.strip()) >= 8]:
                real[v.encode()] = label; real[base64.b64encode(v.encode())] = label
print(f"[2/3] Looking for the {len(set(real.values()))} real passwords and keys from this server")
hits = []
shapes = [("private key", rb"-----BEGIN [A-Z ]*PRIVATE KEY-----"), ("AWS access key", rb"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"), ("GitHub token", rb"\bgh[pousr]_[A-Za-z0-9]{30,}|\bgithub_pat_\w{30,}"),
  ("API key", rb"\bsk-[A-Za-z0-9_-]{20,}|\bKEY[0-9A-F]{20,}_\w+|\bAIza[\w-]{30,}|\bGOCSPX-[\w-]{20,}"), ("login inside a web address", rb"https?://[^\s/:@\"'`<>${}]+:[^\s/@\"'`<>${}]+@"), ("Basic login", rb"Basic [A-Za-z0-9+/]{16,}={0,2}")]
look = [("AWS account number", rb"arn:aws:[a-z0-9-]+:[a-z0-9-]*:(\d{12})\b"), ("email address", rb"\b[\w.+-]+@([\w-]+\.)+[a-z]{2,}\b"), ("public IP address", rb"(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?![\d.])"),
  ("real host name", rb"\b[\w.-]*(?:audiomercy\.com|tryvodia\.com)\b"), ("phone number", rb"\+1\d{10}\b")]
for rel in kept:
    data = (out / rel).read_bytes()
    for value, label in real.items():
        if value in data: hits.append(f"{rel}:{data[:data.index(value)].count(b'\n') + 1}  real value of {label}")
    for label, rx in shapes:
        for m in re.finditer(rx, data): hits.append(f"{rel}:{data[:m.start()].count(b'\n') + 1}  {label}")
for h in sorted(set(hits))[:60]: print("      FOUND  " + h)
print("      " + (f"{len(set(hits))} FOUND. Do not share this copy yet." if hits else "PASS: none found"))
print("[3/3] Names and addresses to review (not secrets, but may be yours or a customer's)")
safe = re.compile(rb"example|localhost|^(?:127|10|0|255|169\.254|192\.168|172\.(?:1[6-9]|2\d|3[01])|192\.0\.2|198\.51\.100|203\.0\.113|1\.1\.1\.1|8\.8\.[48]\.[48])\.?|@(?:aws-sdk|modelcontextprotocol|types|smithy)|\.(?:js|json|mjs|png|svg)$")
for label, rx in look:
    seen = collections.defaultdict(collections.Counter)
    for rel in kept:
        if rel.name == "package-lock.json" or ".bundle." in rel.name: continue
        for m in re.finditer(rx, (out / rel).read_bytes()):
            v = m[1] if label.startswith("AWS") else m[0]
            if safe.search(v) or (label.startswith("public IP") and any(int(x) > 255 for x in v.split(b"."))): continue
            seen[v.decode("utf-8", "replace")][str(rel)] += 1
    print(f"      {label}: {len(seen)}")
    for v, files in sorted(seen.items(), key=lambda kv: -sum(kv[1].values()))[:15]: print(f"        {v}  in {', '.join(list(files)[:4])}{' ...' if len(files) > 4 else ''}")
# Customer names, kept as fingerprints so this script does not name anyone.
people = set("03660c5ed7c8549f 18888f71730aef79 616652886c2f6568 85af70cde80552a2 8d2e02a126c266ca 910b192a51b338d0 b9fb461ceb28f5df d1c365b14723f519 f12a868948fb2ef3".split()); named = collections.Counter()
for rel in kept:
    for n, line in enumerate((out / rel).read_bytes().lower().split(b"\n"), 1):
        if len(line) > 200000: continue
        for word in set(re.findall(rb"[a-z0-9]{5,30}", line)) | set(re.findall(rb"[a-z0-9-]{5,30}", line)):
            if hashlib.sha256(word).hexdigest()[:16] in people: named[f"{rel}:{n}"] += 1
print(f"      customer names: {len(named)}" + "".join(f"\n        {w}" for w in sorted(named)[:25]))
whole = hashlib.sha256(b"".join(hashlib.sha256((out / r).read_bytes()).digest() for r in kept)).hexdigest()
for f in ("generated/api-catalog.json", "http.js", "auth.js", "index.js", "admin.js"):
    if (out / f).exists(): print(f"  {hashlib.sha256((out / f).read_bytes()).hexdigest()[:16]}  {f}")
print(f"  {whole[:16]}  whole copy")
PY

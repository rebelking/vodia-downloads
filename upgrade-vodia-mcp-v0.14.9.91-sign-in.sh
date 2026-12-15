#!/usr/bin/env bash
# Vodia MCP v0.14.9.91 - passkeys, Google and Microsoft sign-in, new sign-in background
#   Passkeys work straight away (Windows Hello, Touch ID, phones).
#   Google and Microsoft stay off until an administrator turns them on at /setup.
#   Nobody gets an account without an invite. Passwords keep working.
# Existing pages, accounts, tokens and Claude connections keep working.
#   sudo bash this-script --dry-run   (default, changes nothing)
#   sudo bash this-script --apply
set -Eeuo pipefail
MODE="${1:---dry-run}"
[[ "$MODE" == "--dry-run" || "$MODE" == "--apply" ]] || { echo "Usage: sudo bash $0 [--dry-run|--apply]" >&2; exit 2; }
[[ ${EUID} -eq 0 ]] || { echo "Run as root/sudo." >&2; exit 1; }
APP="${VODIA_MCP_APP_DIR:-/opt/vodia-mcp}"
FROM_VER="0.14.9.90"; TO_VER="0.14.9.91"
URL="${VODIA_MCP_LOCAL_URL:-http://127.0.0.1:3100}"
DB="${VODIA_MCP_DB:-/var/lib/vodia-mcp/auth.db}"
OLD=(version.js auth.js setup-v1.js setup/index.html setup/styles.css setup/app.js)
NEW=(signin-v1.js setup/signin.js setup/background.svg)
BACKUP="${VODIA_MCP_BACKUP_ROOT:-/var/backups}/vodia-mcp-v${TO_VER}-sign-in-$(date -u +%Y%m%d-%H%M%S)"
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
echo "=== Vodia MCP v${TO_VER} - sign-in options (${MODE#--}) ==="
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
cat > "$TMP/setup-v1.js" <<'FILE1'
// Vodia MCP setup page: one login for the PBX connection, the Claude address and people.
import { createHash, randomBytes, randomUUID } from "node:crypto";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { loadProviderConnections, saveProviderConnection } from "./provider-connections-store-v1.js";
import { installSignIn } from "./signin-v1.js";

const WEB = join(dirname(fileURLToPath(import.meta.url)), "setup");
const LINK_DAYS = 7;
const now = () => Math.floor(Date.now() / 1000);
const sha = (value) => createHash("sha256").update(String(value)).digest("hex");
class Problem extends Error { constructor(status, message) { super(message); this.status = status; } }

// Signs in to the PBX once. Never logs or returns the password.
export async function checkPbx({ address, username, password }) {
  let reply;
  try {
    reply = await fetch(`${address}/rest/system/status`, {
      headers: { authorization: "Basic " + Buffer.from(`${username}:${password}`, "utf8").toString("base64") },
      redirect: "manual",
      signal: AbortSignal.timeout(10000),
    });
    await reply.body?.cancel();
  } catch {
    return { ok: false, reason: "unreachable", message: "We could not reach the PBX at this address. Check the address." };
  }
  if (reply.status === 200) return { ok: true, message: "The PBX accepted the login." };
  if (reply.status === 401 || reply.status === 403) return { ok: false, reason: "refused", message: "We found the PBX, but it refused this login." };
  return { ok: false, reason: "other", message: `The PBX gave an unexpected answer (HTTP ${reply.status}). Check the address.` };
}

export function installSetup(app, { auth, audit, express }) {
  const base = auth.config.publicBase;
  const db = auth.db;
  db.exec(`CREATE TABLE IF NOT EXISTS setup_links (
    id TEXT PRIMARY KEY, token_hash TEXT NOT NULL UNIQUE, kind TEXT NOT NULL, email TEXT NOT NULL, role TEXT,
    user_id TEXT, created_by TEXT NOT NULL, created_at INTEGER NOT NULL, expires_at INTEGER NOT NULL, used_at INTEGER)`);

  const attempts = new Map();
  function limit(req, name, max) {
    const key = `${name}:${req.ip}`, time = now();
    if (attempts.size > 5000) attempts.clear();
    const recent = (attempts.get(key) || []).filter((at) => at > time - 900);
    if (recent.length >= max) throw new Problem(429, "Too many tries. Wait 15 minutes, then try again.");
    attempts.set(key, [...recent, time]);
  }
  const active = () => ({
    address: String(process.env.VODIA_URL || "").replace(/\/+$/, ""),
    username: process.env.VODIA_USER || "",
    password: process.env.VODIA_PASS || "",
  });
  let lastCheck = null;
  async function pbxState() {
    const login = active();
    const saved = loadProviderConnections().providers?.pbx || {};
    const restarting = Boolean(saved.credentialsVerifiedAt) &&
      (saved.baseUrl !== login.address || saved.apiUsername !== login.username || saved.apiPassword !== login.password);
    if (restarting) return { restarting, ok: false, address: saved.baseUrl, username: saved.apiUsername };
    // Cached for a minute so reloading the page cannot look like password guessing.
    if (!lastCheck || lastCheck.at < Date.now() - 60000) lastCheck = { at: Date.now(), ...(await checkPbx(login)) };
    const { at, ...result } = lastCheck;
    return { restarting, ...result, address: login.address, username: login.username };
  }
  function session(req) {
    const found = auth.getSession(req);
    const user = found?.user_id ? auth.getUser(found.user_id) : null;
    return user?.status === "active" ? { user, csrf: found.csrf_token, raw: found } : null;
  }
  function signIn(req, res, userId) {
    const old = auth.getSession(req);
    if (old) db.prepare("DELETE FROM browser_sessions WHERE session_hash=?").run(old.session_hash);
    return auth.createSession(res, userId);
  }
  const me = (user, csrf) => ({ csrf, email: user.email, name: user.display_name, admin: user.role === "admin", connectorUrl: `${base}/mcp`, claude: usesClaude(user.id), signIn: extra.own(user.id) });
  const usesClaude = (id) => Boolean(db.prepare("SELECT 1 FROM tokens WHERE user_id=? AND token_type='refresh' AND revoked_at IS NULL AND expires_at>? LIMIT 1").get(id, now()));

  const api = express.Router();
  const route = (method, path, access, work) => api[method](path, async (req, res) => {
    res.setHeader("Cache-Control", "no-store");
    try {
      if (method === "post" && req.get("origin") !== new URL(base).origin) throw new Problem(403, "Open this page from its own address and try again.");
      const who = session(req);
      if (access !== "open") {
        if (!who) throw new Problem(401, "Please sign in.");
        if (method === "post" && req.get("x-setup-csrf") !== who.csrf) throw new Problem(403, "Refresh the page and try again.");
        if (access === "admin" && who.user.role !== "admin") throw new Problem(403, "Only an administrator can do this.");
      }
      res.json(await work(req, res, who));
    } catch (error) {
      if (!(error instanceof Problem)) console.error("[vodia-mcp] setup request failed:", error?.message || error);
      res.status(error.status || 500).json({ error: error instanceof Problem ? error.message : "Something went wrong. Try again.", ...(error.reason ? { reason: error.reason } : {}) });
    }
  });
  const log = (event, who, details = {}) => audit(event, { actor: `user:${who.user.id}`, ...details });

  function makeLink({ kind, email, role = null, userId = null, who }) {
    const token = randomBytes(32).toString("base64url");
    db.prepare("DELETE FROM setup_links WHERE email=? AND used_at IS NULL").run(email);
    db.prepare("INSERT INTO setup_links (id,token_hash,kind,email,role,user_id,created_by,created_at,expires_at) VALUES (?,?,?,?,?,?,?,?,?)")
      .run(randomUUID(), sha(token), kind, email, role, userId, who.user.id, now(), now() + LINK_DAYS * 86400);
    // After "#" so the secret never reaches server logs.
    return { link: `${base}/join#${token}`, email, days: LINK_DAYS };
  }
  function openLink(token) {
    const row = db.prepare("SELECT * FROM setup_links WHERE token_hash=? AND used_at IS NULL AND expires_at>?").get(sha(token || ""), now());
    if (!row) throw new Problem(410, "This link has expired or was already used. Ask for a new one.");
    return row;
  }
  function person(id) {
    const user = auth.getUser(String(id));
    if (!user) throw new Problem(404, "That person no longer exists.");
    return user;
  }

  // Uses up an invite or password link and returns the account it belongs to.
  function acceptLink(token, password) {
    const row = openLink(token);
    let user;
    if (row.kind === "password") {
      if (person(row.user_id).status !== "active") throw new Problem(410, "This account is turned off.");
      user = auth.resetPassword(row.user_id, password);
    } else {
      if (auth.listUsers().some((item) => item.email === row.email)) throw new Problem(409, "This email already has an account. Sign in instead.");
      user = auth.createUser({ email: row.email, displayName: row.email.split("@")[0], password, role: row.role });
    }
    db.prepare("UPDATE setup_links SET used_at=? WHERE id=?").run(now(), row.id);
    audit("setup_link_used", { actor: `user:${user.id}`, kind: row.kind });
    return user;
  }
  const extra = installSignIn(app, { auth, audit, route, limit, Problem, signIn, session, me, acceptLink, openLink });

  route("get", "/options", "open", () => extra.options());
  route("get", "/me", "user", (_req, _res, who) => me(who.user, who.csrf));
  route("post", "/login", "open", (req, res) => {
    limit(req, "login", 20);
    const user = auth.authenticate(req.body?.email, req.body?.password);
    if (!user) throw new Problem(401, "That email or password is not right. After 5 wrong tries, the account locks for 15 minutes.");
    return me(user, signIn(req, res, user.id).csrf_token);
  });
  route("post", "/logout", "user", (_req, _res, who) => {
    db.prepare("DELETE FROM browser_sessions WHERE session_hash=?").run(who.raw.session_hash);
    return { ok: true };
  });
  route("get", "/state", "admin", async (_req, _res, who) => ({
    ...me(who.user, who.csrf),
    pbx: await pbxState(),
    sso: extra.settings(),
    people: auth.listUsers().map((user) => ({ id: user.id, email: user.email, role: user.role, status: user.status, you: user.id === who.user.id })),
    invites: db.prepare("SELECT id,email,role FROM setup_links WHERE kind='invite' AND used_at IS NULL AND expires_at>? ORDER BY email").all(now()),
  }));
  route("post", "/pbx", "admin", async (req, _res, who) => {
    limit(req, "pbx", 10);
    let address;
    try {
      const url = new URL(String(req.body?.address || "").trim());
      if (url.protocol !== "https:" || url.username || url.password) throw new Error();
      address = url.origin;
    } catch { throw new Problem(422, "The PBX address must start with https://"); }
    const username = String(req.body?.username || "").trim(), password = String(req.body?.password || "");
    if (!username || !password) throw new Problem(422, "Enter the username and password.");
    const result = await checkPbx({ address, username, password });
    if (!result.ok) throw Object.assign(new Problem(422, `${result.message} Nothing was saved.`), { reason: result.reason });
    saveProviderConnection("pbx", { baseUrl: address, apiUsername: username, apiPassword: password, credentialsVerifiedAt: new Date().toISOString() });
    log("setup_pbx_login_saved", who, { pbx: address });
    return { ok: true };
  });
  route("post", "/invites", "admin", (req, _res, who) => {
    const email = String(req.body?.email || "").trim().toLowerCase(), role = req.body?.role === "admin" ? "admin" : "viewer";
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 254) throw new Problem(422, "Enter a valid email address.");
    if (auth.listUsers().some((user) => user.email === email)) throw new Problem(409, "That person already has an account.");
    log("setup_invite_created", who, { email, role });
    return makeLink({ kind: "invite", email, role, who });
  });
  route("post", "/invites/:id/cancel", "admin", (req, _res, who) => {
    db.prepare("DELETE FROM setup_links WHERE id=? AND used_at IS NULL").run(req.params.id);
    log("setup_invite_cancelled", who, { invite_id: req.params.id });
    return { ok: true };
  });
  route("post", "/people/:id/password-link", "admin", (req, _res, who) => {
    const user = person(req.params.id);
    if (user.status !== "active") throw new Problem(409, "Turn this account on first.");
    log("setup_password_link_created", who, { user_id: user.id });
    return makeLink({ kind: "password", email: user.email, userId: user.id, who });
  });
  route("post", "/people/:id/access", "admin", (req, _res, who) => {
    const user = person(req.params.id);
    if (user.id === who.user.id) throw new Problem(409, "You cannot change your own access.");
    const access = String(req.body?.access || "");
    if (access === "off") {
      auth.setUserStatus(user.id, "disabled");
      db.prepare("DELETE FROM setup_links WHERE user_id=? AND used_at IS NULL").run(user.id);
    } else if (access === "on") auth.setUserStatus(user.id, "active");
    else if (access === "viewer" || access === "admin") auth.setUserRole(user.id, access);
    else throw new Problem(422, "Choose what this person can do.");
    log("setup_access_changed", who, { user_id: user.id, access });
    return { ok: true };
  });
  route("post", "/join/check", "open", (req) => {
    limit(req, "join", 30);
    const row = openLink(req.body?.token);
    return { kind: row.kind, email: row.email, from: auth.getUser(row.created_by)?.display_name || "Your administrator" };
  });
  route("post", "/join/accept", "open", (req, res) => {
    limit(req, "join", 30);
    const password = String(req.body?.password || "");
    openLink(req.body?.token);
    if (password.length < 12) throw new Problem(422, "Use at least 12 characters.");
    const user = acceptLink(req.body?.token, password);
    return me(user, signIn(req, res, user.id).csrf_token);
  });
  api.use((_req, res) => res.status(404).json({ error: "Not found" }));

  app.use(["/setup", "/join", "/setup-assets"], (_req, res, next) => {
    res.setHeader("Content-Security-Policy", "default-src 'none'; script-src 'self'; connect-src 'self'; style-src 'self' https://fonts.googleapis.com; font-src https://fonts.gstatic.com; img-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'");
    res.setHeader("Referrer-Policy", "no-referrer");
    res.setHeader("Cache-Control", "no-cache");
    next();
  });
  app.use("/setup-api", api);
  app.get(["/setup", "/setup/", "/join", "/join/"], (_req, res) => res.sendFile(join(WEB, "index.html"), { cacheControl: false }));
  app.use("/setup-assets", express.static(WEB, { index: false, cacheControl: false }));
}
FILE1
cat > "$TMP/signin-v1.js" <<'FILE2'
// Passkeys, Google and Microsoft sign-in for Vodia MCP. These only sign in people who
// already have an account or a valid invite link; they never create accounts by themselves.
import { createCipheriv, createDecipheriv, createHash, createPublicKey, hkdfSync, randomBytes, timingSafeEqual, verify } from "node:crypto";
import { escapeHtml, page } from "./auth.js";

const now = () => Math.floor(Date.now() / 1000);
const random = () => randomBytes(32).toString("base64url");
const bytes = (value) => Buffer.from(String(value || ""), "base64url");
const sha256 = (value) => createHash("sha256").update(value).digest();
const GUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;

const PROVIDERS = {
  google: {
    name: "Google",
    authorize: () => "https://accounts.google.com/o/oauth2/v2/auth",
    token: () => "https://oauth2.googleapis.com/token",
    issuers: () => ["https://accounts.google.com", "accounts.google.com"],
    // Google vouches for an address only if it is Gmail or a managed (Workspace) account.
    who: (claims) => ({ subject: claims.sub, label: claims.email, email: claims.email_verified === true && (claims.hd || /@(gmail|googlemail)\.com$/i.test(claims.email)) ? claims.email : "" }),
  },
  microsoft: {
    name: "Microsoft",
    authorize: (config) => `https://login.microsoftonline.com/${config.tenantId}/oauth2/v2.0/authorize`,
    token: (config) => `https://login.microsoftonline.com/${config.tenantId}/oauth2/v2.0/token`,
    issuers: (config) => [`https://login.microsoftonline.com/${config.tenantId}/v2.0`],
    // One organization only. The name is used for the first match; after that the permanent id is.
    who: (claims, config) => (claims.tid === config.tenantId && claims.oid ? { subject: `${claims.tid}:${claims.oid}`, label: claims.preferred_username, email: claims.preferred_username } : {}),
  },
};

export function installSignIn(app, { auth, audit, route, limit, Problem, signIn, session, me, acceptLink, openLink }) {
  const db = auth.db, base = auth.config.publicBase, origin = new URL(base).origin, rpId = new URL(base).hostname;
  db.exec(`CREATE TABLE IF NOT EXISTS setup_passkeys (id TEXT PRIMARY KEY, user_id TEXT NOT NULL, name TEXT NOT NULL, public_key TEXT NOT NULL,
      alg INTEGER NOT NULL, counter INTEGER NOT NULL, created_at INTEGER NOT NULL, last_used_at INTEGER);
    CREATE TABLE IF NOT EXISTS setup_identities (provider TEXT NOT NULL, subject TEXT NOT NULL, user_id TEXT NOT NULL, label TEXT NOT NULL, created_at INTEGER NOT NULL, PRIMARY KEY (provider, subject));
    CREATE TABLE IF NOT EXISTS setup_sso (provider TEXT PRIMARY KEY, config TEXT NOT NULL)`);

  // Short-lived, single-use secrets for a sign-in that is under way.
  const pending = new Map();
  function remember(value, seconds) {
    for (const [key, item] of pending) if (item.until < now()) pending.delete(key);
    if (pending.size > 5000) throw new Problem(429, "The server is busy. Try again in a few minutes.");
    const key = random();
    pending.set(key, { ...value, until: now() + seconds });
    return key;
  }
  function take(key) {
    const item = pending.get(String(key));
    pending.delete(String(key));
    return item && item.until >= now() ? item : null;
  }

  // Google and Microsoft settings, encrypted with a key made from SESSION_SECRET.
  const secret = Buffer.from(hkdfSync("sha256", auth.config.sessionSecret, "", "vodia-setup-sso", 32));
  function saveConfig(provider, config) {
    const iv = randomBytes(12), cipher = createCipheriv("aes-256-gcm", secret, iv);
    const data = Buffer.concat([cipher.update(JSON.stringify(config), "utf8"), cipher.final()]);
    db.prepare("INSERT INTO setup_sso (provider,config) VALUES (?,?) ON CONFLICT(provider) DO UPDATE SET config=excluded.config")
      .run(provider, Buffer.concat([iv, cipher.getAuthTag(), data]).toString("base64"));
  }
  function readConfig(provider) {
    const row = db.prepare("SELECT config FROM setup_sso WHERE provider=?").get(provider);
    if (!row) return null;
    try {
      const raw = Buffer.from(row.config, "base64"), cipher = createDecipheriv("aes-256-gcm", secret, raw.subarray(0, 12));
      cipher.setAuthTag(raw.subarray(12, 28));
      return JSON.parse(Buffer.concat([cipher.update(raw.subarray(28)), cipher.final()]).toString("utf8"));
    } catch { return null; }
  }
  const callback = (provider) => `${base}/sso/${provider}/callback`;
  const options = () => ({ google: Boolean(readConfig("google")), microsoft: Boolean(readConfig("microsoft")) });
  const own = (id) => ({
    passkeys: db.prepare("SELECT id,name FROM setup_passkeys WHERE user_id=? ORDER BY created_at").all(id),
    accounts: Object.fromEntries(db.prepare("SELECT provider,label FROM setup_identities WHERE user_id=?").all(id).map((row) => [row.provider, row.label])),
    options: options(),
  });
  const settings = () => Object.fromEntries(Object.keys(PROVIDERS).map((provider) => {
    const config = readConfig(provider);
    return [provider, { on: Boolean(config), clientId: config?.clientId || "", tenantId: config?.tenantId || "", callback: callback(provider) }];
  }));
  function activeUser(id) {
    const user = auth.getUser(id);
    if (user?.status !== "active") throw new Problem(403, "This account is turned off. Ask your administrator.");
    return user;
  }
  function signedIn(user, method) {
    db.prepare("UPDATE users SET last_login_at=? WHERE id=?").run(now(), user.id);
    audit("setup_signed_in", { actor: `user:${user.id}`, method });
  }

  // --- Passkeys (WebAuthn), including Windows Hello, Touch ID and phones ---
  const ALGS = { "-7": (key) => key.asymmetricKeyType === "ec" && key.asymmetricKeyDetails.namedCurve === "prime256v1", "-8": (key) => key.asymmetricKeyType === "ed25519", "-257": (key) => key.asymmetricKeyType === "rsa" };
  const bad = () => new Problem(400, "That passkey did not work. Try again.");
  function checkPasskey(body, type, kind) {
    const raw = bytes(body?.clientData), data = bytes(body?.authData);
    let client;
    try { client = JSON.parse(raw.toString("utf8")); } catch { throw bad(); }
    const started = take(client?.challenge);
    // Flags: 1 = the person was present, 4 = verified by fingerprint, face or PIN.
    if (!started || started.kind !== kind || client.type !== type || client.origin !== origin || client.crossOrigin === true
      || data.length < 37 || !timingSafeEqual(data.subarray(0, 32), sha256(rpId)) || (data[32] & 5) !== 5) throw bad();
    return { started, raw, data, counter: data.readUInt32BE(33) };
  }
  route("post", "/passkeys/options", "user", (_req, _res, who) => {
    const keys = own(who.user.id).passkeys;
    if (keys.length >= 10) throw new Problem(409, "You already have 10 passkeys. Remove one first.");
    return { challenge: remember({ kind: "add", userId: who.user.id }, 300), rpId, userId: Buffer.from(who.user.id).toString("base64url"), email: who.user.email, name: who.user.display_name, exclude: keys.map((key) => key.id) };
  });
  route("post", "/passkeys", "user", (req, _res, who) => {
    const { started, data, counter } = checkPasskey(req.body, "webauthn.create", "add");
    const id = bytes(req.body?.id), alg = Number(req.body?.alg);
    if (started.userId !== who.user.id || !(data[32] & 64) || !id.length || data.length < 55 + id.length || data.readUInt16BE(53) !== id.length || !data.subarray(55, 55 + id.length).equals(id)) throw bad();
    let key;
    try { key = createPublicKey({ key: bytes(req.body?.publicKey), format: "der", type: "spki" }); } catch { throw bad(); }
    if (!ALGS[alg]?.(key)) throw bad();
    const name = String(req.body?.name || "").trim().slice(0, 60) || "Passkey";
    if (db.prepare("SELECT 1 FROM setup_passkeys WHERE id=?").get(id.toString("base64url"))) throw new Problem(409, "This passkey is already added.");
    db.prepare("INSERT INTO setup_passkeys (id,user_id,name,public_key,alg,counter,created_at) VALUES (?,?,?,?,?,?,?)")
      .run(id.toString("base64url"), who.user.id, name, key.export({ format: "der", type: "spki" }).toString("base64"), alg, counter, now());
    audit("setup_passkey_added", { actor: `user:${who.user.id}`, name });
    return { ok: true };
  });
  route("post", "/passkeys/remove", "user", (req, _res, who) => {
    db.prepare("DELETE FROM setup_passkeys WHERE id=? AND user_id=?").run(String(req.body?.id || ""), who.user.id);
    audit("setup_passkey_removed", { actor: `user:${who.user.id}` });
    return { ok: true };
  });
  route("post", "/passkey-login/options", "open", (req) => {
    limit(req, "passkey", 60);
    return { challenge: remember({ kind: "login" }, 300), rpId };
  });
  route("post", "/passkey-login", "open", (req, res) => {
    limit(req, "passkey", 60);
    const { raw, data, counter } = checkPasskey(req.body, "webauthn.get", "login");
    const row = db.prepare("SELECT * FROM setup_passkeys WHERE id=?").get(String(req.body?.id || ""));
    if (!row) throw new Problem(401, "This passkey is not linked to an account here. Sign in another way, then add it.");
    const key = createPublicKey({ key: Buffer.from(row.public_key, "base64"), format: "der", type: "spki" });
    let good = false;
    try { good = verify(row.alg === -8 ? null : "sha256", Buffer.concat([data, sha256(raw)]), key, bytes(req.body?.signature)); } catch { /* treated as a bad signature */ }
    if (!good || ((counter || row.counter) && counter <= row.counter)) throw bad();
    const user = activeUser(row.user_id);
    db.prepare("UPDATE setup_passkeys SET counter=?,last_used_at=? WHERE id=?").run(counter, now(), row.id);
    signedIn(user, "passkey");
    return me(user, signIn(req, res, user.id).csrf_token);
  });

  // --- Google and Microsoft (OpenID Connect with PKCE) ---
  function returnPath(value) {
    const text = String(value || "/setup");
    try {
      const url = new URL(text, base);
      if (text.startsWith("/") && url.origin === origin && (url.pathname === "/setup" || url.pathname === "/authorize")) return url.pathname + url.search;
    } catch { /* falls through */ }
    return "/setup";
  }
  const cookie = (value, age) => `vodia_sso=${value}; Path=/sso; Max-Age=${age}; HttpOnly; Secure; SameSite=Lax`;
  route("post", "/sso/start", "open", (req, res, who) => {
    limit(req, "sso", 60);
    const id = String(req.body?.provider || ""), provider = Object.hasOwn(PROVIDERS, id) && PROVIDERS[id], config = provider && readConfig(id);
    if (!config) throw new Problem(404, "This sign-in option is not set up.");
    if (req.body?.link && !who) throw new Problem(401, "Please sign in.");
    if (req.body?.token && openLink(req.body.token).kind !== "invite") throw new Problem(409, "This link is only for choosing a new password.");
    const verifier = random(), nonce = random(), browser = random();
    const state = remember({ kind: "sso", provider: id, verifier, nonce, browser, back: returnPath(req.body?.back), linkUser: req.body?.link ? who.user.id : null, token: req.body?.token || null }, 600);
    res.setHeader("Set-Cookie", cookie(browser, 600));
    return { url: `${provider.authorize(config)}?${new URLSearchParams({ client_id: config.clientId, response_type: "code", response_mode: "query", redirect_uri: callback(id), scope: "openid email profile", state, nonce, code_challenge: sha256(verifier).toString("base64url"), code_challenge_method: "S256", prompt: "select_account" })}` };
  });
  async function finish(req, res, started, id) {
    const provider = PROVIDERS[id], config = readConfig(id);
    if (req.query.error || !req.query.code) throw new Problem(400, `${provider.name} sign-in was cancelled or not allowed.`);
    if (!config) throw new Problem(404, "This sign-in option is not set up.");
    let reply, data;
    try {
      reply = await fetch(provider.token(config), { method: "POST", headers: { "content-type": "application/x-www-form-urlencoded" }, redirect: "error", signal: AbortSignal.timeout(10000),
        body: new URLSearchParams({ grant_type: "authorization_code", code: String(req.query.code), redirect_uri: callback(id), client_id: config.clientId, client_secret: config.clientSecret, code_verifier: started.verifier }) });
      data = await reply.json();
    } catch { throw new Problem(502, `We could not reach ${provider.name}. Try again.`); }
    if (!reply.ok || !data.id_token) {
      console.error(`[vodia-mcp] ${id} sign-in refused:`, String(data.error || reply.status).slice(0, 80));
      throw new Problem(502, data.error === "invalid_client" ? `${provider.name} refused the client ID or secret. An administrator needs to check them on the setup page.` : `${provider.name} refused this sign-in. Try again.`);
    }
    // The token came straight from the provider over TLS, so its claims are checked rather than its signature.
    let claims;
    try { claims = JSON.parse(Buffer.from(data.id_token.split(".")[1], "base64url").toString("utf8")); } catch { claims = {}; }
    if (!provider.issuers(config).includes(claims.iss) || claims.aud !== config.clientId || !(claims.exp > now() - 60) || claims.nonce !== started.nonce) throw new Problem(400, `The answer from ${provider.name} was not valid. Try again.`);
    const { subject, label, email } = provider.who(claims, config);
    if (!subject || !label) throw new Problem(403, `This ${provider.name} account cannot be used here.`);
    const link = (userId) => {
      db.prepare("DELETE FROM setup_identities WHERE provider=? AND user_id=?").run(id, userId);
      db.prepare("INSERT INTO setup_identities (provider,subject,user_id,label,created_at) VALUES (?,?,?,?,?)").run(id, subject, userId, label, now());
      audit("setup_account_linked", { actor: `user:${userId}`, provider: id });
    };
    const known = db.prepare("SELECT user_id FROM setup_identities WHERE provider=? AND subject=?").get(id, subject);
    if (started.linkUser) {
      if (session(req)?.user.id !== started.linkUser) throw new Problem(401, "You were signed out. Sign in and try again.");
      if (known && known.user_id !== started.linkUser) throw new Problem(409, `This ${provider.name} account already belongs to someone else here.`);
      link(started.linkUser);
      return "/setup";
    }
    let user;
    if (started.token) {
      if (known) throw new Problem(409, `This ${provider.name} account is already in use here. Go to the sign-in page instead.`);
      user = acceptLink(started.token, random());
      link(user.id);
    } else if (known) user = activeUser(known.user_id);
    else {
      const match = email && auth.listUsers().find((item) => item.email === email.toLowerCase());
      if (!match) throw new Problem(403, `No account here matches ${label}. Sign in with your password first, then connect ${provider.name} on the setup page. New here? Ask for an invite link.`);
      user = activeUser(match.id);
      if (db.prepare("SELECT 1 FROM setup_identities WHERE provider=? AND user_id=?").get(id, user.id)) throw new Problem(403, `Your account is connected to a different ${provider.name} account.`);
      link(user.id);
    }
    signedIn(user, id);
    signIn(req, res, user.id);
    return started.back;
  }
  app.get("/sso/:provider/callback", async (req, res) => {
    res.setHeader("Cache-Control", "no-store");
    res.setHeader("Referrer-Policy", "no-referrer");
    const id = String(req.params.provider), started = take(req.query.state);
    const browser = /(?:^|;\s*)vodia_sso=([\w-]+)/.exec(req.headers.cookie || "")?.[1];
    let back = "/setup", error;
    try {
      if (!started || started.kind !== "sso" || started.provider !== id || started.browser !== browser) throw new Problem(400, "This sign-in took too long or was opened twice. Try again.");
      back = started.back;
      const next = await finish(req, res, started, id);
      res.append("Set-Cookie", cookie("", 0));
      return res.redirect(302, next);
    } catch (caught) { error = caught; }
    if (!(error instanceof Problem)) console.error("[vodia-mcp] sign-in failed:", error?.message || error);
    res.status(error.status || 500).type("html").send(page("Sign-in problem", `<h1>We couldn't sign you in</h1><p>${escapeHtml(error instanceof Problem ? error.message : "Something went wrong. Try again.")}</p><p><a class="button" href="${escapeHtml(back)}">Go back</a></p>`));
  });
  route("post", "/accounts/remove", "user", (req, _res, who) => {
    db.prepare("DELETE FROM setup_identities WHERE provider=? AND user_id=?").run(String(req.body?.provider || ""), who.user.id);
    return { ok: true };
  });
  route("post", "/sso/settings", "admin", (req, _res, who) => {
    const id = String(req.body?.provider || "");
    if (!Object.hasOwn(PROVIDERS, id)) throw new Problem(404, "Unknown sign-in option.");
    if (req.body?.off) db.prepare("DELETE FROM setup_sso WHERE provider=?").run(id);
    else {
      const clientId = String(req.body?.clientId || "").trim(), tenantId = String(req.body?.tenantId || "").trim().toLowerCase(), old = readConfig(id);
      const clientSecret = String(req.body?.clientSecret || "").trim() || (old?.clientId === clientId ? old.clientSecret : "");
      if (id === "google" && !/^[\w-]+\.apps\.googleusercontent\.com$/.test(clientId)) throw new Problem(422, "The client ID should end in .apps.googleusercontent.com");
      if (id === "microsoft" && (!GUID.test(clientId) || !GUID.test(tenantId))) throw new Problem(422, "Copy the Application (client) ID and the Directory (tenant) ID from the Overview page.");
      if (!clientSecret) throw new Problem(422, "Enter the client secret.");
      if (id === "microsoft" && GUID.test(clientSecret)) throw new Problem(422, "That is the Secret ID. Copy the secret's Value instead.");
      saveConfig(id, { clientId, clientSecret, ...(id === "microsoft" ? { tenantId } : {}) });
    }
    audit("setup_sso_changed", { actor: `user:${who.user.id}`, provider: id, on: !req.body?.off });
    return { ok: true };
  });

  // Extra buttons on the page where Claude asks people to sign in.
  auth.signInOptions = (back) => {
    const on = options(), button = (id, text, hidden) => `<button type="button" class="other" data-signin="${id}"${hidden ? " hidden" : ""}>${text}</button>`;
    return `<div id="signin" data-back="${escapeHtml(back)}"><p class="error" id="signin-error" role="alert" hidden></p>${button("passkey", "Sign in with a passkey", true)}${on.google ? button("google", "Continue with Google") : ""}${on.microsoft ? button("microsoft", "Continue with Microsoft") : ""}</div><script src="/setup-assets/signin.js"></script>`;
  };
  return { own, settings, options };
}
FILE2
cat > "$TMP/setup/index.html" <<'FILE3'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Vodia MCP</title>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&display=swap">
<link rel="stylesheet" href="/setup-assets/styles.css">
</head>
<body>
<header><strong>Vodia MCP</strong><div id="top"></div></header>
<main id="main"><p class="muted">Loading&hellip;</p></main>
<noscript>This page needs JavaScript.</noscript>
<script src="/setup-assets/signin.js"></script>
<script src="/setup-assets/app.js"></script>
</body>
</html>
FILE3
cat > "$TMP/setup/styles.css" <<'FILE4'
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
.or{display:flex;align-items:center;gap:14px;color:#a9b6c9;font-size:15px}.or::before,.or::after{content:"";flex:1;height:1px;background:#2c394d}
button.wide,.door form button.main{width:100%}details summary{cursor:pointer;font-weight:600;min-height:44px;display:flex;align-items:center;gap:12px}details summary::before{content:"+";font-size:20px;width:14px}details[open] summary::before{content:"-"}
details+details{border-top:1px solid #2c394d}details .stack{padding:8px 0 24px}details ol{margin:0;padding-left:22px;color:#a9b6c9;font-size:15px}details li{margin-bottom:6px}.on{color:#4ade9a;font-weight:600;font-size:15px}
@media(max-width:600px){header{padding:16px 20px}main{padding:28px 20px 56px}h1{font-size:28px}.card{padding:20px}}
FILE4
cat > "$TMP/setup/app.js" <<'FILE5'
const main = document.getElementById("main"), top_ = document.getElementById("top");
let csrf = "";

function h(tag, props = {}, ...kids) {
  const el = document.createElement(tag);
  for (const [key, value] of Object.entries(props)) {
    if (key.startsWith("on")) el.addEventListener(key.slice(2), value);
    else if (key in el && key !== "list") el[key] = value;
    else el.setAttribute(key, value);
  }
  el.append(...kids.flat().filter((kid) => kid != null && kid !== false));
  return el;
}
async function api(path, body) {
  let reply;
  try {
    reply = await fetch("/setup-api" + path, body === undefined ? { headers: { accept: "application/json" } }
      : { method: "POST", headers: { "content-type": "application/json", "x-setup-csrf": csrf }, body: JSON.stringify(body) });
  } catch { throw Object.assign(new Error("The server did not answer. Wait a few seconds, then try again."), { status: 0 }); }
  const data = await reply.json().catch(() => ({}));
  if (!reply.ok) throw Object.assign(new Error(data.error || "The server is restarting. Wait a few seconds, then try again."), { status: reply.status, reason: data.reason });
  if (data.csrf) csrf = data.csrf;
  return data;
}
const show = (narrow, ...kids) => { main.className = narrow ? "narrow" : ""; document.body.className = narrow ? "door" : ""; main.replaceChildren(...kids.flat().filter(Boolean)); };
const title = (text, lead) => [h("h1", {}, text), h("p", { className: "lead" }, lead)];
const note = (kind, ...kids) => h("div", { className: "msg " + kind, role: kind === "bad" ? "alert" : "status" }, ...kids);
let ids = 0;
function field(label, props, hint) {
  const id = "f" + ++ids, input = h("input", { id, ...props });
  return { input, box: h("div", { className: "grow" }, h("label", { htmlFor: id }, label), input, hint && h("div", { className: "hint" }, hint)) };
}
// Runs an action from a form or button, shows its error in place, and blocks double clicks.
async function run(button, spot, busy, work) {
  const before = button.textContent;
  button.disabled = true; button.textContent = busy; spot.replaceChildren();
  try { await work(); } catch (error) {
    if (error.status === 401 && csrf && error.message === "Please sign in.") return start();
    spot.replaceChildren(note("bad", error.message), ...(error.reason === "refused" ? [apiHelp()] : []));
  }
  button.disabled = false; button.textContent = before;
}
function form(fields, label, busy, work, extra) {
  const button = h("button", { className: "main", type: "submit" }, label), spot = h("div", { className: "stack" });
  return h("form", { onsubmit: (event) => { event.preventDefault(); run(button, spot, busy, work); } }, ...fields, spot, h("div", { className: "row" }, button, extra));
}
const apiHelp = () => note("note", h("b", {}, "Check these on the PBX: "), "the username and password, including capital letters. ",
  h("b", {}, "API access"), " must be Enabled for this administrator, under Settings, Security. If the account only allows listed addresses, add this server's address too.");
function copyBox(value, label, button) {
  const input = h("input", { readOnly: true, value, "aria-label": label }), copy = h("button", { type: "button" }, button);
  copy.addEventListener("click", async () => {
    input.select();
    try { await navigator.clipboard.writeText(value); } catch { document.execCommand("copy"); }
    copy.textContent = "Copied"; setTimeout(() => { copy.textContent = button; }, 2000);
  });
  return h("div", { className: "row" }, h("div", { className: "grow" }, input), copy);
}
function signedIn(who) {
  top_.replaceChildren(h("span", { className: "muted" }, who.email), h("button", { className: "link", type: "button", onclick: async () => { try { await api("/logout", {}); } catch {} csrf = ""; start(); } }, "Sign out"));
}
function section(badge, kind, name, text, right, ...body) {
  return h("section", { className: "card" }, h("div", { className: "head" }, h("div", { className: "badge " + kind, "aria-hidden": "true" }, badge),
    h("div", { className: "text" }, h("h2", {}, name), h("p", { className: "muted" }, text)), right), ...body);
}
const claudeSteps = (who) => h("ol", { className: "steps" }, [
  ["Copy this address", copyBox(who.connectorUrl, "Connector address", "Copy address")],
  ["Paste it in Claude", h("p", { className: "muted" }, "Go to Customize, then Connectors. Add a custom connector and paste the address.")],
  ["Approve", h("p", { className: "muted" }, `Click Connect, then approve. If it asks you to sign in, do it the same way as here, as ${who.email}.`)],
].map(([name, body], index) => h("li", {}, h("div", { className: "badge", "aria-hidden": "true" }, String(index + 1)), h("div", {}, h("h2", {}, name), body))));

// Passkey, Google and Microsoft buttons under a sign-in or join form.
function otherWays(options, more, passkey) {
  const spot = h("div", { className: "stack" });
  const way = (label, work) => { const button = h("button", { type: "button", className: "wide" }, label); button.addEventListener("click", () => run(button, spot, label, work)); return button; };
  const ways = [passkey && VodiaSignIn.supported && way("Sign in with a passkey", async () => { csrf = (await VodiaSignIn.passkey()).csrf; await start(); }),
    options.google && way("Continue with Google", () => VodiaSignIn.go("google", more)), options.microsoft && way("Continue with Microsoft", () => VodiaSignIn.go("microsoft", more))].filter(Boolean);
  return ways.length ? h("div", { className: "stack" }, h("div", { className: "or" }, "or"), spot, ...ways) : null;
}
async function signInPage() {
  top_.replaceChildren();
  const options = await api("/options").catch(() => ({}));
  const email = field("Email", { type: "email", autocomplete: "username", required: true }), password = field("Password", { type: "password", autocomplete: "current-password", required: true });
  show(true, title("Sign in", "Use your Vodia MCP email and password."), h("div", { className: "card" },
    form([email.box, password.box], "Sign in", "Signing in\u2026", async () => { await api("/login", { email: email.input.value, password: password.input.value }); await start(); }), otherWays(options, {}, true)),
    h("p", { className: "muted" }, "Forgot your password? Ask the person who invited you for a new password link."));
  email.input.focus();
}
function personPage(who) {
  signedIn(who);
  show(false, title(who.claude ? "You\u2019re connected" : "Add Vodia to Claude", who.claude ? "Open a new chat in Claude and ask about your phone system." : "You only do this once."),
    h("div", { className: "card" }, claudeSteps(who)),
    h("div", { className: "card stack" }, h("h2", {}, "Then try asking"), ...["Which phones are offline right now?", "List my extensions.", "Show me today\u2019s missed calls."].map((line) => h("p", {}, line)),
      h("p", { className: "muted" }, "Your account can look things up. To make changes, ask your administrator.")), mySignIn(who));
}
// Each person's own passkeys and connected accounts.
function mySignIn(who) {
  const { passkeys, accounts, options } = who.signIn, spot = h("div", { className: "stack" });
  const act = (label, work, kind = "link") => { const button = h("button", { type: "button", className: kind }, label); button.addEventListener("click", () => run(button, spot, label, work)); return button; };
  const row = (name, state, button) => h("li", {}, h("span", { className: "who" }, name), h("span", { className: "role" }, state), button);
  const agent = navigator.userAgent, device = /iPhone|iPad/.test(agent) ? "iPhone or iPad" : /Android/.test(agent) ? "Android" : /Windows/.test(agent) ? "Windows" : /Mac/.test(agent) ? "Mac" : "This device";
  const list = [...passkeys.map((key) => row(key.name, "Passkey", act("Remove", async () => { await api("/passkeys/remove", { id: key.id }); await start(); }))),
    ...[["google", "Google"], ["microsoft", "Microsoft"]].filter(([id]) => options[id] || accounts[id]).map(([id, name]) => row(accounts[id] || name, accounts[id] ? name : "Not connected",
      accounts[id] ? act("Disconnect", async () => { await api("/accounts/remove", { provider: id }); await start(); }) : act(`Connect ${name}`, () => VodiaSignIn.go(id, { link: true }))))];
  return section(passkeys.length ? "\u2713" : "+", passkeys.length ? "ok" : "", "Your sign-in", "A passkey lets you sign in with your fingerprint, face or PIN. Windows Hello and Touch ID work too.",
    VodiaSignIn.supported ? act("Add a passkey", async () => { await VodiaSignIn.addPasskey(device, csrf); await start(); }, "") : null,
    h("div", { className: "stack" }, spot, list.length ? h("ul", { className: "people" }, list) : null));
}
// Administrators turn on Google and Microsoft for everyone here.
function teamSignIn(sso) {
  const provider = (id, name, steps) => {
    const now = sso[id], clientId = field("Client ID", { value: now.clientId, autocomplete: "off", required: true }), secret = field("Client secret", { type: "password", autocomplete: "new-password", required: !now.on, placeholder: now.on ? "Leave blank to keep the current one" : "" });
    const tenant = id === "microsoft" && field("Directory (tenant) ID", { value: now.tenantId, autocomplete: "off", required: true });
    const save = async () => { await api("/sso/settings", { provider: id, clientId: clientId.input.value, clientSecret: secret.input.value, tenantId: tenant ? tenant.input.value : "" }); await start(); };
    const off = now.on && h("button", { type: "button", onclick: async () => { await api("/sso/settings", { provider: id, off: true }); await start(); } }, "Turn off");
    return h("details", {}, h("summary", {}, name, now.on && h("span", { className: "on" }, "On")), h("div", { className: "stack" }, h("ol", {}, steps.map((step) => h("li", {}, step))),
      copyBox(now.callback, `${name} redirect address`, "Copy address"), form([tenant && tenant.box, clientId.box, secret.box].filter(Boolean), now.on ? "Save" : `Turn on ${name}`, "Saving\u2026", save, off)));
  };
  return section("+", "", "Google and Microsoft sign-in", "Optional. Only people you have invited can use them.", null, h("div", {},
    provider("google", "Google", ["In Google Cloud Console, open Google Auth Platform, then Clients, and click Create client.", "Choose Web application. Under Authorized redirect URIs, add the address below.", "Create it, then copy the client ID and client secret here."]),
    provider("microsoft", "Microsoft", ["In the Microsoft Entra admin center, open App registrations and click New registration.", "Choose your own organization only (single tenant). For the redirect URI, choose Web and paste the address below.", "On Overview, copy the tenant ID and client ID here.", "Under Certificates & secrets, add a client secret and copy its Value, not its ID."])));
}
function pbxForm(pbx, cancel) {
  const address = field("PBX address", { type: "url", value: pbx.address || "", placeholder: "https://pbx.example.com", required: true }, "What you type in your browser to open the PBX.");
  const username = field("Administrator username", { value: pbx.username || "", autocomplete: "off", required: true }), password = field("Password", { type: "password", autocomplete: "new-password", required: true });
  return form([address.box, h("div", { className: "row" }, username.box, password.box)], "Test and connect", "Testing\u2026", async () => {
    await api("/pbx", { address: address.input.value, username: username.input.value, password: password.input.value });
    await waitForPbx();
  }, cancel);
}
// The server restarts itself after a new login is saved.
async function waitForPbx() {
  show(false, title("Connecting\u2026", "The PBX accepted the login. The server is restarting, which takes a few seconds."));
  for (let i = 0; i < 30; i++) {
    await new Promise((done) => setTimeout(done, 1500));
    try { const state = await api("/state"); if (!state.pbx.restarting) return setupPage(state); } catch (error) { if (error.status === 401) return start(); }
  }
  show(false, title("This is taking too long", "The login was saved, but the server has not restarted. Restart the vodia-mcp service, then refresh this page."));
}
function peopleList(state, refresh, showLink) {
  const spot = h("div", { className: "stack" });
  const act = (label, path, body, after) => { const button = h("button", { className: "link", type: "button" }, label); button.addEventListener("click", () => run(button, spot, label, async () => { const result = await api(path, body); await (after ? after(result) : refresh()); })); return button; };
  const rows = state.people.map((person) => {
    const path = `/people/${person.id}`, off = person.status !== "active";
    const role = person.you || person.role === "approver" || off ? h("span", { className: "role" }, off ? "Turned off" : person.role === "admin" ? "Make changes" : person.role === "approver" ? "Approver" : "Look things up")
      : h("select", { "aria-label": `What ${person.email} can do`, onchange: async (event) => { try { await api(`${path}/access`, { access: event.target.value }); await refresh(); } catch (error) { event.target.value = person.role; spot.replaceChildren(note("bad", error.message)); } } },
        h("option", { value: "viewer", selected: person.role === "viewer" }, "Look things up"), h("option", { value: "admin", selected: person.role === "admin" }, "Make changes"));
    return h("li", {}, h("span", { className: "who" }, person.email + (person.you ? " (you)" : "")), role,
      !off && act("New password link", `${path}/password-link`, {}, showLink), !person.you && act(off ? "Turn on" : "Turn off", `${path}/access`, { access: off ? "on" : "off" }));
  });
  const invites = state.invites.map((invite) => h("li", {}, h("span", { className: "who" }, invite.email), h("span", { className: "role" }, "Invited"), act("Cancel invite", `/invites/${invite.id}/cancel`, {})));
  return h("div", { className: "stack" }, spot, h("ul", { className: "people" }, rows, invites));
}
function setupPage(state, link) {
  signedIn(state);
  const { pbx } = state, ready = pbx.ok, refresh = async () => setupPage(await api("/state"));
  const showLink = async (result) => setupPage(await api("/state"), result);
  let pbxCard;
  if (ready) {
    const host = pbx.address.replace("https://", "");
    const change = h("button", { type: "button", onclick: () => pbxCard.replaceWith(pbxCard = section("1", "now", "Your PBX", "We test the new login before saving it.", null, pbxForm(pbx, h("button", { type: "button", onclick: refresh }, "Cancel")))) }, "Change login");
    pbxCard = section("\u2713", "ok", "Your PBX", `${host} accepted the login.`, change);
  } else pbxCard = section(pbx.reason ? "!" : "1", pbx.reason ? "bad" : "now", "Your PBX", pbx.message || "Use your system administrator login.", null, pbx.reason === "refused" && h("div", { className: "stack" }, apiHelp()), pbxForm(pbx));
  const email = field("Email", { type: "email", required: true, placeholder: "name@company.com" }), roleId = "r" + ++ids;
  const role = h("select", { id: roleId }, h("option", { value: "viewer" }, "Look things up"), h("option", { value: "admin" }, "Make changes"));
  const people = [note("note", h("b", {}, "Invite your own team only. "), "Everyone here can see every tenant on this PBX."),
    link && note("good", h("p", {}, `Send this link to ${link.email}. It works once, for ${link.days} days, and is only shown now.`)), link && copyBox(link.link, "Link to send", "Copy link"),
    form([h("div", { className: "row" }, email.box, h("div", {}, h("label", { htmlFor: roleId }, "They can"), role))], "Create invite link", "Creating\u2026", async () => showLink(await api("/invites", { email: email.input.value, role: role.value }))),
    peopleList(state, refresh, showLink)];
  show(false, title(ready ? (state.claude ? "Everything is connected" : "Your PBX is connected") : "Set up Vodia MCP", ready ? "Come back here to change the PBX login or add people." : "Three parts, all on this page. Start with your PBX."), pbxCard,
    ready ? section(state.claude ? "\u2713" : "2", state.claude ? "ok" : "now", "Claude", state.claude ? `Connected as ${state.email}. Everyone uses this same address.` : "Add this address in Claude. Everyone uses the same one.", null, h("div", { className: "stack" }, state.claude ? copyBox(state.connectorUrl, "Connector address", "Copy address") : claudeSteps(state)))
      : section("2", "", "Claude", "Copy one address into Claude. Opens when the PBX is connected."),
    ready ? section("3", "", "People", "Each person gets a link and chooses their own password.", null, h("div", { className: "stack" }, people)) : section("3", "", "People", "Invite your team. Opens when the PBX is connected."),
    mySignIn(state), teamSignIn(state.sso),
    h("p", { className: "muted" }, h("a", { href: "/admin-connections/" }, "AWS, Microsoft 365 and Cloudflare settings")));
}
async function joinPage(token) {
  top_.replaceChildren();
  let invite;
  try { invite = await api("/join/check", { token }); } catch (error) { return show(true, title("This link doesn\u2019t work", error.message), h("a", { className: "button", href: "/setup" }, "Go to sign in")); }
  const options = await api("/options").catch(() => ({}));
  const join = invite.kind === "invite", password = field(join ? "Choose a password" : "New password", { type: "password", autocomplete: "new-password", minLength: 12, required: true }, "At least 12 characters.");
  show(true, title(join ? "Join Vodia MCP" : "Choose a new password", join ? `${invite.from} invited you to use your phone system through Claude.` : "You will need to reconnect Claude afterwards."),
    h("div", { className: "card" }, form([h("div", {}, h("div", { className: "muted" }, "Your email"), h("div", {}, invite.email)), password.box], join ? "Create my account" : "Save password", "Saving\u2026", async () => {
      await api("/join/accept", { token, password: password.input.value });
      history.replaceState(null, "", "/setup"); await start();
    }), join && otherWays(options, { token }, false)));
  password.input.focus();
}
async function start() {
  const token = location.pathname.startsWith("/join") ? location.hash.slice(1) : "";
  if (token) return joinPage(token);
  try { const who = await api("/me"); if (who.admin) setupPage(await api("/state")); else personPage(who); }
  catch (error) { if (error.status === 401) signInPage(); else show(true, title("Something went wrong", error.message), h("button", { type: "button", onclick: start }, "Try again")); }
}
start();
FILE5
cat > "$TMP/setup/signin.js" <<'FILE6'
// Shared by the setup page and the page where Claude asks people to sign in.
window.VodiaSignIn = (() => {
  const toText = (buffer) => btoa(String.fromCharCode(...new Uint8Array(buffer))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  const toBytes = (text) => Uint8Array.from(atob(text.replace(/-/g, "+").replace(/_/g, "/")), (char) => char.charCodeAt(0));
  async function post(path, body, csrf = "") {
    let reply;
    try { reply = await fetch("/setup-api" + path, { method: "POST", headers: { "content-type": "application/json", "x-setup-csrf": csrf }, body: JSON.stringify(body) }); }
    catch { throw new Error("The server did not answer. Wait a few seconds, then try again."); }
    const data = await reply.json().catch(() => ({}));
    if (!reply.ok) throw new Error(data.error || "Something went wrong. Try again.");
    return data;
  }
  const supported = Boolean(window.PublicKeyCredential && navigator.credentials && window.AuthenticatorAttestationResponse?.prototype.getPublicKey);
  async function ask(work) {
    try { return await work(); } catch (error) {
      if (error.name === "InvalidStateError") throw new Error("This device already has a passkey for your account.");
      throw new Error("No passkey was used. Try again, or use another way.");
    }
  }
  async function passkey() {
    const start = await post("/passkey-login/options", {});
    const key = await ask(() => navigator.credentials.get({ publicKey: { challenge: toBytes(start.challenge), rpId: start.rpId, userVerification: "required", timeout: 120000 } }));
    return post("/passkey-login", { id: key.id, clientData: toText(key.response.clientDataJSON), authData: toText(key.response.authenticatorData), signature: toText(key.response.signature) });
  }
  async function addPasskey(name, csrf) {
    const start = await post("/passkeys/options", {}, csrf);
    const key = await ask(() => navigator.credentials.create({ publicKey: {
      challenge: toBytes(start.challenge), rp: { id: start.rpId, name: "Vodia MCP" }, user: { id: toBytes(start.userId), name: start.email, displayName: start.name },
      pubKeyCredParams: [-7, -8, -257].map((alg) => ({ type: "public-key", alg })), excludeCredentials: start.exclude.map((id) => ({ type: "public-key", id: toBytes(id) })),
      authenticatorSelection: { residentKey: "required", userVerification: "required" }, attestation: "none", timeout: 120000 } }));
    const { response } = key;
    return post("/passkeys", { id: key.id, name, clientData: toText(response.clientDataJSON), authData: toText(response.getAuthenticatorData()), publicKey: toText(response.getPublicKey()), alg: response.getPublicKeyAlgorithm() }, csrf);
  }
  async function go(provider, more = {}) { location.assign((await post("/sso/start", { provider, ...more })).url); }

  const box = document.getElementById("signin");
  if (box) {
    const problem = document.getElementById("signin-error");
    for (const button of box.querySelectorAll("[data-signin]")) {
      if (button.dataset.signin === "passkey") { if (!supported) continue; button.hidden = false; }
      button.addEventListener("click", async () => {
        button.disabled = true; problem.hidden = true;
        try { if (button.dataset.signin === "passkey") { await passkey(); location.assign(box.dataset.back); } else await go(button.dataset.signin, { back: box.dataset.back }); }
        catch (error) { problem.textContent = error.message; problem.hidden = false; button.disabled = false; }
      });
    }
  }
  return { supported, passkey, addPasskey, go };
})();
FILE6
cat > "$TMP/setup/background.svg" <<'FILE7'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1600 1000" preserveAspectRatio="xMidYMid slice" fill="none" stroke-linecap="round" stroke-linejoin="round">
<g stroke="#7f93b3" stroke-width="2" opacity=".2">
<rect x="1190" y="300" width="106" height="106" rx="26"/>
<rect x="1328" y="300" width="106" height="106" rx="26"/>
<rect x="1466" y="300" width="106" height="106" rx="26"/>
<rect x="1190" y="438" width="106" height="106" rx="26"/>
<rect x="1328" y="438" width="106" height="106" rx="26"/>
<rect x="1466" y="438" width="106" height="106" rx="26"/>
<rect x="1190" y="576" width="106" height="106" rx="26"/>
<rect x="1328" y="576" width="106" height="106" rx="26"/>
<rect x="1466" y="576" width="106" height="106" rx="26"/>
<rect x="1190" y="714" width="106" height="106" rx="26"/>
<rect x="1328" y="714" width="106" height="106" rx="26"/>
<rect x="1466" y="714" width="106" height="106" rx="26"/>
</g>
<g stroke="#7f93b3" stroke-width="3" opacity=".26">
<path transform="translate(1243 353)" d="M-7-12L2-19V19"/>
<path transform="translate(1381 353)" d="M-11-10A11 10 0 1 1 8-3L-11 19H12"/>
<path transform="translate(1519 353)" d="M-11-19H11L-1-4A11.5 11.5 0 1 1-12 12"/>
<path transform="translate(1243 491)" d="M6 19V-19L-13 8H13"/>
<path transform="translate(1381 491)" d="M10-19H-8L-10-2A12 11.5 0 1 1-11 13"/>
<path transform="translate(1519 491)" d="M8-19L-9 2M12 8A12 11.5 0 1 1-12 8A12 11.5 0 1 1 12 8"/>
<path transform="translate(1243 629)" d="M-12-19H12L-4 19"/>
<path transform="translate(1381 629)" d="M9-10A9 9 0 1 1-9-10A9 9 0 1 1 9-10M11 9A11 10 0 1 1-11 9A11 10 0 1 1 11 9"/>
<path transform="translate(1519 629)" d="M-8 19L9-2M12-8A12 11.5 0 1 1-12-8A12 11.5 0 1 1 12-8"/>
<path transform="translate(1243 767)" d="M0-12V12M-10-6L10 6M10-6L-10 6"/>
<path transform="translate(1381 767)" d="M12 0A12 19 0 1 1-12 0A12 19 0 1 1 12 0"/>
<path transform="translate(1519 767)" d="M-4-14L-8 14M8-14L4 14M-13-5H13M-13 5H13"/>
</g>
<g stroke="#7f93b3" stroke-width="2" opacity=".2">
<path d="M-10 500H90C190 500 170 190 270 190H330"/><circle cx="342" cy="190" r="12"/>
<path d="M-10 500H90C190 500 170 500 270 500H330"/><circle cx="342" cy="500" r="12"/>
<path d="M-10 500H90C190 500 170 660 270 660H330"/><circle cx="342" cy="660" r="12"/>
<path d="M-10 500H90C190 500 170 810 270 810H330"/><circle cx="342" cy="810" r="12"/>
</g><g stroke="#d71920" stroke-width="2.5" opacity=".75"><path d="M-10 500H90C190 500 170 340 270 340H330"/><circle cx="342" cy="340" r="12" fill="#d71920"/></g></svg>
FILE7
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
patch("auth.js", [
("escape", "\nfunction escapeHtml(value) {", "\nexport function escapeHtml(value) {"),
("page", "\nfunction page(title, body) {", "\nexport function page(title, body) {"),
("background", "body{margin:0;background:#0c111b;color:#eef2f7;font:16px system-ui,-apple-system,Segoe UI,sans-serif}", "body{margin:0;background:#0c1119 url(/setup-assets/background.svg) center/cover no-repeat fixed;color:#f3f6fa;font:16px/1.5 Inter,system-ui,-apple-system,Segoe UI,sans-serif}"),
("font", '<title>${escapeHtml(title)}</title><style>', '<title>${escapeHtml(title)}</title><link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter:wght@400;600;700&display=swap"><style>'),
("card", ".card{max-width:520px;", ".card{box-sizing:border-box;width:calc(100% - 32px);max-width:460px;"),
("buttons", ".secondary{background:#46536a;margin-left:8px}", ".secondary{background:#46536a;margin-left:8px}a{color:#f3f6fa}button{min-height:48px;font:600 16px Inter,system-ui,sans-serif}form button:only-of-type,.other{width:100%}.other,.button{box-sizing:border-box;border:1px solid #51627c;background:#151d2a;color:#f3f6fa}.other{margin-top:12px}.button{display:inline-block;padding:11px 22px;border-radius:8px;font-weight:600;text-decoration:none}#signin{margin-top:22px;padding-top:10px;border-top:1px solid #283347}"),
("fields", "function hiddenAuthorizationFields(client, params) {\n  const values = {", "function authorizationFields(client, params) {\n  return Object.entries({"),
("fields end", "    resource: params.resource?.href,\n  };\n  return Object.entries(values)\n    .filter(([, value]) => value !== undefined && value !== \"\")\n    .map(", "    resource: params.resource?.href,\n  }).filter(([, value]) => value !== undefined && value !== \"\");\n}\n\nfunction hiddenAuthorizationFields(client, params) {\n  return authorizationFields(client, params)\n    .map("),
("options", '<button type="submit">Sign in</button></form>`));', '<button type="submit">Sign in</button></form>${this.signInOptions?.(`/authorize?${new URLSearchParams(authorizationFields(client, { ...params, resource: new URL(resource) }))}`) || ""}`));'),
])
PY
for f in version.js auth.js setup-v1.js signin-v1.js setup/app.js setup/signin.js; do node --check "$TMP/$f" >/dev/null || fail "$f failed the syntax check"; done
echo PASS
if [[ "$MODE" == "--dry-run" ]]; then echo "DRY RUN PASSED. Nothing was changed. Run again with --apply to install."; exit 0; fi
echo "[3/5] Back up"
mkdir -p "$BACKUP/setup"; chmod 700 "$BACKUP"
for f in "${OLD[@]}"; do cp -a "$APP/$f" "$BACKUP/$f"; done
python3 - "$DB" "$BACKUP/auth.db" <<'PY'
import sqlite3, sys
a, b = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True), sqlite3.connect(sys.argv[2])
a.backup(b); b.close(); a.close()
PY
chmod 600 "$BACKUP/auth.db"
echo "PASS: $BACKUP"
echo "[4/5] Install and restart"
INSTALLED=1
for f in "${NEW[@]}" "${OLD[@]}"; do install -o root -g root -m 0644 "$TMP/$f" "$APP/$f"; done
systemctl restart vodia-mcp
echo PASS
echo "[5/5] Health check"
OK=0
for _ in {1..30}; do
  if curl -fsS "$URL/health" 2>/dev/null | grep -qF "\"$TO_VER\"" && curl -fsS "$URL/setup" 2>/dev/null | grep -q signin.js && curl -fsS "$URL/setup-assets/background.svg" >/dev/null 2>&1 \
    && [[ "$(curl -s -o /dev/null -w '%{http_code}' "$URL/setup-api/state")" == 401 ]]; then OK=1; break; fi
  sleep 1
done
(( OK )) || fail "the server did not come back healthy on v${TO_VER}"
INSTALLED=0
echo PASS
echo
echo "v${TO_VER} installed. Open /setup on your MCP domain to add a passkey or turn on Google and Microsoft."

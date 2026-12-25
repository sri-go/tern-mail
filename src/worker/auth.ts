import type { Context } from "hono";
import { deleteCookie, getCookie, setCookie } from "hono/cookie";
import { CALENDAR_SCOPES, calendarAllowed, saveGrantedScopes } from "./calendar";
import type { Db } from "./db";
import { FIRST_ACCOUNT, forAccount, getAccount, getSetting, setSetting } from "./db";
import { readAccountLink, saveAccount } from "./accounts";
import { seedDemo, seedSecondDemo } from "./demo";
import type { AppEnv } from "./env";
import { isDemo } from "./env";
import { GMAIL_SCOPES } from "./gmail";
import { noteOwnAddress } from "./readstatus";

const STATE_COOKIE = "tern_oauth_state";
const APP_COOKIE = "tern_app_challenge";
const LINK_COOKIE = "tern_account_link";
const SESSION_DAYS = 30;
const APP_CODE_MINUTES = 5;
/** Where a sign-in started from the iPhone app hands control back to it. */
export const APP_CALLBACK = "tern://signed-in";

export function randomToken(bytes = 32): string {
  const buf = crypto.getRandomValues(new Uint8Array(bytes));
  return [...buf].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export async function sha256(text: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function secureCookies(c: Context): boolean {
  return new URL(c.req.url).protocol === "https:";
}

/** Stores a new session and returns its token. Only the hash is kept. */
async function newSessionToken(db: Db, email: string): Promise<string> {
  const token = randomToken();
  const expires = Date.now() + SESSION_DAYS * 86_400_000;
  await db.prepare("INSERT INTO sessions (token_hash, email, expires_at) VALUES (?, ?, ?)").bind(await sha256(token), email, expires).run();
  return token;
}

/** The Mac or iPhone app's bearer token. Agent tokens never count. */
function sessionToken(c: Context<AppEnv>): string | undefined {
  return c.req.header("authorization")?.match(/^Bearer\s+([0-9a-f]{64})$/i)?.[1];
}

/** Sessions this isolate checked in the last minute, by token hash, so a page of email images
 * (each one a request) doesn't look the session up once per image. Signing out here clears it;
 * another isolate may honor a signed-out token for up to a minute. */
const SESSION_CACHE_MS = 60_000;
const checkedSessions = new Map<string, { email: string; expiresAt: number; checkedAt: number; ip?: string }>();

export async function sessionEmail(c: Context<AppEnv>, db: Db): Promise<string | null> {
  const token = sessionToken(c);
  if (!token) return null;
  const hash = await sha256(token);
  const now = Date.now();
  const ip = c.req.header("cf-connecting-ip");
  const cached = checkedSessions.get(hash);
  // A changed address checks again, so the new one is noted before your own mail loads from it.
  if (cached && cached.ip === ip && now - cached.checkedAt < SESSION_CACHE_MS) return cached.expiresAt < now ? null : cached.email;
  const row = await db
    .prepare("SELECT email, expires_at FROM sessions WHERE token_hash = ?")
    .bind(hash)
    .first<{ email: string; expires_at: number }>();
  if (!row || row.expires_at < now) {
    checkedSessions.delete(hash);
    return null;
  }
  if (checkedSessions.size >= 100) checkedSessions.clear();
  checkedSessions.set(hash, { email: row.email, expiresAt: row.expires_at, checkedAt: now, ip });
  c.executionCtx.waitUntil(noteOwnAddress(db, ip, now).catch((err) => console.error("noting the app's address failed", err)));
  return row.email;
}

export async function endSession(c: Context<AppEnv>, db: Db) {
  const token = sessionToken(c);
  if (!token) return;
  const hash = await sha256(token);
  checkedSessions.delete(hash);
  await db.prepare("DELETE FROM sessions WHERE token_hash = ?").bind(hash).run();
}

/** Where a sign-in started in a browser ends: Gmail is connected, and the apps sign in on their own. */
function connectedPage(c: Context<AppEnv>, email: string) {
  return c.html(
    `<!doctype html><meta name="viewport" content="width=device-width"><title>Tern</title>` +
      `<body style="font:16px -apple-system,system-ui,sans-serif;max-width:32rem;margin:15vh auto;padding:0 1.5rem">` +
      `<h1>Tern is connected</h1><p>${escapeHtml(email)} is ready. Open Tern on your Mac or iPhone and sign in there.</p>`,
  );
}

function escapeHtml(text: string): string {
  return text.replace(/[&<>"']/g, (ch) => `&#${ch.charCodeAt(0)};`);
}

// ---------- Google sign-in ----------

function redirectUri(c: Context): string {
  return new URL("/auth/callback", c.req.url).toString();
}

// ---------- signing in from the iPhone app ----------
// The app opens /auth/login?app=<challenge> in a system sign-in sheet, where <challenge> is the
// base64url SHA-256 of a secret it keeps (PKCE). At the end Tern redirects to tern://signed-in
// with a one-time code, and only the holder of the secret can trade that code for a session.

const APP_CHALLENGE = /^[A-Za-z0-9_-]{43}$/;

function base64url(bytes: ArrayBuffer): string {
  return btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function appRedirect(c: Context<AppEnv>, db: Db, email: string, challenge: string) {
  const code = randomToken(24);
  await setSetting(db, `app_code:${await sha256(code)}`, JSON.stringify({ email, challenge, expires: Date.now() + APP_CODE_MINUTES * 60_000 }));
  return c.redirect(`${APP_CALLBACK}?code=${code}`);
}

/** Trades a one-time code and the app's secret for a session token. */
export async function exchangeAppCode(db: Db, code: string, verifier: string): Promise<string | null> {
  if (!code || !verifier) return null;
  const key = `app_code:${await sha256(code)}`;
  const raw = await getSetting(db, key);
  if (!raw) return null;
  await db.prepare("DELETE FROM settings WHERE key = ?").bind(key).run(); // one use only
  const { email, challenge, expires } = JSON.parse(raw) as { email: string; challenge: string; expires: number };
  if (expires < Date.now()) return null;
  if (base64url(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier))) !== challenge) return null;
  return newSessionToken(db, email);
}

/** Hands control back to the app that added an account, or signed in to one again. It's signed in already, so there is no code. */
const linkedRedirect = (c: Context<AppEnv>, account: number) => c.redirect(`${APP_CALLBACK}?account=${account}`);

const LINK_EXPIRED = "This link has expired. Start again from the app.";

/** Starts a sign-in to Tern itself or, with a `link` that a signed-in app asked for, to another account for it. */
export async function startLogin(c: Context<AppEnv>, db: Db) {
  const app = c.req.query("app");
  const token = c.req.query("link");
  if (app !== undefined && !APP_CHALLENGE.test(app)) return c.text("The app sent a sign-in request Tern can't read. Update the app and try again.", 400);
  const link = token === undefined ? null : await readAccountLink(db, token, isDemo(c.env));
  if (token !== undefined && !link) return c.text(LINK_EXPIRED, 400);
  if (isDemo(c.env)) {
    if (link) return linkedRedirect(c, link.account ?? (await seedSecondDemo(db)));
    await seedDemo(db);
    const email = (await getAccount(db))!.email;
    if (app) return appRedirect(c, db, email, app);
    return connectedPage(c, email);
  }
  if (!c.env.GOOGLE_CLIENT_ID || !c.env.GOOGLE_CLIENT_SECRET) {
    return c.text("Set GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET first. See the README.", 500);
  }
  if (!c.env.ALLOWED_EMAIL) return c.text("Set ALLOWED_EMAIL to the Gmail address that may sign in. See the README.", 500);
  const state = randomToken(16);
  setCookie(c, STATE_COOKIE, state, { httpOnly: true, secure: secureCookies(c), sameSite: "Lax", path: "/auth", maxAge: 600 });
  if (app) setCookie(c, APP_COOKIE, app, { httpOnly: true, secure: secureCookies(c), sameSite: "Lax", path: "/auth", maxAge: 600 });
  else deleteCookie(c, APP_COOKIE, { path: "/auth" });
  if (token) setCookie(c, LINK_COOKIE, token, { httpOnly: true, secure: secureCookies(c), sameSite: "Lax", path: "/auth", maxAge: 600 });
  else deleteCookie(c, LINK_COOKIE, { path: "/auth" });
  const account = link ? link.account : FIRST_ACCOUNT;
  // The address Google should offer, and only for a link, which a signed-in app asked for. Anyone can
  // open this page without one, and the address would tell them whose Tern this is.
  const hint = link?.account && (await getAccount(forAccount(db, link.account)))?.email;
  // Only once the person asks for their calendar, and then at every sign-in, so it stays connected.
  const calendar = c.req.query("calendar") === "1" || (account !== null && (await calendarAllowed(forAccount(db, account))));
  const params = new URLSearchParams({
    client_id: c.env.GOOGLE_CLIENT_ID,
    redirect_uri: redirectUri(c),
    response_type: "code",
    scope: [...GMAIL_SCOPES, ...(calendar ? CALENDAR_SCOPES : [])].join(" "),
    access_type: "offline",
    prompt: hint ? "consent" : "select_account consent",
    include_granted_scopes: "true",
    ...(hint ? { login_hint: hint } : {}),
    state,
  });
  return c.redirect(`https://accounts.google.com/o/oauth2/v2/auth?${params}`);
}

function decodeJwtPayload(jwt: string): Record<string, unknown> {
  const part = jwt.split(".")[1] ?? "";
  const b64 = part.replace(/-/g, "+").replace(/_/g, "/").padEnd(Math.ceil(part.length / 4) * 4, "=");
  return JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(b64), (ch) => ch.charCodeAt(0)))) as Record<string, unknown>;
}

export async function finishLogin(c: Context<AppEnv>, db: Db) {
  const url = new URL(c.req.url);
  const state = getCookie(c, STATE_COOKIE);
  const linkToken = getCookie(c, LINK_COOKIE);
  deleteCookie(c, STATE_COOKIE, { path: "/auth" });
  deleteCookie(c, LINK_COOKIE, { path: "/auth" });
  if (url.searchParams.get("error")) return c.text(`Google sign-in was cancelled: ${url.searchParams.get("error")}`, 400);
  if (!state || state !== url.searchParams.get("state")) return c.text("Sign-in expired. Start again from the app.", 400);
  const code = url.searchParams.get("code");
  if (!code) return c.text("Google didn't return a sign-in code.", 400);

  const link = linkToken ? await readAccountLink(db, linkToken, true) : null;
  if (linkToken && !link) return c.text(LINK_EXPIRED, 400);

  // The token response comes straight from Google over TLS, so its id_token can be trusted as is.
  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      code,
      client_id: c.env.GOOGLE_CLIENT_ID ?? "",
      client_secret: c.env.GOOGLE_CLIENT_SECRET ?? "",
      redirect_uri: redirectUri(c),
      grant_type: "authorization_code",
    }),
  });
  const tokens = (await res.json()) as {
    access_token?: string;
    refresh_token?: string;
    expires_in?: number;
    id_token?: string;
    scope?: string;
    error?: string;
  };
  if (!res.ok || !tokens.id_token || !tokens.access_token) return c.text(`Google sign-in failed: ${tokens.error ?? res.status}`, 400);
  const claims = decodeJwtPayload(tokens.id_token);
  const email = String(claims.email ?? "").toLowerCase();
  // Any account of theirs can be added, but only by an app that is signed in, which is who gets a link.
  if (!claims.email_verified || !email || (!link && email !== (c.env.ALLOWED_EMAIL ?? "").toLowerCase())) {
    return c.text("This Google account isn't allowed to use this Tern.", 403);
  }
  if (!tokens.scope?.includes("gmail.modify")) {
    return c.text("Tern needs Gmail access. Sign in again and tick the Gmail box on Google's screen.", 400);
  }
  const signedIn = { ...tokens, access_token: tokens.access_token };
  if (link) {
    // Signing in again to one account mustn't quietly add another.
    const wanted = link.account && (await getAccount(forAccount(db, link.account)))?.email;
    if (wanted && wanted !== email) return c.text(`Sign in with ${wanted}. To add ${email}, use Add account in Tern's settings.`, 409);
    const account = await saveAccount(db, email, signedIn);
    await saveGrantedScopes(forAccount(db, account), tokens.scope);
    return linkedRedirect(c, account);
  }
  const first = await getAccount(db);
  if (first && first.email !== email) return c.text("This Tern is already connected to another account.", 409);
  await saveAccount(db, email, signedIn);
  await saveGrantedScopes(db, tokens.scope);
  const app = getCookie(c, APP_COOKIE);
  if (app && APP_CHALLENGE.test(app)) {
    deleteCookie(c, APP_COOKIE, { path: "/auth" });
    return appRedirect(c, db, email, app);
  }
  return connectedPage(c, email);
}

// ---------- agent tokens ----------

export const MCP_TOKEN_KEY = "mcp_token_hash";

/** Makes a new token for agents. Only its hash is kept, so it is shown once. */
export async function rotateMcpToken(db: Db): Promise<string> {
  const token = `tern_${randomToken(24)}`;
  await setSetting(db, MCP_TOKEN_KEY, await sha256(token));
  return token;
}

/** The account an agent's token is for, or null if it's not a token of this Tern. Each account has its own, which reaches no other. */
export async function mcpTokenAccount(db: Db, authorization: string | undefined): Promise<number | null> {
  const token = authorization?.match(/^Bearer\s+(\S+)$/i)?.[1];
  if (!token) return null;
  const hash = await sha256(token);
  const { results } = await db.prepare("SELECT id FROM account ORDER BY id").all<{ id: number }>();
  for (const { id } of results) if ((await getSetting(forAccount(db, id), MCP_TOKEN_KEY)) === hash) return id;
  return null;
}

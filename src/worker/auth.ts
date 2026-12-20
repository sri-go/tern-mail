import type { Context } from "hono";
import { deleteCookie, getCookie, setCookie } from "hono/cookie";
import type { Db } from "./db";
import { getAccount, getSetting, setSetting } from "./db";
import { seedDemo } from "./demo";
import type { AppEnv } from "./env";
import { isDemo } from "./env";
import { GMAIL_SCOPES } from "./gmail";

const SESSION_COOKIE = "tern_session";
const STATE_COOKIE = "tern_oauth_state";
const SESSION_DAYS = 30;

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

export async function createSession(c: Context<AppEnv>, db: Db, email: string) {
  const token = randomToken();
  const expires = Date.now() + SESSION_DAYS * 86_400_000;
  await db.prepare("INSERT INTO sessions (token_hash, email, expires_at) VALUES (?, ?, ?)").bind(await sha256(token), email, expires).run();
  setCookie(c, SESSION_COOKIE, token, {
    httpOnly: true,
    secure: secureCookies(c),
    sameSite: "Lax",
    path: "/",
    maxAge: SESSION_DAYS * 86_400,
  });
}

export async function sessionEmail(c: Context<AppEnv>, db: Db): Promise<string | null> {
  const token = getCookie(c, SESSION_COOKIE);
  if (!token) return null;
  const row = await db
    .prepare("SELECT email, expires_at FROM sessions WHERE token_hash = ?")
    .bind(await sha256(token))
    .first<{ email: string; expires_at: number }>();
  if (!row || row.expires_at < Date.now()) return null;
  return row.email;
}

export async function endSession(c: Context<AppEnv>, db: Db) {
  const token = getCookie(c, SESSION_COOKIE);
  if (token) await db.prepare("DELETE FROM sessions WHERE token_hash = ?").bind(await sha256(token)).run();
  deleteCookie(c, SESSION_COOKIE, { path: "/" });
}

// ---------- Google sign-in ----------

function redirectUri(c: Context): string {
  return new URL("/auth/callback", c.req.url).toString();
}

export async function startLogin(c: Context<AppEnv>, db: Db) {
  if (isDemo(c.env)) {
    await seedDemo(db);
    await createSession(c, db, (await getAccount(db))!.email);
    return c.redirect("/");
  }
  if (!c.env.GOOGLE_CLIENT_ID || !c.env.GOOGLE_CLIENT_SECRET) {
    return c.text("Set GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET first. See the README.", 500);
  }
  if (!c.env.ALLOWED_EMAIL) return c.text("Set ALLOWED_EMAIL to the Gmail address that may sign in. See the README.", 500);
  const state = randomToken(16);
  setCookie(c, STATE_COOKIE, state, { httpOnly: true, secure: secureCookies(c), sameSite: "Lax", path: "/auth", maxAge: 600 });
  const params = new URLSearchParams({
    client_id: c.env.GOOGLE_CLIENT_ID,
    redirect_uri: redirectUri(c),
    response_type: "code",
    scope: GMAIL_SCOPES.join(" "),
    access_type: "offline",
    prompt: "consent",
    include_granted_scopes: "true",
    login_hint: c.env.ALLOWED_EMAIL,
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
  deleteCookie(c, STATE_COOKIE, { path: "/auth" });
  if (url.searchParams.get("error")) return c.text(`Google sign-in was cancelled: ${url.searchParams.get("error")}`, 400);
  if (!state || state !== url.searchParams.get("state")) return c.text("Sign-in expired. Start again from the app.", 400);
  const code = url.searchParams.get("code");
  if (!code) return c.text("Google didn't return a sign-in code.", 400);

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
  if (!claims.email_verified || email !== (c.env.ALLOWED_EMAIL ?? "").toLowerCase()) {
    return c.text("This Google account isn't allowed to use this Tern.", 403);
  }
  if (!tokens.scope?.includes("gmail.modify")) {
    return c.text("Tern needs Gmail access. Sign in again and tick the Gmail box on Google's screen.", 400);
  }
  const existing = await getAccount(db);
  if (existing && existing.email !== email) return c.text("This Tern is already connected to another account.", 409);
  if (existing) {
    await db
      .prepare("UPDATE account SET refresh_token = COALESCE(?, refresh_token), access_token = ?, access_expires_at = ? WHERE id = 1")
      .bind(tokens.refresh_token ?? null, tokens.access_token, Date.now() + (tokens.expires_in ?? 3600) * 1000)
      .run();
  } else {
    await db
      .prepare("INSERT INTO account (id, email, refresh_token, access_token, access_expires_at) VALUES (1, ?, ?, ?, ?)")
      .bind(email, tokens.refresh_token ?? null, tokens.access_token, Date.now() + (tokens.expires_in ?? 3600) * 1000)
      .run();
  }
  await createSession(c, db, email);
  return c.redirect("/");
}

// ---------- agent tokens ----------

const MCP_TOKEN_KEY = "mcp_token_hash";

/** Makes a new token for agents. Only its hash is kept, so it is shown once. */
export async function rotateMcpToken(db: Db): Promise<string> {
  const token = `tern_${randomToken(24)}`;
  await setSetting(db, MCP_TOKEN_KEY, await sha256(token));
  return token;
}

export async function hasMcpToken(db: Db): Promise<boolean> {
  return Boolean(await getSetting(db, MCP_TOKEN_KEY));
}

export async function checkMcpToken(db: Db, authorization: string | undefined): Promise<boolean> {
  const token = authorization?.match(/^Bearer\s+(\S+)$/i)?.[1];
  if (!token) return false;
  const stored = await getSetting(db, MCP_TOKEN_KEY);
  return Boolean(stored) && stored === (await sha256(token));
}

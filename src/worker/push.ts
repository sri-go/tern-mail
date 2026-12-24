import type { Db } from "./db";
import { accountIds, accountNamed } from "./accounts";
import { getAccount, getSetting, setSetting } from "./db";
import type { Env } from "./env";
import { isDemo } from "./env";
import { GmailClient } from "./gmail";

// Gmail push: Gmail posts to a Google Cloud Pub/Sub topic whenever the mailbox changes, and a push
// subscription calls POST /gmail/push here, so sync runs seconds after mail arrives instead of
// waiting for the 2-minute schedule. The schedule stays on as a backup, because Gmail doesn't
// promise to deliver every notification.

const GOOGLE_CERTS = "https://www.googleapis.com/oauth2/v3/certs";
const GOOGLE_ISSUERS = new Set(["https://accounts.google.com", "accounts.google.com"]);
export const WATCH_KEY = "gmail_watch_expires_at";
const DAY = 24 * 60 * 60 * 1000;

/** Whether a watch that ends then has less than a day left, or there is none. */
export const watchEndsSoon = (expiresAt: string | undefined, now = Date.now()) => (Number(expiresAt) || 0) - now <= DAY;

/** Push is on once all three settings are present (see the README's "Instant mail" section). */
export function pushEnabled(env: Env): boolean {
  return !isDemo(env) && Boolean(env.GMAIL_PUSH_TOPIC && env.GMAIL_PUSH_AUDIENCE && env.GMAIL_PUSH_SERVICE_ACCOUNT);
}

/** Starts Gmail's watch, or renews it once less than a day is left. A watch lasts 7 days. */
export async function ensureWatch(env: Env, db: Db, gmail = new GmailClient(env, db), now = Date.now()): Promise<boolean> {
  if (!pushEnabled(env) || !(await getAccount(db))?.refresh_token) return false;
  if (!watchEndsSoon((await getSetting(db, WATCH_KEY)) ?? undefined, now)) return false;
  const watch = await gmail.watch(env.GMAIL_PUSH_TOPIC!);
  await setSetting(db, WATCH_KEY, String(watch.expiration));
  return true;
}

/** Whose mail a push is about, which its message names. One that can't be read means all of them; an account that has been removed, none. */
export async function pushedAccounts(db: Db, body: string): Promise<number[]> {
  let email: unknown;
  try {
    const { message } = JSON.parse(body) as { message: { data: string } };
    email = base64UrlJson<{ emailAddress?: unknown }>(message.data).emailAddress;
  } catch {
    // Not what Gmail sends. The accounts are few, so look at each.
  }
  if (typeof email !== "string") return accountIds(db);
  const id = await accountNamed(db, email);
  return id === null ? [] : [id];
}

type Jwk = JsonWebKey & { kid?: string };
let certs: { keys: Jwk[]; fetchedAt: number } | null = null;

async function googleKey(kid: string, fetchImpl: typeof fetch): Promise<Jwk | undefined> {
  const fresh = certs && Date.now() - certs.fetchedAt < 60 * 60 * 1000;
  if (!fresh || !certs!.keys.some((k) => k.kid === kid)) {
    const res = await fetchImpl(GOOGLE_CERTS);
    if (!res.ok) return undefined;
    certs = { keys: ((await res.json()) as { keys: Jwk[] }).keys, fetchedAt: Date.now() };
  }
  return certs!.keys.find((k) => k.kid === kid);
}

function base64UrlBytes(s: string): Uint8Array {
  const bin = atob(s.replace(/-/g, "+").replace(/_/g, "/").padEnd(Math.ceil(s.length / 4) * 4, "="));
  return Uint8Array.from(bin, (ch) => ch.charCodeAt(0));
}

function base64UrlJson<T>(s: string): T {
  return JSON.parse(new TextDecoder().decode(base64UrlBytes(s))) as T;
}

/**
 * Checks that a push really comes from Tern's Pub/Sub subscription: a token Google signed, for
 * this Worker's address, on behalf of the service account the subscription uses.
 */
export async function verifyPushToken(
  env: Env,
  authorization: string | undefined,
  fetchImpl: typeof fetch = (input, init) => fetch(input, init),
  nowSeconds = Date.now() / 1000,
): Promise<boolean> {
  const token = authorization?.match(/^Bearer (.+)$/)?.[1];
  const parts = token?.split(".");
  if (!parts || parts.length !== 3) return false;
  try {
    const header = base64UrlJson<{ alg?: string; kid?: string }>(parts[0]!);
    const claims = base64UrlJson<{ iss?: string; aud?: string; email?: string; email_verified?: boolean; exp?: number; iat?: number }>(parts[1]!);
    if (header.alg !== "RS256" || !header.kid) return false;
    if (!GOOGLE_ISSUERS.has(claims.iss ?? "") || claims.aud !== env.GMAIL_PUSH_AUDIENCE) return false;
    if (claims.email !== env.GMAIL_PUSH_SERVICE_ACCOUNT || claims.email_verified !== true) return false;
    if (!claims.exp || claims.exp < nowSeconds || (claims.iat ?? 0) > nowSeconds + 300) return false;
    const jwk = await googleKey(header.kid, fetchImpl);
    if (!jwk) return false;
    const key = await crypto.subtle.importKey("jwk", jwk, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"]);
    return await crypto.subtle.verify("RSASSA-PKCS1-v1_5", key, base64UrlBytes(parts[2]!), new TextEncoder().encode(`${parts[0]}.${parts[1]}`));
  } catch {
    return false;
  }
}

/** For tests: forget Google's cached signing keys. */
export function resetPushKeys() {
  certs = null;
}

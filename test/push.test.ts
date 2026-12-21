import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Db } from "../src/worker/db";
import type { Env } from "../src/worker/env";
import { GmailClient } from "../src/worker/gmail";
import { ensureWatch, resetPushKeys, verifyPushToken } from "../src/worker/push";
import { request, signedInApp } from "./api";
import { fakeGmail } from "./fake-gmail";
import { makeDb } from "./sqlite-db";

const PUSH = {
  GMAIL_PUSH_TOPIC: "projects/p/topics/tern-gmail",
  GMAIL_PUSH_AUDIENCE: "https://tern.test/gmail/push",
  GMAIL_PUSH_SERVICE_ACCOUNT: "tern-push@p.iam.gserviceaccount.com",
};
const env = { GOOGLE_CLIENT_ID: "id", GOOGLE_CLIENT_SECRET: "secret", ...PUSH } as Env;

const b64url = (bytes: Uint8Array | string) =>
  btoa(typeof bytes === "string" ? bytes : String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

async function keyPair() {
  return (await crypto.subtle.generateKey({ name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
}

/** A token shaped like the ones Pub/Sub sends, signed with `key`. */
async function token(key: CryptoKey, claims: Record<string, unknown> = {}) {
  const now = Math.floor(Date.now() / 1000);
  const header = b64url(JSON.stringify({ alg: "RS256", kid: "k1", typ: "JWT" }));
  const body = b64url(
    JSON.stringify({ iss: "https://accounts.google.com", aud: PUSH.GMAIL_PUSH_AUDIENCE, email: PUSH.GMAIL_PUSH_SERVICE_ACCOUNT, email_verified: true, iat: now, exp: now + 3600, ...claims }),
  );
  const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${header}.${body}`));
  return `Bearer ${header}.${body}.${b64url(new Uint8Array(sig))}`;
}

let google: CryptoKeyPair;
let certs: typeof fetch;
beforeEach(async () => {
  resetPushKeys();
  google = await keyPair();
  const jwk = { ...(await crypto.subtle.exportKey("jwk", google.publicKey)), kid: "k1" };
  certs = (async () => new Response(JSON.stringify({ keys: [jwk] }))) as typeof fetch;
});
afterEach(() => vi.unstubAllGlobals());

describe("verifyPushToken", () => {
  it("accepts Google's token for this Worker and service account", async () => {
    expect(await verifyPushToken(env, await token(google.privateKey), certs)).toBe(true);
  });

  it("refuses tokens meant for someone else, expired, or not signed by Google", async () => {
    const stranger = await keyPair();
    for (const auth of [
      await token(google.privateKey, { aud: "https://elsewhere.test/push" }),
      await token(google.privateKey, { email: "someone@p.iam.gserviceaccount.com" }),
      await token(google.privateKey, { exp: Math.floor(Date.now() / 1000) - 10 }),
      await token(google.privateKey, { iss: "https://evil.test" }),
      await token(stranger.privateKey),
      "Bearer not-a-token",
      undefined,
    ]) {
      expect(await verifyPushToken(env, auth, certs)).toBe(false);
    }
  });
});

describe("ensureWatch", () => {
  let db: Db;
  beforeEach(async () => {
    db = makeDb();
    await db.prepare("INSERT INTO account (id, email, refresh_token) VALUES (1, 'you@example.com', 'rt')").run();
  });

  it("starts the watch, then renews it only when it's within a day of expiring", async () => {
    const gmail = fakeGmail({ threads: {} });
    const client = new GmailClient(env, db, gmail.impl);
    expect(await ensureWatch(env, db, client)).toBe(true);
    expect(await ensureWatch(env, db, client)).toBe(false);
    expect(await ensureWatch(env, db, client, Date.now() + 6.5 * 86_400_000)).toBe(true);
    expect(gmail.calls.filter((c) => c.endsWith("/watch"))).toHaveLength(2);
  });

  it("does nothing until push is configured", async () => {
    const gmail = fakeGmail({ threads: {} });
    const bare = { GOOGLE_CLIENT_ID: "id" } as Env;
    expect(await ensureWatch(bare, db, new GmailClient(bare, db, gmail.impl))).toBe(false);
    expect(gmail.calls).toEqual([]);
  });
});

describe("POST /gmail/push", () => {
  const pushEnv = () => ({ DB: makeDb(), ...PUSH }) as Record<string, unknown>;

  it("acknowledges a genuine push", async () => {
    vi.stubGlobal("fetch", certs);
    const res = await request(pushEnv(), "/gmail/push", { method: "POST", headers: { authorization: await token(google.privateKey) }, body: "{}" });
    expect(res.status).toBe(204);
  });

  it("refuses anything else", async () => {
    vi.stubGlobal("fetch", certs);
    expect((await request(pushEnv(), "/gmail/push", { method: "POST", body: "{}" })).status).toBe(401);
    const stranger = await keyPair();
    const forged = await request(pushEnv(), "/gmail/push", { method: "POST", headers: { authorization: await token(stranger.privateKey) }, body: "{}" });
    expect(forged.status).toBe(401);
  });
});

describe("GET /api/changes", () => {
  it("moves forward when mail changes", async () => {
    const { call } = await signedInApp();
    const before = (await call<{ changedAt: number }>("/api/changes")).changedAt;
    await new Promise((r) => setTimeout(r, 5));
    await call("/api/threads/demo-dinner/actions", { body: { action: "read" } });
    expect((await call<{ changedAt: number }>("/api/changes")).changedAt).toBeGreaterThan(before);
  });

  it("reports an action apart from synced mail", async () => {
    const { call } = await signedInApp();
    const before = await call<{ syncedAt: number; actedAt: number }>("/api/changes");
    await new Promise((r) => setTimeout(r, 5));
    await call("/api/threads/demo-dinner/actions", { body: { action: "read" } });
    const after = await call<{ syncedAt: number; actedAt: number }>("/api/changes");
    expect(after.actedAt).toBeGreaterThan(before.actedAt);
    expect(after.syncedAt).toBe(before.syncedAt);
  });
});

import { describe, expect, it } from "vitest";
import { app } from "../src/worker/index";
import { makeDb } from "./sqlite-db";

/** The iPhone app signs in with a one-time code and a PKCE secret, then uses a bearer token. */
const env = () => ({ DB: makeDb(), DEMO_MODE: "true" }) as Record<string, unknown>;
const ctx = { waitUntil: () => undefined, passThroughOnException: () => undefined, props: {} } as unknown as ExecutionContext;
const call = (e: Record<string, unknown>, path: string, init?: RequestInit) => app.fetch(new Request(new URL(path, "https://tern.test"), init), e, ctx);

async function challengeFor(verifier: string) {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier));
  return btoa(String.fromCharCode(...new Uint8Array(d))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

describe("signing in from the iPhone app", () => {
  it("hands back a one-time code that only the secret's holder can trade for a token", async () => {
    const e = env();
    const verifier = "a-long-random-secret-the-app-keeps-to-itself-0123456789";
    const res = await call(e, `/auth/login?app=${await challengeFor(verifier)}`, { redirect: "manual" });
    expect(res.status).toBe(302);
    const location = res.headers.get("location")!;
    expect(location.startsWith("tern://signed-in?code=")).toBe(true);
    expect(res.headers.get("set-cookie")).toBeNull(); // no browser session for an app sign-in
    const code = new URL(location).searchParams.get("code")!;

    const post = (body: unknown) => call(e, "/auth/app-token", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
    expect((await post({ code, verifier: "wrong" })).status).toBe(400);
    // The wrong guess used the code up.
    expect((await post({ code, verifier })).status).toBe(400);

    const again = await call(e, `/auth/login?app=${await challengeFor(verifier)}`, { redirect: "manual" });
    const code2 = new URL(again.headers.get("location")!).searchParams.get("code")!;
    const ok = await post({ code: code2, verifier });
    expect(ok.status).toBe(200);
    const { token } = (await ok.json()) as { token: string };
    expect(token).toMatch(/^[0-9a-f]{64}$/);

    const me = await call(e, "/api/me", { headers: { authorization: `Bearer ${token}` } });
    expect(me.status).toBe(200);
    expect(((await me.json()) as { demo: boolean }).demo).toBe(true);

    // Without the token, or with an agent-style token, the API stays closed.
    expect((await call(e, "/api/me")).status).toBe(401);
    expect((await call(e, "/api/me", { headers: { authorization: "Bearer tern_abc" } })).status).toBe(401);

    // Signing out ends the token.
    await call(e, "/auth/logout", { method: "POST", headers: { authorization: `Bearer ${token}` } });
    expect((await call(e, "/api/me", { headers: { authorization: `Bearer ${token}` } })).status).toBe(401);
  });

  it("refuses a malformed challenge", async () => {
    const res = await call(env(), "/auth/login?app=short", { redirect: "manual" });
    expect(res.status).toBe(400);
  });
});

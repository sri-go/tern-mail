import { app } from "../src/worker/index";
import { makeDb } from "./sqlite-db";

const ctx = { waitUntil: () => undefined, passThroughOnException: () => undefined, props: {} } as unknown as ExecutionContext;

export const demoEnv = () => ({ DB: makeDb(), DEMO_MODE: "true" }) as Record<string, unknown>;

export const request = (env: Record<string, unknown>, path: string, init?: RequestInit) =>
  app.fetch(new Request(new URL(path, "https://tern.test"), init), env, ctx);

export async function challengeFor(verifier: string) {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier));
  return btoa(String.fromCharCode(...new Uint8Array(d))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/** Signs in the way the Mac and iPhone apps do, and returns a JSON caller that sends their headers. `marks` is "1" for an app from before fonts and colors. */
export async function signedInApp(env = demoEnv(), marks = "2") {
  const verifier = "the-app-keeps-this-secret-to-itself-0123456789abcdef";
  const login = await request(env, `/auth/login?app=${await challengeFor(verifier)}`, { redirect: "manual" });
  const code = new URL(login.headers.get("location")!).searchParams.get("code")!;
  const res = await request(env, "/auth/app-token", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ code, verifier }) });
  const { token } = (await res.json()) as { token: string };
  const call = async <T = unknown>(path: string, init: { method?: string; body?: unknown } = {}): Promise<T> => {
    const r = await request(env, path, {
      method: init.method ?? (init.body === undefined ? "GET" : "POST"),
      headers: { authorization: `Bearer ${token}`, "x-tern": "1", "x-tern-marks": marks, "content-type": "application/json" },
      body: init.body === undefined ? undefined : JSON.stringify(init.body),
    });
    if (!r.ok) throw new Error(`${path} returned ${r.status}: ${await r.text()}`);
    return (await r.json()) as T;
  };
  return { env, token, call };
}

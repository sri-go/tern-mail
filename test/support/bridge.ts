import { app } from "../../src/worker/index";
import { makeDb } from "../sqlite-db";

/** Routes the page's fetch calls straight into the real Hono app, with an in-memory demo database. */
export async function installBridge() {
  let cookie = "";
  const env: Record<string, unknown> = { DB: makeDb(), DEMO_MODE: "true" };
  globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input), "http://localhost");
    const headers = new Headers(init?.headers);
    if (cookie) headers.set("cookie", cookie);
    const res = await app.fetch(new Request(url, { ...init, headers }), env, {
      waitUntil: () => undefined,
      passThroughOnException: () => undefined,
      props: {},
    } as unknown as ExecutionContext);
    const set = res.headers.get("set-cookie");
    if (set?.startsWith("tern_session=")) cookie = set.split(";")[0]!;
    return res;
  }) as typeof fetch;
  window.matchMedia = ((q: string) => ({ matches: q.includes("pointer: fine"), media: q, addEventListener() {}, removeEventListener() {} })) as never;
  Element.prototype.scrollIntoView = () => undefined;
  await fetch("/auth/login", { redirect: "manual" });
}

import { describe, expect, it } from "vitest";
import type { Draft, ThreadDetail, ThreadSummary } from "../src/shared/types";
import type { Db } from "../src/worker/db";
import { networkOf, noteOwnAddress, recordOpen } from "../src/worker/readstatus";
import { demoEnv, request, signedInApp } from "./api";

/** The API the Mac and iPhone apps use, run against the real Hono app and an in-memory demo database. */
const ids = (threads: ThreadSummary[]) => threads.map((t) => t.id);

describe("the apps' API", () => {
  it("lists the inbox, archives a thread, and undoes it", async () => {
    const { call } = await signedInApp();
    const inbox = await call<ThreadSummary[]>("/api/threads");
    expect(inbox).toHaveLength(12);
    expect(inbox[0]!.subject).toBe("Dinner Thursday?");

    const { actionId } = await call<{ actionId: number }>(`/api/threads/${inbox[1]!.id}/actions`, { body: { action: "archive" } });
    expect(ids(await call<ThreadSummary[]>("/api/threads"))).not.toContain(inbox[1]!.id);

    await call(`/api/actions/${actionId}/undo`, { method: "POST" });
    expect(await call<ThreadSummary[]>("/api/threads")).toHaveLength(12);
  });

  it("marks a thread read and snoozes it out of the inbox", async () => {
    const { call } = await signedInApp();
    await call("/api/threads/demo-dinner/actions", { body: { action: "read" } });
    expect((await call<ThreadSummary>("/api/threads/demo-dinner")).unread).toBe(false);

    await call("/api/threads/demo-dinner/actions", { body: { action: "snooze", until: Date.now() + 7 * 86_400_000 } });
    expect(ids(await call<ThreadSummary[]>("/api/threads"))).not.toContain("demo-dinner");
    expect(ids(await call<ThreadSummary[]>("/api/threads?mailbox=snoozed"))).toEqual(["demo-dinner"]);
  });

  it("lists sent mail, and says who it went to until someone answers", async () => {
    const { call } = await signedInApp();
    const sent = await call<ThreadSummary[]>("/api/threads?mailbox=sent");
    expect(sent.map((t) => [t.id, t.sentTo])).toEqual([
      ["demo-project", []],
      ["demo-sent", ["Sam Lee", "nora@example.net"]],
      ["demo-lunch", []],
    ]);

    // The same from every way the apps get a thread, or its row would change under them.
    const { thread } = await call<{ thread: ThreadSummary }>("/api/threads/demo-sent/actions", { body: { action: "star" } });
    expect(thread.sentTo).toEqual(["Sam Lee", "nora@example.net"]);
    const recent = await call<{ threads: ThreadSummary[] }>(`/api/recent?since=${Date.now() - 7 * 86_400_000}`);
    expect(recent.threads.find((t) => t.id === "demo-sent")!.sentTo).toEqual(["Sam Lee", "nora@example.net"]);

    // Mail from one other person isn't yours.
    expect((await call<ThreadSummary[]>("/api/threads")).filter((t) => t.sentTo.length)).toEqual([]);
  });

  it("puts an agent's draft in the review queue, and only the app can send it", async () => {
    const { env, call } = await signedInApp();
    const { token: agentToken } = await call<{ token: string }>("/api/settings/mcp-token", { method: "POST" });
    const mcp = await request(env, "/mcp", {
      method: "POST",
      headers: { authorization: `Bearer ${agentToken}`, "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "draft_reply", arguments: { thread_id: "demo-landlord", body: "Monday 9 to 12 works.", reason: "Dan asked for a time" } } }),
    });
    expect(mcp.status).toBe(200);

    const [draft] = await call<Draft[]>("/api/drafts");
    expect(draft).toMatchObject({ createdBy: "agent", body: "Monday 9 to 12 works.", reason: "Dan asked for a time" });

    // The agent's token can't reach the app's API, so it can't send.
    const asAgent = await request(env, `/api/drafts/${draft!.id}/send`, { method: "POST", headers: { authorization: `Bearer ${agentToken}`, "x-tern": "1" } });
    expect(asAgent.status).toBe(401);

    await call(`/api/drafts/${draft!.id}/send`, { method: "POST" });
    expect(await call<Draft[]>("/api/drafts")).toHaveLength(0);
    expect(await call<Draft[]>("/api/drafts?status=sent")).toHaveLength(1);
  });

  it("refuses changes without the x-tern header", async () => {
    const { env, token } = await signedInApp();
    const res = await request(env, "/api/threads/demo-dinner/actions", {
      method: "POST",
      headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: JSON.stringify({ action: "archive" }),
    });
    expect(res.status).toBe(400);
  });
});

describe("read status", () => {
  const send = async (call: Awaited<ReturnType<typeof signedInApp>>["call"]) => {
    const draft = await call<Draft>("/api/drafts", { body: { threadId: "demo-landlord", to: "dan@example.com", subject: "Re: Visit", body: "Monday works." } });
    const { messageId } = await call<{ messageId: string }>(`/api/drafts/${draft.id}/send`, { method: "POST" });
    const sent = async () => (await call<ThreadDetail>("/api/threads/demo-landlord")).messages.find((m) => m.id === messageId)!;
    return { messageId, sent };
  };

  it("counts a load of a sent message's pixel as an open", async () => {
    const { env, call } = await signedInApp();
    const { messageId, sent } = await send(call);
    expect((await sent()).readStatus).toEqual({ opens: 0, firstOpenedAt: null, lastOpenedAt: null });

    const row = await (env.DB as Db).prepare("SELECT token FROM opens WHERE message_id = ?").bind(messageId).first<{ token: string }>();
    const pixel = await request(env, `/t/${row!.token}.gif`);
    expect(pixel.headers.get("content-type")).toBe("image/gif");
    expect(pixel.headers.get("cache-control")).toContain("no-store");
    expect((await sent()).readStatus).toMatchObject({ opens: 1 });
  });

  it("ignores loads from a network the signed-in app is on, and counts everyone else", async () => {
    const { env, token, call } = await signedInApp();
    const { messageId, sent } = await send(call);
    const row = await (env.DB as Db).prepare("SELECT token FROM opens WHERE message_id = ?").bind(messageId).first<{ token: string }>();
    const appFrom = (ip: string) => request(env, "/api/me", { headers: { authorization: `Bearer ${token}`, "cf-connecting-ip": ip } });
    const loadFrom = (ip: string) => request(env, `/t/${row!.token}.gif`, { headers: { "cf-connecting-ip": ip } });

    await appFrom("203.0.113.7");
    // Moving to another network counts right away, though the session was just checked.
    await appFrom("2001:db8:1:2:aaaa::1");
    expect((await loadFrom("203.0.113.7")).headers.get("content-type")).toBe("image/gif");
    await loadFrom("2001:db8:1:2:bbbb:cccc:dddd:2");
    expect((await sent()).readStatus).toEqual({ opens: 0, firstOpenedAt: null, lastOpenedAt: null });

    await loadFrom("198.51.100.9");
    await loadFrom("2001:db8:1:3::1");
    expect((await sent()).readStatus).toMatchObject({ opens: 2 });
  });

  it("doesn't learn an address from a request that isn't signed in", async () => {
    const { env } = await signedInApp();
    await request(env, "/api/me", { headers: { authorization: `Bearer ${"0".repeat(64)}`, "cf-connecting-ip": "198.51.100.9" } });
    expect(await (env.DB as Db).prepare("SELECT COUNT(*) AS n FROM own_addresses").first<{ n: number }>()).toEqual({ n: 0 });
  });

  it("counts an address again a day after the app last used it", async () => {
    const { env, call } = await signedInApp();
    const { messageId, sent } = await send(call);
    const db = env.DB as Db;
    const row = await db.prepare("SELECT token FROM opens WHERE message_id = ?").bind(messageId).first<{ token: string }>();
    const day = 24 * 3_600_000;
    const start = Date.now();
    await noteOwnAddress(db, "203.0.113.7", start);
    await recordOpen(db, row!.token, "203.0.113.7", start + day - 1);
    expect((await sent()).readStatus).toMatchObject({ opens: 0 });
    await recordOpen(db, row!.token, "203.0.113.7", start + day);
    expect((await sent()).readStatus).toMatchObject({ opens: 1, firstOpenedAt: start + day });
  });

  it("compares IPv6 addresses by network, however they are written", () => {
    expect(networkOf("2001:DB8::1")).toBe("2001:db8:0:0::/64");
    expect(networkOf("2001:0db8:0:0:1:2:3:4")).toBe("2001:db8:0:0::/64");
    expect(networkOf("203.0.113.7")).toBe("203.0.113.7");
    expect(networkOf(undefined)).toBeNull();
  });

  it("serves the pixel for unknown tokens without recording anything", async () => {
    const { env } = await signedInApp();
    expect((await request(env, "/t/nope.gif")).status).toBe(200);
    expect(await (env.DB as Db).prepare("SELECT COUNT(*) AS n FROM opens").first<{ n: number }>()).toEqual({ n: 0 });
  });

  it("stops adding the pixel when turned off in settings", async () => {
    const { call } = await signedInApp();
    expect(await call("/api/read-status")).toEqual({ enabled: true });
    expect(await call("/api/read-status", { body: { enabled: false } })).toEqual({ enabled: false });
    expect((await (await send(call)).sent()).readStatus).toBeNull();
  });
});

describe("signing in from a browser", () => {
  it("connects the account and points to the apps, without a browser session", async () => {
    const res = await request(demoEnv(), "/auth/login", { redirect: "manual" });
    expect(res.status).toBe(200);
    expect(res.headers.get("set-cookie")).toBeNull();
    expect(await res.text()).toMatch(/Open Tern on your Mac or iPhone/);
  });
});

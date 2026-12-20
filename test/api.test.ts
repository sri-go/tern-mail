import { describe, expect, it } from "vitest";
import type { Draft, ThreadSummary } from "../src/shared/types";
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

describe("signing in from a browser", () => {
  it("connects the account and points to the apps, without a browser session", async () => {
    const res = await request(demoEnv(), "/auth/login", { redirect: "manual" });
    expect(res.status).toBe(200);
    expect(res.headers.get("set-cookie")).toBeNull();
    expect(await res.text()).toMatch(/Open Tern on your Mac or iPhone/);
  });
});

import { describe, expect, it } from "vitest";
import type { Label, SplitTab, ThreadSummary } from "../src/shared/types";
import type { Db } from "../src/worker/db";
import { upsertLabel } from "../src/worker/db";
import { handleRpc } from "../src/worker/mcp";
import { DemoProvider } from "../src/worker/provider";
import { getSplits } from "../src/worker/splits";
import { signedInApp } from "./api";

/** The split inbox, through the same API the apps call. The demo inbox has 12 threads. */
const tabs = (list: SplitTab[]) => list.map((t) => [t.name, t.count]);

describe("the split inbox", () => {
  it("has no tabs until the person adds a split", async () => {
    const { call } = await signedInApp();
    expect(await call<SplitTab[]>("/api/splits")).toEqual([]);
  });

  it("puts every inbox thread in exactly one tab, with an Inbox tab first holding the rest", async () => {
    const { call } = await signedInApp();
    const saved = await call<SplitTab[]>("/api/splits", {
      method: "PUT",
      body: { splits: [
        { name: "Important", labels: ["IMPORTANT"] },
        { name: "Promos", labels: ["CATEGORY_PROMOTIONS"] },
        { name: "Life", labels: ["Label_travel", "Label_receipts"] },
      ] },
    });
    expect(tabs(saved)).toEqual([["Inbox", 6], ["Important", 2], ["Promos", 2], ["Life", 2]]);
    expect(saved[0]!.id).toBe("other");

    const life = await call<ThreadSummary[]>(`/api/threads?mailbox=split:${saved[3]!.id}`);
    expect(life.map((t) => t.labels.some((l) => l === "Label_travel" || l === "Label_receipts"))).toEqual([true, true]);
    const other = await call<ThreadSummary[]>("/api/threads?mailbox=split:other");
    expect(other).toHaveLength(6);
    expect(other.flatMap((t) => t.labels)).not.toContain("IMPORTANT");
  });

  it("shows a thread only in the first split it matches", async () => {
    const { call } = await signedInApp();
    const saved = await call<SplitTab[]>("/api/splits", {
      method: "PUT",
      body: { splits: [{ name: "Important", labels: ["IMPORTANT"] }, { name: "Unread", labels: ["UNREAD"] }] },
    });
    // Six inbox threads are unread; the two important ones stay in Important.
    expect(tabs(saved)).toEqual([["Inbox", 6], ["Important", 2], ["Unread", 4]]);
    expect(saved[1]!.unread).toBe(2);
    const unread = await call<ThreadSummary[]>(`/api/threads?mailbox=split:${saved[2]!.id}`);
    expect(unread.every((t) => t.unread && !t.labels.includes("IMPORTANT"))).toBe(true);
  });

  it("follows the mail: archiving a thread takes it out of its tab", async () => {
    const { call } = await signedInApp();
    const [, important] = await call<SplitTab[]>("/api/splits", { method: "PUT", body: { splits: [{ name: "Important", labels: ["IMPORTANT"] }] } });
    const before = await call<ThreadSummary[]>(`/api/threads?mailbox=split:${important!.id}`);
    await call(`/api/threads/${before[0]!.id}/actions`, { body: { action: "archive" } });
    expect(await call<ThreadSummary[]>(`/api/threads?mailbox=split:${important!.id}`)).toHaveLength(1);
    expect(tabs(await call<SplitTab[]>("/api/splits"))).toEqual([["Inbox", 10], ["Important", 1]]);
  });

  it("keeps ids across edits, and shows nothing for a split that's gone", async () => {
    const { call } = await signedInApp();
    const first = await call<SplitTab[]>("/api/splits", { method: "PUT", body: { splits: [{ name: "Important", labels: ["IMPORTANT"] }] } });
    const renamed = await call<SplitTab[]>("/api/splits", { method: "PUT", body: { splits: [{ ...first[1], name: "VIP" }] } });
    expect(renamed[1]!.id).toBe(first[1]!.id);
    expect(renamed[1]!.name).toBe("VIP");
    expect(await call<ThreadSummary[]>("/api/threads?mailbox=split:nope")).toEqual([]);
    await call("/api/splits", { method: "PUT", body: { splits: [] } });
    expect(await call<SplitTab[]>("/api/splits")).toEqual([]);
  });

  it("puts them in another order, which decides who gets a thread that matches two", async () => {
    const { call } = await signedInApp();
    const order = (ids: unknown) => call<SplitTab[]>("/api/splits/order", { method: "PUT", body: { ids } });
    await call("/api/splits", {
      method: "PUT",
      body: { splits: [{ id: "vip", name: "Important", labels: ["IMPORTANT"] }, { id: "new", name: "Unread", labels: ["UNREAD"] }, { id: "promos", name: "Promos", labels: ["CATEGORY_PROMOTIONS"] }] },
    });
    const moved = await order(["new", "vip", "promos"]);
    expect(moved.map((t) => t.id)).toEqual(["other", "new", "vip", "promos"]);
    expect(moved.map((t) => t.labels)).toEqual([[], ["UNREAD"], ["IMPORTANT"], ["CATEGORY_PROMOTIONS"]]);
    // Both important threads are unread, so they went to Unread with the four others.
    expect(moved[1]!.count).toBe(6);
    expect(moved[2]!.count).toBe(0);
    expect(await call<SplitTab[]>("/api/splits")).toEqual(moved);
    // Ones it doesn't know are ignored, and ones left out keep their order at the end.
    expect((await order(["promos", "gone"])).map((t) => t.id)).toEqual(["other", "promos", "new", "vip"]);
    await expect(order("promos")).rejects.toThrow(/400/);
  });

  it("refuses splits without a name or with labels Tern doesn't know", async () => {
    const { call } = await signedInApp();
    await expect(call("/api/splits", { method: "PUT", body: { splits: [{ name: " ", labels: ["IMPORTANT"] }] } })).rejects.toThrow(/400/);
    await expect(call("/api/splits", { method: "PUT", body: { splits: [{ name: "X", labels: [] }] } })).rejects.toThrow(/400/);
    await expect(call("/api/splits", { method: "PUT", body: { splits: [{ name: "X", labels: ["Label_nope"] }] } })).rejects.toThrow(/doesn't know/);
    await expect(call("/api/splits", { method: "PUT", body: { splits: [{ name: "X", labels: ["INBOX"] }] } })).rejects.toThrow(/400/);
  });
});

describe("labels another mail app keeps for itself", () => {
  /** A demo inbox with Superhuman's labels: one email is in the Trips split only because of them. */
  async function withSuperhuman() {
    const { env, call } = await signedInApp();
    await call("/api/splits"); // the first request fills the demo inbox
    const db = env.DB as Db;
    for (const [id, name] of [["L1", "[Superhuman]/AI/Travel"], ["L2", "[Superhuman]"], ["L3", "[SH - AutoArchived]"], ["L4", "[News]"], ["L5", "Respond"], ["L6", "Waiting"], ["L7", "News"], ["L8", "Waiting on Dan"]] as const) {
      await upsertLabel(db, { id, name, type: "user" });
    }
    await db.prepare("UPDATE threads SET label_ids = ? WHERE id = 'demo-dinner'").bind(JSON.stringify(["INBOX", "L1"])).run();
    await db
      .prepare("INSERT INTO settings (key, value) VALUES ('splits', ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value")
      .bind(JSON.stringify([{ id: "trips", name: "Trips", labels: ["L1", "Label_travel"] }]))
      .run();
    return { db, call };
  }

  it("hides them from the apps and from agents, and nothing else", async () => {
    const { db, call } = await withSuperhuman();
    const names = (await call<Label[]>("/api/labels")).map((l) => l.name);
    expect(names.filter((n) => /superhuman|\[SH|news|respond|waiting/i.test(n))).toEqual(["News", "Waiting on Dan"]);
    const agent = await handleRpc({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "list_labels", arguments: {} } }, { db, provider: new DemoProvider(db) });
    expect(JSON.stringify(agent)).not.toContain("[Superhuman]");
    expect(JSON.stringify(agent)).not.toContain("[News]");
    expect(JSON.stringify(agent)).toContain("Waiting on Dan");
  });

  it("keeps the mail they put in a split, also after the split is edited", async () => {
    const { db, call } = await withSuperhuman();
    const [, trips] = await call<SplitTab[]>("/api/splits");
    expect(trips).toMatchObject({ name: "Trips", labels: ["Label_travel"], count: 2 });

    const [, edited] = await call<SplitTab[]>("/api/splits", { method: "PUT", body: { splits: [{ ...trips, name: "Travel", labels: ["Label_travel", "Label_receipts"] }] } });
    expect(edited).toMatchObject({ id: "trips", name: "Travel", labels: ["Label_travel", "Label_receipts"] });
    expect((await getSplits(db))[0]!.labels).toContain("L1");
    expect((await call<ThreadSummary[]>("/api/threads?mailbox=split:trips")).map((t) => t.id)).toContain("demo-dinner");

    // Taking off every label you can see isn't a split any more.
    await expect(call("/api/splits", { method: "PUT", body: { splits: [{ id: "trips", name: "Travel", labels: [] }] } })).rejects.toThrow(/400/);
    // A new split doesn't get them.
    await call("/api/splits", { method: "PUT", body: { splits: [{ name: "Other", labels: ["Label_travel"] }] } });
    expect((await getSplits(db))[0]!.labels).toEqual(["Label_travel"]);
  });

  it("keeps them when the splits change order", async () => {
    const { db, call } = await withSuperhuman();
    const [, trips] = await call<SplitTab[]>("/api/splits");
    await call("/api/splits", { method: "PUT", body: { splits: [trips, { id: "vip", name: "Important", labels: ["IMPORTANT"] }] } });
    await call("/api/splits/order", { method: "PUT", body: { ids: ["vip", "trips"] } });
    expect((await getSplits(db)).map((s) => s.id)).toEqual(["vip", "trips"]);
    expect((await getSplits(db))[1]!.labels).toContain("L1");
  });

  it("can still rename a split made only of them", async () => {
    const { db, call } = await withSuperhuman();
    await db.prepare("UPDATE settings SET value = ? WHERE key = 'splits'").bind(JSON.stringify([{ id: "trips", name: "Trips", labels: ["L1"] }])).run();
    const [, renamed] = await call<SplitTab[]>("/api/splits", { method: "PUT", body: { splits: [{ id: "trips", name: "Away", labels: [] }] } });
    expect(renamed).toMatchObject({ name: "Away", count: 1 });
  });
});

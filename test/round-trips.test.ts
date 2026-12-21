import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { SplitTab, ThreadSummary } from "../src/shared/types";
import type { Db, Stmt } from "../src/worker/db";
import { getThreadRow, listThreads, upsertLabel } from "../src/worker/db";
import { seedDemo } from "../src/worker/demo";
import type { Env } from "../src/worker/env";
import { GmailClient } from "../src/worker/gmail";
import * as mailbox from "../src/worker/mailbox";
import { DemoProvider } from "../src/worker/provider";
import { listSplitTabs, saveSplits } from "../src/worker/splits";
import { syncGmail } from "../src/worker/sync";
import { signedInApp } from "./api";
import { fakeGmail, gmailThread } from "./fake-gmail";
import { makeDb } from "./sqlite-db";

/** How much database work common requests do, so a change that adds more shows up here. */

/** The same database, noting every statement prepared and the most values bound to one. */
function watched(db: Db) {
  const seen = { sql: [] as string[], maxBinds: 0 };
  const wrap = (s: Stmt): Stmt =>
    Object.assign(Object.create(s) as Stmt, {
      ...s,
      bind: (...values: unknown[]) => {
        seen.maxBinds = Math.max(seen.maxBinds, values.length);
        return s.bind(...values);
      },
    });
  const watching: Db = {
    prepare: (sql) => {
      seen.sql.push(sql);
      return wrap(db.prepare(sql));
    },
    batch: (stmts) => db.batch(stmts),
  };
  return { db: watching, seen, writes: () => seen.sql.filter((s) => !/^\s*SELECT/i.test(s)) };
}

let db: Db;
beforeEach(() => {
  db = makeDb();
});
afterEach(() => vi.unstubAllGlobals());

describe("split tab counts", () => {
  it("takes one query for the settings and one for every tab, within D1's 100 values", async () => {
    await seedDemo(db);
    // The most a person can set up: 8 splits of 10 labels each.
    const splits = Array.from({ length: 8 }, (_, s) => ({ name: `S${s}`, labels: Array.from({ length: 10 }, (_, l) => `Label_${s}_${l}`) }));
    for (const id of splits.flatMap((s) => s.labels)) await upsertLabel(db, { id, name: id, type: "user" });
    splits[3]!.labels[9] = "IMPORTANT";
    splits[5]!.labels[9] = "UNREAD";
    await saveSplits(db, splits);

    const w = watched(db);
    const tabs = await listSplitTabs(w.db);
    expect(w.seen.sql).toHaveLength(2);
    expect(w.seen.maxBinds).toBeLessThanOrEqual(100);

    // Each count agrees with the list the tab opens.
    for (const tab of tabs) {
      const list = await listThreads(db, { mailbox: `split:${tab.id}` as `split:${string}` });
      expect([tab.name, tab.count, tab.unread]).toEqual([tab.name, list.length, list.filter((t) => t.unread).length]);
    }
    expect(tabs.reduce((n, t) => n + t.count, 0)).toBe(12);
  });

  it("counts zero, not nothing, when the inbox is empty", async () => {
    await upsertLabel(db, { id: "IMPORTANT", name: "Important", type: "system" });
    await saveSplits(db, [{ name: "Important", labels: ["IMPORTANT"] }]);
    expect((await listSplitTabs(db)).map((t: SplitTab) => [t.count, t.unread])).toEqual([[0, 0], [0, 0]]);
  });
});

describe("changing a thread", () => {
  it("writes the thread and the log, not every message in the thread", async () => {
    await seedDemo(db);
    const w = watched(db);
    await mailbox.archive({ db: w.db, provider: new DemoProvider(w.db), actor: "human" }, "demo-project");
    expect((await getThreadRow(db, "demo-project"))!.inInbox).toBe(false);
    expect(w.writes().filter((s) => /messages/.test(s))).toEqual([]);
    expect(w.writes()).toHaveLength(2);
  });
});

describe("closing a draft's undo", () => {
  it("touches only that draft's entry, and finds it by date", async () => {
    await seedDemo(db);
    const w = watched(db);
    const ctx: mailbox.Ctx = { db: w.db, provider: new DemoProvider(w.db), actor: "human" };
    const kept = await mailbox.createDraft(ctx, { threadId: "demo-dinner", body: "One" });
    const gone = await mailbox.createDraft(ctx, { threadId: "demo-dinner", body: "Two" });
    await mailbox.discardDraft(ctx, gone.id);
    const undo = Object.fromEntries(
      (await mailbox.listActions(db)).filter((a) => a.kind === "draft").map((a) => [String(a.params.draftId), a.canUndo]),
    );
    expect(undo).toEqual({ [kept.id]: true, [gone.id]: false });

    const update = w.seen.sql.find((s) => s.includes("SET undo = NULL"))!;
    const { results } = await db.prepare(`EXPLAIN QUERY PLAN ${update}`).bind(gone.id, gone.id).all<{ detail: string }>();
    expect(results.map((r) => r.detail).join("\n")).toContain("actions_recent (created_at>?)");
  });
});

describe("with a Gmail account", () => {
  const env = { GOOGLE_CLIENT_ID: "id", GOOGLE_CLIENT_SECRET: "secret" } as Env;

  it("a sync that finds nothing new writes only when it ran", async () => {
    await db.prepare("INSERT INTO account (id, email, refresh_token) VALUES (1, 'you@example.com', 'rt')").run();
    const client = new GmailClient(env, db, fakeGmail({ threads: { a: gmailThread("a", ["INBOX"]) } }).impl);
    await syncGmail(env, db, client); // the first sync
    await syncGmail(env, db, client); // moves on to the latest history
    const w = watched(db);
    await syncGmail(env, w.db, client);
    expect(w.writes()).toEqual([expect.stringContaining("last_sync_at")]);
  });

  it("asks Gmail for a full search but not for one while typing", async () => {
    const { env: demo, call } = await signedInApp();
    const gmail = fakeGmail({ threads: {}, search: {} });
    vi.stubGlobal("fetch", gmail.impl);
    await (demo.DB as Db).prepare("UPDATE account SET refresh_token = 'rt'").run();
    demo.DEMO_MODE = "false";

    const quick = await call<ThreadSummary[]>("/api/threads?mailbox=all&q=dinner&local=1");
    expect(quick.map((t) => t.id)).toContain("demo-dinner");
    expect(gmail.calls).toEqual([]);

    const full = await call<ThreadSummary[]>("/api/threads?mailbox=all&q=dinner");
    expect(full.map((t) => t.id)).toEqual(quick.map((t) => t.id));
    expect(gmail.calls).toContain("GET /gmail/v1/users/me/threads");
  });
});

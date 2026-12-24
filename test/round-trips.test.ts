import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Home, RecentMail, SplitTab, ThreadDetail, ThreadSummary } from "../src/shared/types";
import type { Db, Stmt } from "../src/worker/db";
import { askOne, getThreadRow, listThreads, relabel, upsertLabel } from "../src/worker/db";
import { seedDemo } from "../src/worker/demo";
import type { Env } from "../src/worker/env";
import { GmailClient } from "../src/worker/gmail";
import { syncAndSort } from "../src/worker/index";
import * as mailbox from "../src/worker/mailbox";
import { DemoProvider } from "../src/worker/provider";
import { getSorterSettings, runSorter } from "../src/worker/sorter";
import { listSplitTabs, saveSplits } from "../src/worker/splits";
import { syncGmail } from "../src/worker/sync";
import { request, signedInApp } from "./api";
import { fakeGmail, gmailThread } from "./fake-gmail";
import { makeDb } from "./sqlite-db";

const env = { GOOGLE_CLIENT_ID: "id", GOOGLE_CLIENT_SECRET: "secret" } as Env;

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
    account: db.account,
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

describe("trips to the database", () => {
  /** The same database, counting the trips that went to it and noting what they asked. */
  function counted(db: Db) {
    const trips: string[][] = [];
    const inner = new Map<Stmt, { stmt: Stmt; sql: string }>();
    const wrap = (stmt: Stmt, sql: string): Stmt => {
      const one = <T>(go: () => T) => (trips.push([sql]), go());
      const outer: Stmt = {
        bind: (...values) => wrap(stmt.bind(...values), sql),
        first: () => one(() => stmt.first()) as never,
        all: () => one(() => stmt.all()) as never,
        run: () => one(() => stmt.run()),
      };
      inner.set(outer, { stmt, sql });
      return outer;
    };
    const counting: Db = {
      account: db.account,
      prepare: (sql) => wrap(db.prepare(sql), sql),
      batch: (stmts) => {
        const all = stmts.map((s) => inner.get(s)!);
        trips.push(all.map((s) => s.sql));
        return db.batch(all.map((s) => s.stmt));
      },
    };
    return { db: counting, trips };
  }

  /** A signed-in app on a server with splits, and the trips each of its calls makes. */
  async function app() {
    const signedIn = await signedInApp();
    const raw = signedIn.env.DB as Db;
    await saveSplits(raw, [{ name: "Travel", labels: ["Label_travel"] }, { name: "Starred", labels: ["STARRED"] }]);
    const c = counted(raw);
    signedIn.env.DB = c.db;
    const get = (path: string, tag?: string, headers: Record<string, string> = {}) =>
      request(signedIn.env, path, { headers: { authorization: `Bearer ${signedIn.token}`, "x-tern-marks": "2", ...(tag ? { "if-none-match": tag } : {}), ...headers } });
    await get("/api/changes"); // checks the session, which then holds for a minute
    c.trips.length = 0;
    return { ...signedIn, ...c, get };
  }

  it("shows a whole window in two, the same as asking for each part", async () => {
    const { call, get, trips } = await app();
    await call("/api/drafts", { body: { to: "sam@example.net", subject: "Hi", body: "One" } });
    trips.length = 0;
    const res = await get("/api/home?mailbox=snoozed");
    const home = (await res.json()) as Home;
    expect(trips).toHaveLength(2);

    expect(Object.keys(home.lists)).toEqual(["split:other", ...home.splits.slice(1).map((s) => `split:${s.id}`), "snoozed"]);
    for (const [box, list] of Object.entries(home.lists)) expect(list).toEqual(await call(`/api/threads?mailbox=${box}`));
    expect(home.splits).toEqual(await call("/api/splits"));
    expect(home.sections).toEqual(await call("/api/sections"));
    expect(home.account).toEqual(await call("/api/me"));
    expect(home.drafts).toEqual(await call("/api/drafts"));
    expect(home.drafts).toHaveLength(1);
    expect(home.scheduled).toEqual([]);
    expect(home.agentActions).toEqual(await call("/api/actions?actor=agent"));
    expect(home.labels).toEqual(await call("/api/labels"));
    expect(home.signature).toEqual(await call("/api/signature"));
    expect(home.changes).toEqual(await call("/api/changes"));
    expect(await call("/api/counts")).toEqual({ changes: home.changes, sections: home.sections, splits: home.splits });
  });

  it("counts an email in its tab only, not under its label too", async () => {
    const { call, get, db } = await app();
    const travel = async () => {
      const home = (await (await get("/api/home")).json()) as Home;
      return [home.sections.find((s) => s.name === "Travel"), home.splits.find((s) => s.name === "Travel")?.count];
    };
    // Still named, for the label on each email.
    expect(await travel()).toEqual([{ id: "label:Label_travel", name: "Travel", count: 0, unread: 0 }, 1]);

    await saveSplits(db, []);
    expect(await travel()).toEqual([{ id: "label:Label_travel", name: "Travel", count: 1, unread: 0 }, undefined]);
    expect(await call("/api/sections")).toContainEqual({ id: "label:Label_travel", name: "Travel", count: 1, unread: 0 });
  });

  it("sends the window again only when something in it changed", async () => {
    const { call, get, db } = await app();
    const tag = (await get("/api/home")).headers.get("etag")!;
    await db.prepare("UPDATE account SET last_sync_at = 5").run();
    const same = await get("/api/home", tag);
    expect([same.status, await same.text()]).toEqual([304, ""]);
    await call("/api/threads/demo-dinner/actions", { body: { action: "star" } });
    expect((await get("/api/home", tag)).status).toBe(200);
  });

  it("answers an app that has the thread without reading its emails", async () => {
    const { call, get, db, trips } = await app();
    const first = await get("/api/threads/demo-project");
    const tag = first.headers.get("etag")!;
    expect(((await first.json()) as ThreadDetail).messages.length).toBeGreaterThan(1);
    expect(trips).toHaveLength(1);

    trips.length = 0;
    expect((await get("/api/threads/demo-project", tag)).status).toBe(304);
    expect(trips).toHaveLength(1);
    expect(trips.flat().filter((sql) => /m\.\*|body_/.test(sql))).toEqual([]);

    // A label, an open and another email each make it a new version.
    await call("/api/threads/demo-project/actions", { body: { action: "star" } });
    const starred = await get("/api/threads/demo-project", tag);
    expect(starred.status).toBe(200);
    const id = ((await starred.json()) as ThreadDetail).messages[0]!.id;
    // The emails are still the same, so an app that can fill them in itself doesn't get them again.
    trips.length = 0;
    const partial = await get("/api/threads/demo-project", tag, { "x-tern-partial": "1" });
    expect(trips).toHaveLength(1);
    expect(partial.headers.get("etag")).toBe(starred.headers.get("etag"));
    const rest = (await partial.json()) as ThreadDetail;
    expect(rest).toMatchObject({ id: "demo-project", starred: true });
    expect(rest.messages).toBeUndefined();
    await db.prepare("INSERT INTO opens (token, message_id, sent_at, open_count) VALUES ('t', ?, 1, 1)").bind(id).run();
    const opened = await get("/api/threads/demo-project", starred.headers.get("etag")!, { "x-tern-partial": "1" });
    expect(((await opened.json()) as ThreadDetail).messages[0]!.readStatus).toMatchObject({ opens: 1 });
    expect((await get("/api/threads/gone", tag)).status).toBe(404);
  });

  it("changes a thread in one trip to read it and one to write it", async () => {
    const { call, trips } = await app();
    const done = await call<{ thread: ThreadSummary }>("/api/threads/demo-project/actions", { body: { action: "archive" } });
    expect(done.thread).toMatchObject({ id: "demo-project", inInbox: false });
    expect(trips).toHaveLength(2);
    trips.length = 0;
    const [action] = await call<{ id: number }[]>("/api/actions");
    trips.length = 0;
    await call(`/api/actions/${action!.id}/undo`, { method: "POST" });
    expect(trips).toHaveLength(2);
    expect((await call<ThreadDetail>("/api/threads/demo-project")).inInbox).toBe(true);
  });

  it("copies recent mail in one, naming each thread once", async () => {
    const { call, trips } = await app();
    const recent = await call<RecentMail>("/api/recent");
    expect(trips).toHaveLength(1);
    expect(new Set(recent.threads.map((t) => t.id)).size).toBe(recent.threads.length);
    const byId = new Map(recent.threads.map((t) => [t.id, t]));
    for (const box of ["starred", "snoozed", "sent"]) {
      expect(recent.lists[box]!.map((id) => byId.get(id))).toEqual(await call(`/api/threads?mailbox=${box}`));
    }
    expect(recent.threads.length).toBeGreaterThanOrEqual((await call<ThreadSummary[]>("/api/threads?mailbox=all")).length);
  });

  it("runs a sync that finds nothing new in six", async () => {
    await db.prepare("INSERT INTO account (id, email, refresh_token) VALUES (1, 'you@example.com', 'rt')").run();
    const c = counted(db);
    const on = { ...env, DB: c.db } as unknown as Env;
    const client = new GmailClient(on, c.db, fakeGmail({ threads: { a: gmailThread("a", ["INBOX"]) } }).impl);
    await syncAndSort(on, c.db, client);
    await syncAndSort(on, c.db, client);
    c.trips.length = 0;
    expect(await syncAndSort(on, c.db, client)).toMatchObject({ fetched: 0 });
    expect(c.trips.length).toBeLessThanOrEqual(6);
  });

  it("reads lists by their indexes", async () => {
    const plan = async (sql: string) =>
      (await db.prepare(`EXPLAIN QUERY PLAN ${sql}`).all<{ detail: string }>()).results.map((r) => r.detail).join("; ");
    const seen: string[] = [];
    const watching: Db = { ...db, prepare: (sql) => (seen.push(sql), db.prepare(sql)) };
    for (const mailbox of ["starred", "all", "sent"] as const) await listThreads(watching, { mailbox });
    const plans = await Promise.all(seen.map(plan));
    expect(plans[0]).toContain("threads_starred");
    for (const p of plans.slice(1)) expect(p).toContain("threads_recent");
    for (const p of plans) expect(p).not.toContain("TEMP B-TREE");
  });

  it("looks for mail to sort without going through the labels for every thread", async () => {
    const seen: string[] = [];
    const watching: Db = { ...db, prepare: (sql) => (seen.push(sql), db.prepare(sql)) };
    await runSorter(watching, new DemoProvider(db), null, { settings: { ...(await getSorterSettings(db)), enabled: true } });
    const query = seen.find((sql) => sql.includes("sorted_at IS NULL"))!;
    const plan = (await db.prepare(`EXPLAIN QUERY PLAN ${query}`).all<{ detail: string }>()).results.map((r) => r.detail).join("; ");
    expect(plan).toContain("threads_unsorted");
    expect(plan).not.toContain("CORRELATED");
  });
});

describe("changing labels", () => {
  it("keeps a change that came in after the thread was read", async () => {
    await seedDemo(db);
    const provider = new DemoProvider(db);
    // While Gmail hears about the archive, a star lands.
    provider.modifyThread = async () => {
      await askOne(db, relabel(db, "demo-dinner", ["STARRED"], []));
    };
    const { thread } = await mailbox.archive({ db, provider, actor: "human" }, "demo-dinner");
    expect(thread).toMatchObject({ inInbox: false, starred: true });
    expect(thread.labels).toContain("STARRED");
    expect(thread.labels).not.toContain("INBOX");
    // Adding what is there and removing what isn't changes nothing.
    expect(await askOne(db, relabel(db, "demo-dinner", ["STARRED"], ["INBOX"]))).toEqual(thread);
    expect(await askOne(db, relabel(db, "nope", ["STARRED"], []))).toBeNull();
  });
});

describe("changing a thread", () => {
  it("writes the thread and the log, not every message in the thread", async () => {
    await seedDemo(db);
    const w = watched(db);
    await mailbox.archive({ db: w.db, provider: new DemoProvider(w.db), actor: "human" }, "demo-project");
    expect((await getThreadRow(db, "demo-project"))!.inInbox).toBe(false);
    expect(w.writes().filter((s) => /(INTO|UPDATE|DELETE FROM) messages/.test(s))).toEqual([]);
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
    expect(results.map((r) => r.detail).join("\n")).toContain("actions_recent (account_id=? AND created_at>?)");
  });
});

describe("with a Gmail account", () => {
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

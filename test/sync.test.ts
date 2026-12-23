import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Db } from "../src/worker/db";
import { getAccount, getThreadRow } from "../src/worker/db";
import type { Env } from "../src/worker/env";
import { GmailClient, GmailError } from "../src/worker/gmail";
import { fillAttachments, PRIORITY_QUERY, RECENT_QUERY, refreshThread, syncGmail, THREADS_PER_RUN } from "../src/worker/sync";
import { signedInApp } from "./api";
import { fakeGmail, gmailThread } from "./fake-gmail";
import { makeDb } from "./sqlite-db";

const env = { GOOGLE_CLIENT_ID: "id", GOOGLE_CLIENT_SECRET: "secret" } as Env;

let db: Db;
beforeEach(async () => {
  db = makeDb();
  await db.prepare("INSERT INTO account (id, email, refresh_token) VALUES (1, 'you@example.com', 'rt')").run();
});

describe("syncGmail", () => {
  it("does a first sync in batches that fit Cloudflare's request limits", async () => {
    const threads = Object.fromEntries(Array.from({ length: 50 }, (_, i) => [`t${i}`, gmailThread(`t${i}`, ["INBOX"])]));
    const gmail = fakeGmail({ threads });
    const client = new GmailClient(env, db, gmail.impl);

    const first = await syncGmail(env, db, client);
    expect(first.fullResync).toBe(true);
    expect(first.fetched).toBe(THREADS_PER_RUN);
    expect(first.remaining).toBe(50 - THREADS_PER_RUN);
    expect((await getAccount(db))!.history_id).toBe("100");

    const second = await syncGmail(env, db, client);
    expect(second.remaining).toBe(0);
    expect((await getThreadRow(db, "t49"))!.inInbox).toBe(true);
  });

  it("follows history, refetches changed threads and drops deleted ones", async () => {
    const state = { threads: { a: gmailThread("a", ["INBOX"]), b: gmailThread("b", ["INBOX"]) } as Record<string, ReturnType<typeof gmailThread>>, history: [] as string[] };
    const client = new GmailClient(env, db, fakeGmail(state).impl);
    await syncGmail(env, db, client);

    state.threads.a = gmailThread("a", ["INBOX", "STARRED"], "Changed");
    delete state.threads.b;
    state.history = ["a", "b"];
    await syncGmail(env, db, client);
    expect((await getThreadRow(db, "a"))!).toMatchObject({ subject: "Changed", starred: true });
    expect(await getThreadRow(db, "b")).toBeNull();
    expect((await getAccount(db))!.history_id).toBe("200");
  });

  it("asks for labels alone when only labels changed", async () => {
    const state = { threads: { a: gmailThread("a", ["INBOX", "UNREAD"]) } as Record<string, ReturnType<typeof gmailThread>>, history: [] as object[] };
    const gmail = fakeGmail(state);
    const client = new GmailClient(env, db, gmail.impl);
    await syncGmail(env, db, client);
    const relabeled = (id: string) => ({ messages: [{ id: `${id}-m`, threadId: id }], labelsAdded: [{ message: { id: `${id}-m`, threadId: id } }] });
    const fetches = () => gmail.calls.filter((c) => c.includes("/threads/"));

    gmail.calls.length = 0;
    state.threads.a = gmailThread("a", ["INBOX", "STARRED"]);
    state.history = [relabeled("a")];
    await syncGmail(env, db, client);
    expect(fetches()).toEqual(["GET /gmail/v1/users/me/threads/a minimal"]);
    expect((await getThreadRow(db, "a"))!).toMatchObject({ starred: true, unread: false, inInbox: true, subject: "Subject a" });
    expect(await db.prepare("SELECT label_ids, body_text FROM messages").first()).toEqual({ label_ids: '["INBOX","STARRED"]', body_text: "body" });

    // A thread Tern doesn't have, and one that has another email since, need reading in full.
    gmail.calls.length = 0;
    state.threads.b = gmailThread("b", ["STARRED"]);
    state.threads.a = { ...state.threads.a, messages: [...state.threads.a.messages, { ...gmailThread("a", ["INBOX"]).messages[0]!, id: "a-2" }] };
    state.history = [relabeled("a"), relabeled("b")];
    await syncGmail(env, db, client);
    expect(fetches()).toContain("GET /gmail/v1/users/me/threads/b");
    expect((await getThreadRow(db, "b"))!.starred).toBe(true);
    expect((await getThreadRow(db, "a"))!.messageCount).toBe(2);

    // New mail that also changes labels is read in full at once.
    gmail.calls.length = 0;
    state.history = [relabeled("a"), { messagesAdded: [{ message: { id: "a-2", threadId: "a" } }] }];
    await syncGmail(env, db, client);
    expect(fetches()).toEqual(["GET /gmail/v1/users/me/threads/a"]);
  });

  it("follows the history again when a thread in it couldn't be read", async () => {
    const state = { threads: { a: gmailThread("a", ["INBOX"]) } as Record<string, ReturnType<typeof gmailThread>>, history: [] as string[] };
    const fake = fakeGmail(state);
    let down = false;
    const client = new GmailClient(env, db, (async (input: RequestInfo | URL, init?: RequestInit) =>
      down && String(input).includes("/threads/a") ? new Response("{}", { status: 500 }) : fake.impl(input, init)) as typeof fetch);
    await syncGmail(env, db, client);
    state.threads.a = gmailThread("a", ["INBOX"], "Changed");
    state.threads.a.messages[0]!.id = "a-2";
    state.history = ["a"];
    down = true;
    await expect(syncGmail(env, db, client)).rejects.toThrow();
    state.history = [];
    down = false;
    await syncGmail(env, db, client);
    expect((await getThreadRow(db, "a"))!.subject).toBe("Changed");
  });

  it("starts over when Gmail no longer has the history", async () => {
    const state = { threads: { a: gmailThread("a", ["INBOX"]) }, historyGone: false };
    const client = new GmailClient(env, db, fakeGmail(state).impl);
    await syncGmail(env, db, client);
    state.historyGone = true;
    const res = await syncGmail(env, db, client);
    expect(res.fullResync).toBe(true);
  });

  it("ends a snooze early when new mail lands in the inbox", async () => {
    const state = { threads: { a: gmailThread("a", ["Label_snooze"]) } };
    await db.prepare("INSERT INTO labels (id, name, type) VALUES ('Label_snooze', 'Tern/Snoozed', 'user')").run();
    const gmail = fakeGmail(state);
    const client = new GmailClient(env, db, gmail.impl);
    await syncGmail(env, db, client);
    await db.prepare("UPDATE threads SET snoozed_until = ? WHERE id = 'a'").bind(Date.now() + 60_000).run();

    state.threads.a = gmailThread("a", ["INBOX", "Label_snooze"]);
    await db.prepare("UPDATE account SET history_id = NULL").run();
    await syncGmail(env, db, client);
    const t = (await getThreadRow(db, "a"))!;
    expect(t.snoozedUntil).toBeNull();
    expect(t.labels).not.toContain("Label_snooze");
    expect(gmail.calls).toContain("POST /gmail/v1/users/me/threads/a/modify");
  });
});

describe("GmailClient's default fetch", () => {
  afterEach(() => vi.unstubAllGlobals());

  it("calls the global fetch the way the Workers runtime requires", async () => {
    // Workers throw "Illegal invocation" when fetch is called with another object as `this`.
    const fake = fakeGmail({ threads: { a: gmailThread("a", ["INBOX"]) } });
    vi.stubGlobal("fetch", function (this: unknown, input: RequestInfo | URL, init?: RequestInit) {
      if (this !== undefined && this !== globalThis) throw new TypeError("Illegal invocation");
      return fake.impl(input, init);
    });
    const res = await syncGmail(env, db);
    expect(res.fetched).toBe(1);
  });
});

describe("syncGmail's inbox and starred coverage", () => {
  it("queues every inbox and starred thread before recent mail", async () => {
    const recent = Array.from({ length: 60 }, (_, i) => `r${i}`);
    const kept = ["inbox-old", "starred-old"];
    const threads = Object.fromEntries([...recent, ...kept].map((id) => [id, gmailThread(id, id === "inbox-old" ? ["INBOX"] : ["STARRED"])]));
    const client = new GmailClient(env, db, fakeGmail({ threads, search: { [PRIORITY_QUERY]: kept, [RECENT_QUERY]: recent } }).impl);

    await syncGmail(env, db, client);
    expect((await getThreadRow(db, "inbox-old"))!.inInbox).toBe(true);
    expect((await getThreadRow(db, "starred-old"))!.starred).toBe(true);
  });

  it("leaves a thread alone when Gmail's copy matches what's stored", async () => {
    const state = { threads: { a: gmailThread("a", ["INBOX", "UNREAD"]) } };
    const client = new GmailClient(env, db, fakeGmail(state).impl);
    expect(await refreshThread(client, db, "a")).toBe(true);
    expect(await refreshThread(client, db, "a")).toBe(false);

    state.threads.a = gmailThread("a", ["INBOX"]);
    expect(await refreshThread(client, db, "a")).toBe(true);
    expect((await getThreadRow(db, "a"))!.unread).toBe(false);
  });

  it("catches up an account that synced before, once", async () => {
    const state = {
      threads: { a: gmailThread("a", ["INBOX"]), missed: gmailThread("missed", ["STARRED"]) },
      search: { [PRIORITY_QUERY]: ["a", "missed"] } as Record<string, string[]>,
    };
    const gmail = fakeGmail(state);
    const client = new GmailClient(env, db, gmail.impl);
    await refreshThread(client, db, "a");
    await db.prepare("UPDATE account SET history_id = '100'").run();

    await syncGmail(env, db, client);
    expect((await getThreadRow(db, "missed"))!.starred).toBe(true);

    gmail.calls.length = 0;
    await syncGmail(env, db, client);
    expect(gmail.calls).not.toContain("GET /gmail/v1/users/me/threads");
  });
});

describe("Gmail's limit per minute", () => {
  const refusal = (reason: string, message: string) =>
    (async () => new Response(JSON.stringify({ error: { code: 403, message, errors: [{ reason }] } }), { status: 403 })) as unknown as typeof fetch;
  /** Twelve threads stored before Tern kept attachments, t11 the newest. */
  const oldMail = async () => {
    const threads = Object.fromEntries(Array.from({ length: 12 }, (_, i) => [`t${i}`, gmailThread(`t${i}`, ["INBOX"], `Subject ${i}`, 1_700_000_000_000 + i)]));
    const gmail = fakeGmail({ threads });
    const client = new GmailClient(env, db, gmail.impl);
    await syncGmail(env, db, client);
    await db.prepare("UPDATE messages SET attachments = NULL").run();
    gmail.calls.length = 0;
    return { ...gmail, client };
  };

  beforeEach(async () => {
    await db.prepare("UPDATE account SET access_token = 'at', access_expires_at = ?").bind(Date.now() + 3_600_000).run();
  });
  afterEach(() => vi.unstubAllGlobals());

  it("reads as busy, not as a missing permission", async () => {
    const busy = new GmailClient(env, db, refusal("rateLimitExceeded", "Quota exceeded for quota metric 'Queries'"));
    await expect(busy.getThread("a")).rejects.toMatchObject({ status: 429, message: "Google asked Tern to slow down. Try again in a minute." });
    const forbidden = new GmailClient(env, db, refusal("insufficientPermissions", "Insufficient Permission"));
    await expect(forbidden.getThread("a")).rejects.toMatchObject({ status: 403 });
    await expect(forbidden.getThread("a")).rejects.toBeInstanceOf(GmailError);
  });

  it("reaches the apps as something to try again, in plain words", async () => {
    const app = await signedInApp();
    const [thread] = await app.call<{ id: string }[]>("/api/threads?mailbox=inbox");
    app.env.DEMO_MODE = "false";
    await (app.env.DB as Db)
      .prepare("INSERT INTO account (id, email, refresh_token, access_token, access_expires_at) VALUES (1, 'you@example.com', 'rt', 'at', ?1) ON CONFLICT (id) DO UPDATE SET refresh_token = 'rt', access_token = 'at', access_expires_at = ?1")
      .bind(Date.now() + 3_600_000)
      .run();
    vi.stubGlobal("fetch", refusal("rateLimitExceeded", "Quota exceeded"));
    await expect(app.call(`/api/threads/${thread!.id}/actions`, { body: { action: "archive" } })).rejects.toThrow(/returned 503: .*asked Tern to slow down/);
  });

  it("isn't spent by an app reading mail whose attachments are known", async () => {
    const app = await signedInApp();
    const [thread] = await app.call<{ id: string }[]>("/api/threads?mailbox=inbox");
    app.env.DEMO_MODE = "false";
    const google = vi.fn();
    vi.stubGlobal("fetch", google);
    await app.call(`/api/threads/${thread!.id}`);
    expect(google).not.toHaveBeenCalled();
  });

  it("is kept to while old mail gets its attachments, newest first", async () => {
    const { client, calls } = await oldMail();
    expect(await fillAttachments(db, client, THREADS_PER_RUN)).toBe(10);
    expect(calls[0]).toMatch(/t11$/);
    expect(await fillAttachments(db, client, THREADS_PER_RUN)).toBe(2);
    expect(await db.prepare("SELECT COUNT(*) AS n FROM messages WHERE attachments IS NULL").first()).toEqual({ n: 0 });
    // Once done, it's done for good.
    expect(await fillAttachments(db, client, THREADS_PER_RUN)).toBe(0);
    expect(calls).toHaveLength(12);
  });

  it("leaves old mail for later when sync used up the run", async () => {
    const { client, calls } = await oldMail();
    expect(await fillAttachments(db, client, 0)).toBe(0);
    expect(calls).toEqual([]);
  });
});

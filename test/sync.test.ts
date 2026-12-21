import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Db } from "../src/worker/db";
import { getAccount, getThreadRow } from "../src/worker/db";
import type { Env } from "../src/worker/env";
import { GmailClient } from "../src/worker/gmail";
import { toBase64Url } from "../src/worker/mime";
import { syncGmail, THREADS_PER_RUN } from "../src/worker/sync";
import { makeDb } from "./sqlite-db";

const env = { GOOGLE_CLIENT_ID: "id", GOOGLE_CLIENT_SECRET: "secret" } as Env;

function gmailThread(id: string, labels: string[], subject = `Subject ${id}`) {
  return {
    id,
    messages: [
      {
        id: `${id}-m`,
        threadId: id,
        labelIds: labels,
        snippet: "hello",
        internalDate: String(1_700_000_000_000),
        payload: {
          mimeType: "text/plain",
          headers: [
            { name: "From", value: "A Sender <a@example.org>" },
            { name: "Subject", value: subject },
          ],
          body: { data: toBase64Url("body") },
        },
      },
    ],
  };
}

/** A fake Gmail that serves a fixed set of threads and one page of history. */
function fakeGmail(state: { threads: Record<string, ReturnType<typeof gmailThread>>; history?: string[]; historyGone?: boolean }) {
  const calls: string[] = [];
  const impl = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input));
    calls.push(`${init?.method ?? "GET"} ${url.pathname}`);
    const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
    if (url.hostname === "oauth2.googleapis.com") return json({ access_token: "at", expires_in: 3600 });
    const path = url.pathname.replace("/gmail/v1/users/me", "");
    if (path === "/profile") return json({ emailAddress: "you@example.com", historyId: "100" });
    if (path === "/labels") return json({ labels: [{ id: "INBOX", name: "INBOX", type: "system" }] });
    if (path === "/threads") return json({ threads: Object.keys(state.threads).map((id) => ({ id })) });
    if (path === "/history") {
      if (state.historyGone) return json({ error: "gone" }, 404);
      return json({ historyId: "200", history: (state.history ?? []).map((t, i) => ({ id: String(i), messages: [{ id: "x", threadId: t }] })) });
    }
    if (/^\/threads\/[^/]+\/modify$/.test(path)) return json({ id: "ok" });
    const m = path.match(/^\/threads\/([^/]+)$/);
    if (m) {
      const t = state.threads[decodeURIComponent(m[1]!)];
      return t ? json(t) : json({ error: "not found" }, 404);
    }
    return json({ error: `unexpected ${path}` }, 500);
  }) as typeof fetch;
  return { impl, calls };
}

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

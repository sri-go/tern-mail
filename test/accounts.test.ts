import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { ActionRecord, Changes, Contact, Draft, Home, Label, ThreadDetail, ThreadSummary } from "../src/shared/types";
import { MAX_ACCOUNTS, removeAccount } from "../src/worker/accounts";
import type { Db } from "../src/worker/db";
import { forAccount, getAccount, getSetting, listLabels, listThreads, setSetting, upsertLabel, upsertThread } from "../src/worker/db";
import { syncAccounts } from "../src/worker/index";
import { pushedAccounts } from "../src/worker/push";
import { challengeFor, demoEnv, request, signedInApp } from "./api";
import { fakeGmail, gmailThread } from "./fake-gmail";
import { makeDb, MIGRATIONS } from "./sqlite-db";

/** Several Gmail accounts in one Tern: each one's mail stays its own. */

afterEach(() => vi.unstubAllGlobals());

const GMAIL = "https://www.googleapis.com/auth/gmail.modify";

type Init = { method?: string; body?: unknown };

/** A signed-in app that can speak for any account. */
async function app(env = demoEnv()) {
  const { token } = await signedInApp(env);
  const send = (account: number | string | null, path: string, init: Init = {}) =>
    request(env, path, {
      method: init.method ?? (init.body === undefined ? "GET" : "POST"),
      headers: { authorization: `Bearer ${token}`, "x-tern": "1", "x-tern-marks": "2", ...(account === null ? {} : { "x-tern-account": String(account) }) },
      body: init.body === undefined ? undefined : JSON.stringify(init.body),
    });
  const as = async <T = unknown>(account: number, path: string, init?: Init): Promise<T> => {
    const r = await send(account, path, init);
    if (!r.ok) throw new Error(`${path} returned ${r.status}: ${await r.text()}`);
    return (await r.json()) as T;
  };
  return { env, db: env.DB as Db, token, send, as };
}

/** The demo with its second account added the way the apps do it. */
async function twoAccounts() {
  const a = await app();
  const { link } = await a.as<{ link: string }>(1, "/api/accounts/link", { method: "POST" });
  const res = await request(a.env, `/auth/login?link=${link}`, { redirect: "manual" });
  return { ...a, link, location: res.headers.get("location") };
}

const ids = (threads: ThreadSummary[]) => threads.map((t) => t.id);

describe("moving to several accounts", () => {
  it("keeps everything that was there as the first account's", async () => {
    const db = makeDb(MIGRATIONS.slice(0, 12));
    db.exec(`
      INSERT INTO account (id, email, refresh_token, history_id) VALUES (1, 'you@example.com', 'rt', '42');
      INSERT INTO labels (id, name, type) VALUES ('Label_1', 'Travel', 'user');
      INSERT INTO threads (id, subject, in_inbox, label_ids) VALUES ('t1', 'Hello', 1, '["INBOX"]');
      INSERT INTO messages (id, thread_id, body_text) VALUES ('m1', 't1', 'words');
      INSERT INTO package_notices (message_id, seq, thread_id, date, status, store) VALUES ('m1', 0, 't1', 1, 'shipped', 'Shop');
      INSERT INTO settings (key, value) VALUES ('sync_queue', '["t9"]');
      INSERT INTO drafts (created_at, updated_at, created_by, body) VALUES (1, 1, 'human', 'unsent');
    `);
    db.exec(MIGRATIONS[12]!);
    expect(await getAccount(db)).toMatchObject({ id: 1, email: "you@example.com", refresh_token: "rt", history_id: "42" });
    expect(ids(await listThreads(db, {}))).toEqual(["t1"]);
    expect(await listLabels(db)).toEqual([{ id: "Label_1", name: "Travel", type: "user" }]);
    expect(await getSetting(db, "sync_queue")).toBe('["t9"]');
    expect(await db.prepare("SELECT body_text, account_id FROM messages").first()).toEqual({ body_text: "words", account_id: 1 });
    expect(await db.prepare("SELECT body, account_id FROM drafts").first()).toEqual({ body: "unsent", account_id: 1 });
    expect(await db.prepare("SELECT store, account_id FROM package_notices").first()).toEqual({ store: "Shop", account_id: 1 });
    // The next one doesn't take its place.
    await db.prepare("INSERT INTO account (email) VALUES ('two@example.com')").run();
    expect((await getAccount(forAccount(db, 2)))?.email).toBe("two@example.com");
  });
});

describe("switching between accounts", () => {
  it("adds one from a signed-in app, and lists both", async () => {
    const { as, location } = await twoAccounts();
    expect(location).toBe("tern://signed-in?account=2");
    const { accounts } = await as<Changes>(1, "/api/changes");
    expect(accounts).toEqual([
      { id: 1, email: "you@example.com", unread: expect.any(Number), problem: null },
      { id: 2, email: "you.at.home@example.net", unread: 2, problem: null },
    ]);
  });

  it("shows each account its own mail, and an app that names none the first", async () => {
    const { as, send } = await twoAccounts();
    const one = await as<Home>(1, "/api/home");
    const two = await as<Home>(2, "/api/home");
    expect(one.account.email).toBe("you@example.com");
    expect(two.account.email).toBe("you.at.home@example.net");
    expect(ids(two.lists.inbox!)).toEqual(["home-allotment", "home-choir", "home-bike"]);
    expect(two.packages).toEqual([]);
    expect(ids(one.lists.inbox!)).not.toContain("home-bike");
    expect(two.sections.find((s) => s.id === "inbox")).toMatchObject({ count: 3, unread: 2 });
    expect(((await (await send(null, "/api/home")).json()) as Home).account.email).toBe("you@example.com");
    expect((await send("two", "/api/home")).status).toBe(400);
  });

  it("answers for no other account's mail, whatever is asked", async () => {
    const { as, send } = await twoAccounts();
    const draft = await as<Draft>(1, "/api/drafts", { body: { threadId: "demo-dinner", body: "Yes!" } });
    const [action] = await as<ActionRecord[]>(1, "/api/actions");
    const refused = [
      send(2, "/api/threads/demo-dinner"),
      send(2, "/api/threads/demo-dinner", {}),
      send(2, "/api/threads/demo-dinner/reply"),
      send(2, "/api/threads/demo-dinner/actions", { body: { action: "archive" } }),
      send(2, "/api/threads/demo-dinner/actions", { body: { action: "categorize", category: "newsletters" } }),
      send(2, "/api/drafts", { body: { threadId: "demo-dinner", body: "No!" } }),
      send(2, `/api/drafts/${draft.id}`),
      send(2, `/api/drafts/${draft.id}`, { method: "PATCH", body: { body: "changed" } }),
      send(2, `/api/drafts/${draft.id}/send`, { body: {} }),
      send(2, `/api/drafts/${draft.id}/discard`, { method: "POST" }),
      send(2, `/api/actions/${action!.id}/undo`, { method: "POST" }),
    ];
    for (const r of await Promise.all(refused)) expect([400, 404]).toContain(r.status);
    expect(await as<Draft>(1, `/api/drafts/${draft.id}`)).toMatchObject({ body: "Yes!", status: "pending" });
    expect((await as<ThreadDetail>(1, "/api/threads/demo-dinner")).inInbox).toBe(true);
    expect(await as<ActionRecord[]>(2, "/api/actions")).toEqual([]);
    expect(await as<Draft[]>(2, "/api/drafts")).toEqual([]);
  });

  it("searches, lists and completes addresses from one account only", async () => {
    const { as } = await twoAccounts();
    for (const q of ["bike", "from:workshop@spokeandchain.example", "is:unread", "label:hiring", "ready"]) {
      const path = `/api/threads?mailbox=all&q=${encodeURIComponent(q)}`;
      expect(ids(await as<ThreadSummary[]>(1, path)).filter((id) => id.startsWith("home-"))).toEqual([]);
      expect(ids(await as<ThreadSummary[]>(2, path)).filter((id) => !id.startsWith("home-"))).toEqual([]);
    }
    expect(ids(await as<ThreadSummary[]>(2, "/api/threads?mailbox=all&q=bike"))).toEqual(["home-bike"]);
    const people = (await as<Contact[]>(2, "/api/contacts")).map((p) => p.email);
    expect(people).toContain("rosa@mossgarden.example");
    expect(people).not.toContain("sam@example.net");
    expect((await as<{ threads: ThreadSummary[] }>(2, "/api/recent")).threads).toHaveLength(3);
    expect((await as<Label[]>(2, "/api/labels")).map((l) => l.name)).toContain("INBOX");
  });

  it("keeps settings, sending and the log apart", async () => {
    const { as } = await twoAccounts();
    await as(2, "/api/signature", { method: "PUT", body: { text: "Yours at home", marks: [] } });
    await as(2, "/api/undo-send", { body: { seconds: 0 } });
    await as(2, "/api/splits", { method: "PUT", body: { splits: [{ name: "Starred", labels: ["STARRED"] }] } });
    expect((await as<{ text: string }>(1, "/api/signature")).text).toBe("");
    expect((await as<{ seconds: number }>(1, "/api/undo-send")).seconds).toBe(10);
    expect(await as<unknown[]>(1, "/api/splits")).toEqual([]);
    expect(await as<unknown[]>(2, "/api/splits")).toHaveLength(2);

    const draft = await as<Draft>(2, "/api/drafts", { body: { threadId: "home-bike", body: "On my way." } });
    await as(2, `/api/drafts/${draft.id}/send`, { body: {} });
    const last = (await as<ThreadDetail>(2, "/api/threads/home-bike")).messages.at(-1)!;
    expect(last).toMatchObject({ fromEmail: "you.at.home@example.net", bodyText: "On my way.\n\nYours at home" });
    expect((await as<ActionRecord[]>(2, "/api/actions"))[0]!.kind).toBe("send");
    expect((await as<Changes>(1, "/api/changes")).actedAt).toBe(0);
  });

  it("gives each account's agents a token that reaches only that account", async () => {
    const { env, as } = await twoAccounts();
    const { token } = await as<{ token: string }>(2, "/api/settings/mcp-token", { method: "POST" });
    const agent = async (name: string, args: object) => {
      const r = await request(env, "/mcp", {
        method: "POST",
        headers: { authorization: `Bearer ${token}` },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: args } }),
      });
      return JSON.stringify(await r.json());
    };
    expect(await agent("list_threads", { query: "bike" })).toContain("home-bike");
    expect(await agent("get_thread", { thread_id: "home-bike" })).toContain("brake pads");
    expect(await agent("get_thread", { thread_id: "demo-dinner" })).not.toContain("Maya");
    // Making one for the second account didn't give the first one any.
    expect((await as<Home>(1, "/api/home")).account.mcpTokenSet).toBe(false);
  });
});

describe("adding an account", () => {
  const google = (email: string, over: object = {}) =>
    vi.stubGlobal("fetch", async () =>
      Response.json({ access_token: "at", refresh_token: `rt-${email.toLowerCase()}`, expires_in: 3600, id_token: `h.${btoa(JSON.stringify({ email, email_verified: true, ...over }))}.s`, scope: `openid ${GMAIL}` }),
    );

  const setup = () => ({ DB: makeDb(), ALLOWED_EMAIL: "you@example.com", GOOGLE_CLIENT_ID: "id", GOOGLE_CLIENT_SECRET: "s" }) as Record<string, unknown>;

  /** Goes through Google as `email` and comes back. */
  async function visit(env: Record<string, unknown>, query: string, email: string, over?: object) {
    const start = await request(env, `/auth/login?${query}`);
    if (start.status !== 302) return { start, asked: null, done: start };
    const asked = new URL(start.headers.get("location")!).searchParams;
    google(email, over);
    const cookie = start.headers.getSetCookie().filter((c) => !/Max-Age=0/.test(c)).map((c) => c.split(";")[0]).join("; ");
    const done = await request(env, `/auth/callback?code=c&state=${asked.get("state")}`, { headers: { cookie } });
    return { start, asked, done };
  }

  async function signedIn() {
    const env = setup();
    const verifier = "the-secret-the-app-keeps-0123456789012345678901234567890";
    const { done } = await visit(env, `app=${await challengeFor(verifier)}`, "you@example.com");
    const code = new URL(done.headers.get("location")!).searchParams.get("code");
    const { token } = (await (await request(env, "/auth/app-token", { method: "POST", body: JSON.stringify({ code, verifier }) })).json()) as { token: string };
    const post = (path: string, body: unknown = {}) =>
      request(env, path, { method: "POST", headers: { authorization: `Bearer ${token}`, "x-tern": "1" }, body: JSON.stringify(body) });
    const link = async (body?: object) => ((await (await post("/api/accounts/link", body)).json()) as { link: string }).link;
    return { env, db: env.DB as Db, post, link };
  }

  it("takes any Google account, but only through a link from a signed-in app", async () => {
    const { env, db, link } = await signedIn();
    const other = await visit(env, `app=${await challengeFor("x")}`, "two@example.com");
    expect(other.done.status).toBe(403);
    expect(await getAccount(forAccount(db, 2))).toBeNull();
    expect((await request(env, "/api/accounts/link", { method: "POST", headers: { "x-tern": "1" } })).status).toBe(401);
    expect((await request(env, `/auth/login?link=${"0".repeat(64)}`)).status).toBe(400);
    expect((await request(env, "/auth/login?link=")).status).toBe(400);

    const added = await visit(env, `link=${await link()}`, "Two@example.com");
    expect(added.asked!.get("login_hint")).toBeNull();
    expect(added.asked!.get("prompt")).toContain("select_account");
    expect(added.done.headers.get("location")).toBe("tern://signed-in?account=2");
    expect(await getAccount(forAccount(db, 2))).toMatchObject({ email: "two@example.com", refresh_token: "rt-two@example.com" });
    // It doesn't sign in to Tern itself.
    expect((await visit(env, `app=${await challengeFor("x")}`, "two@example.com")).done.status).toBe(403);
    expect((await getAccount(db))?.refresh_token).toBe("rt-you@example.com");
  });

  it("doesn't tell whoever opens the sign-in page whose Tern this is", async () => {
    const { env, link } = await signedIn();
    for (const query of ["", `app=${await challengeFor("x")}`, "calendar=1"]) {
      const start = await request(env, `/auth/login?${query}`);
      const location = start.headers.get("location")!;
      expect(start.status).toBe(302);
      expect(new URL(location).searchParams.get("prompt")).toBe("select_account consent");
      expect(decodeURIComponent(location + JSON.stringify([...start.headers]))).not.toContain("you@example.com");
    }
    const again = await visit(env, `link=${await link({ account: 1 })}`, "you@example.com");
    expect(again.asked!.get("login_hint")).toBe("you@example.com");
  });

  it("uses a link once, and not after it expires", async () => {
    const { env, db, link } = await signedIn();
    const once = await link();
    await visit(env, `link=${once}`, "two@example.com");
    expect((await visit(env, `link=${once}`, "three@example.com")).done.status).toBe(400);
    const old = await link();
    await db.prepare("UPDATE settings SET value = json_set(value, '$.expires', 1) WHERE key LIKE 'account_link:%'").run();
    expect((await visit(env, `link=${old}`, "three@example.com")).done.status).toBe(400);
    // One that runs out while Google is asking never turns into a sign-in to Tern.
    const slow = await link();
    const start = await request(env, `/auth/login?link=${slow}`);
    await db.prepare("DELETE FROM settings WHERE key LIKE 'account_link:%'").run();
    google("you@example.com");
    const cookie = start.headers.getSetCookie().map((c) => c.split(";")[0]).join("; ");
    const state = new URL(start.headers.get("location")!).searchParams.get("state");
    expect((await request(env, `/auth/callback?code=c&state=${state}`, { headers: { cookie } })).status).toBe(400);
  });

  it("signs in again to the account that was asked for, and no other", async () => {
    const { env, db, link, post } = await signedIn();
    await visit(env, `link=${await link()}`, "two@example.com");
    await forAccount(db, 2).prepare("UPDATE account SET last_sync_error = 'Sign in again.' WHERE id = 2").run();
    const wrong = await visit(env, `link=${await link({ account: 2 })}`, "three@example.com");
    expect(wrong.done.status).toBe(409);
    const again = await visit(env, `link=${await link({ account: 2 })}`, "two@example.com");
    expect(again.asked!.get("login_hint")).toBe("two@example.com");
    expect(again.done.headers.get("location")).toBe("tern://signed-in?account=2");
    expect((await getAccount(forAccount(db, 2)))?.last_sync_error).toBeNull();
    expect((await db.prepare("SELECT COUNT(*) AS n FROM account").first<{ n: number }>())!.n).toBe(2);
    expect((await post("/api/accounts/link", { account: 9 })).status).toBe(410);
  });

  it("refuses an address Google hasn't checked, and more accounts than it can sync", async () => {
    const { env, db, link, post } = await signedIn();
    expect((await visit(env, `link=${await link()}`, "two@example.com", { email_verified: false })).done.status).toBe(403);
    for (let i = 2; i <= MAX_ACCOUNTS; i++) await db.prepare("INSERT INTO account (email) VALUES (?)").bind(`n${i}@example.com`).run();
    expect((await post("/api/accounts/link")).status).toBe(409);
    expect((await post("/api/accounts/link", { account: 2 })).status).toBe(200);
  });
});

describe("removing an account", () => {
  it("deletes everything of its own and nothing else", async () => {
    const { env, db, as, send } = await twoAccounts();
    await as(2, "/api/signature", { method: "PUT", body: { text: "Home", marks: [] } });
    const draft = await as<Draft>(2, "/api/drafts", { body: { threadId: "home-bike", body: "Thanks" } });
    await as(2, `/api/drafts/${draft.id}/attachments`, { body: { filename: "a.txt", size: 3 } });
    await as(2, "/api/threads/home-choir/actions", { body: { action: "categorize", category: "newsletters" } });
    await as(1, "/api/threads/demo-dinner/actions", { body: { action: "star" } });
    const count = async (table: string, where = "") => (await db.prepare(`SELECT COUNT(*) AS n FROM ${table} ${where}`).first<{ n: number }>())!.n;
    const before = await count("threads", "WHERE account_id = 1");

    expect((await send(1, "/api/accounts/1", { method: "DELETE" })).status).toBe(409);
    expect((await send(1, "/api/accounts/2", { method: "DELETE" })).status).toBe(200);
    for (const table of ["threads", "messages", "labels", "actions", "drafts", "lessons", "replies"]) expect(await count(table, "WHERE account_id = 2")).toBe(0);
    expect(await count("draft_attachments")).toBe(0);
    expect(await count("settings", "WHERE key LIKE 'account:%'")).toBe(0);
    expect(await count("threads")).toBe(before);
    expect(await as<ActionRecord[]>(1, "/api/actions")).toHaveLength(1);
    // An app that was still showing it is told so.
    expect((await send(2, "/api/home")).status).toBe(410);
    expect((await send(1, "/api/accounts/2", { method: "DELETE" })).status).toBe(410);
    // Added back, it's a new account with a new id.
    const { link } = await as<{ link: string }>(1, "/api/accounts/link", { method: "POST" });
    expect((await request(env, `/auth/login?link=${link}`)).headers.get("location")).toBe("tern://signed-in?account=3");
  });

  it("gives Google's permission back, and goes on without an answer", async () => {
    const db = makeDb();
    await db.prepare("INSERT INTO account (email, refresh_token) VALUES ('you@example.com', 'r1'), ('two@example.com', 'r2')").run();
    const asked: string[] = [];
    await removeAccount(forAccount(db, 2), (async (url: string, init: RequestInit) => {
      asked.push(`${url} ${String(init.body)}`);
      throw new TypeError("no network");
    }) as unknown as typeof fetch);
    expect(asked).toEqual(["https://oauth2.googleapis.com/revoke token=r2"]);
    expect(await getAccount(forAccount(db, 2))).toBeNull();
    expect((await getAccount(db))?.refresh_token).toBe("r1");
  });

  it("waits for a sync that is running", async () => {
    const db = makeDb();
    await db.prepare("INSERT INTO account (email) VALUES ('you@example.com'), ('two@example.com')").run();
    await setSetting(forAccount(db, 2), "lease:sync", String(Date.now() + 60_000));
    await expect(removeAccount(forAccount(db, 2))).rejects.toThrow("Try again in a minute");
    expect(await getAccount(forAccount(db, 2))).not.toBeNull();
  });
});

describe("syncing several accounts", () => {
  let db: Db;
  let env: Parameters<typeof syncAccounts>[0];
  beforeEach(async () => {
    db = makeDb();
    env = { DB: db, GOOGLE_CLIENT_ID: "id", GOOGLE_CLIENT_SECRET: "s" } as never;
    const later = Date.now() + 3_600_000;
    await db
      .prepare("INSERT INTO account (email, refresh_token, access_token, access_expires_at) VALUES ('you@example.com', 'r1', 'one', ?1), ('two@example.com', 'r2', 'two', ?1)")
      .bind(later)
      .run();
  });

  /** Gives each account its own Gmail, by the token it's asked with. */
  const gmails = (one: typeof fetch, two: typeof fetch) =>
    vi.stubGlobal("fetch", ((input: string, init?: RequestInit) => (new Headers(init?.headers).get("authorization") === "Bearer two" ? two : one)(input, init)) as typeof fetch);

  it("gets each one's mail with its own permission, sharing what one run may fetch", async () => {
    const many = Object.fromEntries(Array.from({ length: 60 }, (_, i) => [`a${i}`, gmailThread(`a${i}`, ["INBOX"])]));
    const more = Object.fromEntries(Array.from({ length: 60 }, (_, i) => [`b${i}`, gmailThread(`b${i}`, ["INBOX"])]));
    const [one, two] = [fakeGmail({ threads: many }), fakeGmail({ threads: more })];
    gmails(one.impl, two.impl);
    await syncAccounts(env, [1, 2]);
    const [mine, theirs] = [ids(await listThreads(db, { limit: 100 })), ids(await listThreads(forAccount(db, 2), { limit: 100 }))];
    expect(mine.every((id) => id.startsWith("a"))).toBe(true);
    expect(theirs.every((id) => id.startsWith("b"))).toBe(true);
    expect(theirs.length).toBeGreaterThanOrEqual(5);
    expect(mine.length + theirs.length).toBe(35);
    expect(await getSetting(db, "sync_queue")).toContain("a59");
    expect(await getSetting(forAccount(db, 2), "sync_queue")).toContain("b59");
  });

  it("goes on when one has to sign in again", async () => {
    vi.spyOn(console, "error").mockImplementation(() => undefined);
    const two = fakeGmail({ threads: { b: gmailThread("b", ["INBOX"]) } });
    gmails((async () => Response.json({ error: "invalid_grant" }, { status: 401 })) as typeof fetch, two.impl);
    await syncAccounts(env, [1, 2]);
    expect((await getAccount(db))?.last_sync_error).toContain("Sign in again");
    expect(ids(await listThreads(forAccount(db, 2), {}))).toEqual(["b"]);
  });

  it("keeps labels with the same id apart", async () => {
    const other = forAccount(db, 2);
    await upsertLabel(db, { id: "Label_1", name: "Travel", type: "user" });
    await upsertLabel(other, { id: "Label_1", name: "Garden", type: "user" });
    expect((await listLabels(db))[0]!.name).toBe("Travel");
    expect((await listLabels(other))[0]!.name).toBe("Garden");
    await upsertThread(db, "t", [], null);
  });

  it("knows whose mail a push is about", async () => {
    const push = (email: string) => JSON.stringify({ message: { data: btoa(JSON.stringify({ emailAddress: email, historyId: 1 })) } });
    expect(await pushedAccounts(db, push("Two@example.com"))).toEqual([2]);
    expect(await pushedAccounts(db, push("gone@example.com"))).toEqual([]);
    expect(await pushedAccounts(db, "{}")).toEqual([1, 2]);
  });
});

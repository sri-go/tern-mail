import { beforeEach, describe, expect, it } from "vitest";
import type { Cleanup, CleanupMail, CleanupResult, Home } from "../src/shared/types";
import { CLEANUP_NEXT_KEY, countSenders, mailFrom, readCleanup, setCleanupAuto, sweep } from "../src/worker/cleanup";
import type { Db } from "../src/worker/db";
import { askOne, forAccount, getSetting, getThreadRow, upsertLabel, upsertThread } from "../src/worker/db";
import type { Env } from "../src/worker/env";
import { GmailClient } from "../src/worker/gmail";
import { syncAndSort } from "../src/worker/index";
import * as mailbox from "../src/worker/mailbox";
import type { ParsedMessage } from "../src/worker/mime";
import { DemoProvider } from "../src/worker/provider";
import { askToStop, publicUrl, readUnsubscribe, type Unsubscribe } from "../src/worker/unsubscribe";
import { signedInApp } from "./api";
import { fakeGmail, gmailThread } from "./fake-gmail";
import { makeDb } from "./sqlite-db";

const HOUR = 3_600_000;
const env = { GOOGLE_CLIENT_ID: "id", GOOGLE_CLIENT_SECRET: "secret" } as Env;
const LIST: Unsubscribe = { url: "https://shop.example/u/1", oneClick: true };
const google = { name: "Authentication-Results", value: "mx.google.com; dkim=pass header.i=@shop.example; spf=pass" };
const post = { name: "List-Unsubscribe-Post", value: "List-Unsubscribe=One-Click" };
const list = (value: string) => ({ name: "List-Unsubscribe", value });

let db: Db;
let provider: DemoProvider;
beforeEach(() => {
  db = makeDb();
  provider = new DemoProvider(db);
});

interface Mail {
  from?: string;
  labels?: string[];
  ago?: number;
  unsubscribe?: Unsubscribe | null;
  to?: string;
}

async function mail(id: string, { from = "deals@shop.example", labels = ["UNREAD"], ago = 5 * HOUR, unsubscribe = LIST, to = "you@example.com" }: Mail = {}, on = db) {
  const m: ParsedMessage = {
    id: `${id}-m`, threadId: id, labelIds: labels, fromName: "Shop", fromEmail: from, to, cc: "", bcc: "", replyTo: "", subject: id, date: Date.now() - ago,
    snippet: "", bodyText: "", bodyHtml: "", messageIdHeader: "", referencesHeader: "", attachments: [], unsubscribe,
  };
  await upsertThread(on, id, [m], null);
}
/** Three unopened emails from the shop. */
const threeUnopened = async () => {
  for (const i of [1, 2, 3]) await mail(`old${i}`, { ago: (24 + i) * HOUR });
};
const suggestions = async () => (await readCleanup(db)).suggestions.map((s) => s.email);
const inInbox = async (id: string) => (await getThreadRow(db, id))!.inInbox;
const human = () => ({ db, provider, actor: "human" as const });

describe("reading how to leave a list", () => {
  it("takes a one-click address that Google has checked the signature of", () => {
    expect(readUnsubscribe([google, list("<mailto:out@shop.example>, <https://shop.example/u?id=1>"), post])).toEqual({ url: "https://shop.example/u?id=1", oneClick: true });
  });

  it("doesn't call an address that isn't one-click, or that nobody vouches for", () => {
    const page = { url: "https://shop.example/u", oneClick: false };
    expect(readUnsubscribe([google, list("<https://shop.example/u>")])).toEqual(page);
    expect(readUnsubscribe([list("<https://shop.example/u>"), post])).toEqual(page);
    // The sender's own claim, below Google's.
    const failed = { name: "Authentication-Results", value: "mx.google.com; dkim=fail" };
    expect(readUnsubscribe([failed, google, list("<https://shop.example/u>"), post])).toEqual(page);
  });

  it("knows a list that only takes email, a discussion group, and mail from no list", () => {
    expect(readUnsubscribe([google, list("<mailto:out@shop.example>"), post])).toEqual({ url: null, oneClick: false });
    expect(readUnsubscribe([google, list("<https://groups.example/u>"), post, { name: "List-Post", value: "<mailto:team@groups.example>" }])).toBeNull();
    expect(readUnsubscribe([google])).toBeNull();
  });

  it("refuses addresses that aren't ordinary public ones", () => {
    for (const bad of ["http://shop.example/u", "https://127.0.0.1/u", "https://[::1]/u", "https://2130706433/u", "https://localhost/u", "https://printer.local/u", "https://a:b@shop.example/u", "https://shop.example:8443/u", "file:///etc/passwd", "nonsense"]) {
      expect([bad, publicUrl(bad)]).toEqual([bad, null]);
    }
  });

  it("asks with the one line the standard says, and doesn't take a redirect for a yes", async () => {
    const calls: [string, RequestInit][] = [];
    const answering = (status: number) => (async (url: string, init: RequestInit) => (calls.push([url, init]), new Response(null, { status }))) as unknown as typeof fetch;
    expect(await askToStop("https://shop.example/u", answering(200))).toBe(true);
    expect(calls[0]![1]).toMatchObject({ method: "POST", body: "List-Unsubscribe=One-Click", redirect: "manual" });
    expect(await askToStop("https://shop.example/u", answering(302))).toBe(false);
    expect(await askToStop("https://shop.example/u", answering(500))).toBe(false);
    expect(await askToStop("http://shop.example/u", answering(200))).toBe(false);
    expect(calls).toHaveLength(3);
  });
});

describe("finding senders", () => {
  it("suggests a list you never open, and not one you do", async () => {
    await threeUnopened();
    for (const i of [1, 2, 3]) await mail(`read${i}`, { from: "news@paper.example", labels: i === 1 ? ["UNREAD"] : [] });
    await countSenders(db, null, 10);
    expect(await suggestions()).toEqual(["deals@shop.example"]);
  });

  it("leaves out mail from no list, such as security alerts, and senders with too little mail", async () => {
    for (const i of [1, 2, 3]) await mail(`alert${i}`, { from: "no-reply@bank.example", unsubscribe: null });
    await mail("once", { from: "hi@new.example" });
    await countSenders(db, null, 10);
    expect(await suggestions()).toEqual([]);
  });

  it("leaves out senders with something worth keeping", async () => {
    await upsertLabel(db, { id: "Label_9", name: "Receipts", type: "user" });
    for (const from of ["starred@a.example", "receipt@b.example", "friend@c.example"]) for (const i of [1, 2, 3]) await mail(`${from}${i}`, { from });
    await mail("star", { from: "starred@a.example", labels: ["UNREAD", "STARRED"] });
    await mail("order", { from: "receipt@b.example", labels: ["UNREAD", "Label_9"] });
    await mail("sent", { from: "you@example.com", labels: ["SENT"], to: "Friend <Friend@c.example>", unsubscribe: null });
    await countSenders(db, null, 10);
    expect(await suggestions()).toEqual([]);
  });

  it("goes by Gmail's count, looking up the headers of mail from before Tern kept them", async () => {
    await db.prepare("INSERT INTO account (id, email, refresh_token, history_id) VALUES (1, 'you@example.com', 'rt', '1')").run();
    await mail("a", { unsubscribe: undefined });
    await mail("b", { from: "gone@old.example", unsubscribe: undefined });
    await db.prepare("UPDATE messages SET unsubscribe = NULL").run();
    const q = "from:deals@shop.example newer_than:180d";
    const fake = fakeGmail({
      threads: {},
      headers: { "a-m": [google, list("<https://shop.example/u>"), post] },
      search: { [q]: Array.from({ length: 40 }, (_, i) => `t${i}`), "from:deals@shop.example is:unread newer_than:180d": Array.from({ length: 38 }, (_, i) => `t${i}`) },
    });
    // The other sender's email is no longer in Gmail, which doesn't hold up the rest.
    expect(await countSenders(db, new GmailClient(env, db, fake.impl), 10)).toBe(2);
    expect((await readCleanup(db)).suggestions).toMatchObject([{ email: "deals@shop.example", received: 40, unopened: 38, canUnsubscribe: true, page: null }]);
    // Nobody is looked at again until there's more mail.
    expect(await countSenders(db, new GmailClient(env, db, fake.impl), 10)).toBe(0);
    expect(Number(await getSetting(db, CLEANUP_NEXT_KEY))).toBeGreaterThan(Date.now() + HOUR);
  });

  it("carries on at the next run when there are more than one can look at", async () => {
    for (const i of [1, 2, 3]) await mail(`s${i}`, { from: `s${i}@shop.example` });
    expect(await countSenders(db, null, 2)).toBe(2);
    expect((await readCleanup(db)).looking).toBe(true);
    expect(await countSenders(db, null, 2)).toBe(1);
    expect((await readCleanup(db)).looking).toBe(false);
  });

  it("keeps accounts apart", async () => {
    await threeUnopened();
    await countSenders(db, null, 10);
    expect((await readCleanup(forAccount(db, 2))).suggestions).toEqual([]);
  });

  it("suggests senders skipped half the time, but not ones opened more", async () => {
    for (const i of [1, 2]) {
      await mail(`half-new${i}`, { from: "half@shop.example" });
      await mail(`half-read${i}`, { from: "half@shop.example", labels: [] });
      await mail(`most-new${i}`, { from: "most@shop.example" });
      await mail(`most-read${i}`, { from: "most@shop.example", labels: [] });
    }
    await mail("most-read3", { from: "most@shop.example", labels: [] });
    await countSenders(db, null, 10);
    expect(await suggestions()).toEqual(["half@shop.example"]);
  });
});

describe("keeping their mail out of the inbox", () => {
  it("does nothing by itself once that's turned off", async () => {
    await threeUnopened();
    await countSenders(db, null, 10, Date.now() - 6 * HOUR);
    await setCleanupAuto(db, false);
    await mail("new", { labels: ["INBOX", "UNREAD"] });
    expect(await sweep(db, provider)).toEqual([]);
    expect(await inInbox("new")).toBe(true);
  });

  it("leaves what was already in the inbox, and what came while it was off", async () => {
    await threeUnopened();
    await mail("there", { labels: ["INBOX", "UNREAD"], ago: 7 * HOUR });
    await countSenders(db, null, 10, Date.now() - 6 * HOUR);
    await setCleanupAuto(db, false);
    await mail("meanwhile", { labels: ["INBOX", "UNREAD"] });
    await setCleanupAuto(db, true);
    expect(await sweep(db, provider)).toEqual([]);
    await mail("new", { labels: ["INBOX", "UNREAD"], ago: -1000 });
    expect(await sweep(db, provider)).toHaveLength(1);
    expect(await Promise.all(["there", "meanwhile", "new"].map(inInbox))).toEqual([true, true, false]);
  });

  it("archives new mail from senders you never open, shows it in Review, and leaves it alone once undone", async () => {
    await threeUnopened();
    await countSenders(db, null, 10, Date.now() - 6 * HOUR);
    await mail("new", { labels: ["INBOX", "UNREAD"] });
    const [action] = await sweep(db, provider);
    expect(await inInbox("new")).toBe(false);
    const [shown] = await askOne(db, mailbox.actionsToReview(db));
    expect(shown).toMatchObject({ kind: "archive", canUndo: true, reason: "Cleanup: you opened none of Shop's last 3 emails" });
    await mailbox.undoAction(human(), action!);
    expect(await inInbox("new")).toBe(true);
    expect(await sweep(db, provider)).toEqual([]);
    expect((await readCleanup(db)).suggestions[0]!.archived).toBe(1);
  });

  it("doesn't archive by itself for a sender you've opened even once", async () => {
    for (const i of [1, 2, 3, 4]) await mail(`old${i}`);
    await mail("opened", { labels: [] });
    await countSenders(db, null, 10, Date.now() - 6 * HOUR);
    expect(await suggestions()).toEqual(["deals@shop.example"]);
    await setCleanupAuto(db, true);
    await mail("new", { labels: ["INBOX", "UNREAD"] });
    expect(await sweep(db, provider)).toEqual([]);
  });

  it("leaves receipts, starred mail and mail that isn't from the list, whatever was decided", async () => {
    await upsertLabel(db, { id: "Label_9", name: "Receipts", type: "user" });
    await threeUnopened();
    await countSenders(db, null, 10, Date.now() - 6 * HOUR);
    await mail("order", { labels: ["INBOX", "UNREAD", "Label_9"] });
    await mail("star", { labels: ["INBOX", "UNREAD", "STARRED"] });
    await mail("late", { labels: ["INBOX", "UNREAD"], unsubscribe: null });
    await mail("promo", { labels: ["INBOX", "UNREAD"] });
    await mailbox.decideSender(human(), "deals@shop.example", "unsubscribed");
    await sweep(db, provider, { only: "deals@shop.example" });
    await sweep(db, provider);
    expect(await Promise.all(["order", "star", "late", "promo"].map(inInbox))).toEqual([true, true, true, false]);
  });

  it("goes along with each sync", async () => {
    await threeUnopened();
    await countSenders(db, null, 10, Date.now() - 6 * HOUR);
    await setCleanupAuto(db, false);
    await mail("new", { labels: ["INBOX", "UNREAD"] });
    await syncAndSort({ DEMO_MODE: "true" } as Env, db);
    expect(await inInbox("new")).toBe(true);
    await setCleanupAuto(db, true);
    await mail("newer", { labels: ["INBOX", "UNREAD"], ago: -1000 });
    await syncAndSort({ DEMO_MODE: "true" } as Env, db);
    expect(await inInbox("newer")).toBe(false);
  });

  it("waits for the sorter, which says what matters", async () => {
    await db.prepare("INSERT INTO settings (key, value) VALUES ('sorter', '{\"enabled\":true}')").run();
    await threeUnopened();
    await countSenders(db, null, 10, Date.now() - 6 * HOUR);
    await setCleanupAuto(db, true);
    await mail("new", { labels: ["INBOX", "UNREAD"], ago: HOUR / 60 });
    expect(await sweep(db, provider)).toEqual([]);
    await db.prepare("UPDATE threads SET sorted_at = 1").run();
    expect(await sweep(db, provider)).toHaveLength(1);
  });
});

describe("deciding", () => {
  beforeEach(async () => {
    await threeUnopened();
    await countSenders(db, null, 10);
  });

  it("is only ever the person's to do", async () => {
    const agent = { db, provider, actor: "agent" as const };
    await expect(mailbox.decideSender(agent, "deals@shop.example", "unsubscribed")).rejects.toMatchObject({ status: 403 });
    await expect(mailbox.decideSender(agent, "deals@shop.example", "archive")).rejects.toMatchObject({ status: 403 });
  });

  it("changes nothing when the sender doesn't accept it", async () => {
    provider.unsubscribe = async () => false;
    await expect(mailbox.decideSender(human(), "deals@shop.example", "unsubscribed")).rejects.toMatchObject({ status: 409 });
    expect(await suggestions()).toEqual(["deals@shop.example"]);
  });

  it("asks the address in the sender's latest email, and can't be undone", async () => {
    const asked: string[] = [];
    provider.unsubscribe = (async (url: string) => (asked.push(url), true)) as typeof provider.unsubscribe;
    await mail("newest", { unsubscribe: { url: "https://shop.example/u/2", oneClick: true }, ago: 0 });
    const { actionId } = await mailbox.decideSender(human(), "deals@shop.example", "unsubscribed");
    expect(asked).toEqual(["https://shop.example/u/2"]);
    await expect(mailbox.undoAction(human(), actionId!)).rejects.toThrow("can't be undone");
    // Asked again, it isn't sent twice.
    await mailbox.decideSender(human(), "deals@shop.example", "unsubscribed");
    expect(asked).toHaveLength(1);
  });

  it("never suggests a sender you keep, until you undo that", async () => {
    const { actionId } = await mailbox.decideSender(human(), "deals@shop.example", "keep");
    expect(await suggestions()).toEqual([]);
    await mailbox.undoAction(human(), actionId!);
    expect(await suggestions()).toEqual(["deals@shop.example"]);
  });

  it("says when someone is still sending after they were asked to stop", async () => {
    await mailbox.decideSender(human(), "deals@shop.example", "unsubscribed");
    await db.prepare("UPDATE senders SET decided_at = ?").bind(Date.now() - 20 * 24 * HOUR).run();
    await mail("again", { labels: ["INBOX", "UNREAD"] });
    await sweep(db, provider);
    expect((await readCleanup(db)).decided).toMatchObject([{ decision: "unsubscribed", stillSending: true, archived: 1 }]);
  });
});

describe("looking through a sender's mail", () => {
  it("lists it latest first, and says what would stay in the inbox", async () => {
    await upsertLabel(db, { id: "Label_9", name: "Receipts", type: "user" });
    await threeUnopened();
    await mail("order", { labels: ["UNREAD", "Label_9"], ago: 4 * HOUR });
    await mail("star", { labels: ["STARRED"], ago: 3 * HOUR });
    await mail("late", { unsubscribe: null, ago: 2 * HOUR });
    await mail("other", { from: "deals@shop.example.org", ago: HOUR });
    await countSenders(db, null, 10);
    const { threads, spared } = await mailFrom({ DEMO_MODE: "true" } as Env, db, "deals@shop.example");
    expect(threads.map((t) => t.id)).toEqual(["late", "star", "order", "old1", "old2", "old3"]);
    expect(spared.sort()).toEqual(["late", "order", "star"]);
    expect(threads.find((t) => t.id === "old1")!.unread).toBe(true);
  });

  it("only answers for senders it has looked at, in this account", async () => {
    await threeUnopened();
    const demo = { DEMO_MODE: "true" } as Env;
    await expect(mailFrom(demo, db, "deals@shop.example")).rejects.toThrow("doesn't know");
    await countSenders(db, null, 10);
    await expect(mailFrom(demo, forAccount(db, 2), "deals@shop.example")).rejects.toThrow("doesn't know");
    await expect(mailFrom(demo, db, "deals@shop.example OR in:anywhere")).rejects.toThrow("doesn't know");
  });

  it("brings in older mail from Gmail", async () => {
    await db.prepare("INSERT INTO account (id, email, refresh_token) VALUES (1, 'you@example.com', 'rt')").run();
    const old = gmailThread("older", ["UNREAD"], "From before", Date.now() - 90 * 24 * HOUR);
    const gmail = new GmailClient(env, db, fakeGmail({ threads: { older: old } }).impl);
    const from = (await gmail.getThread("older")).messages![0]!.payload!.headers!.find((h) => h.name === "From")!.value.match(/<?([^<>\s]+@[^<>\s]+?)>?$/)![1]!;
    await db.prepare("INSERT INTO senders (account_id, email, counted_at, found_at) VALUES (1, ?, 1, 1)").bind(from).run();
    expect((await mailFrom(env, db, from, gmail)).threads.map((t) => t.subject)).toEqual(["From before"]);
  });
});

describe("in the apps", () => {
  it("lists the demo's senders, and undoes what can be undone", async () => {
    const { call } = await signedInApp();
    const before = await call<Cleanup>("/api/cleanup");
    expect(before).toMatchObject({ auto: true, looking: false, decided: [] });
    expect(before.suggestions.map((s) => [s.name, s.received, s.unopened, s.canUnsubscribe])).toEqual([
      ["Gilded Spoon", 6, 6, true],
      ["Dune & Harbor", 4, 4, true],
      ["Northwind Rewards", 3, 3, false],
      ["The Morning Ledger", 5, 4, true],
    ]);
    expect((await call<Home>("/api/home")).cleanup).toBe(4);

    const spoon = await call<CleanupMail>("/api/cleanup/senders/hello%40gildedspoon.example");
    expect(spoon.threads).toHaveLength(6);
    expect(spoon.spared).toEqual(["demo-spoon-code"]);
    expect(spoon.threads.every((t) => t.unread)).toBe(true);

    const decide = (email: string, decision: string | null) => call<CleanupResult>("/api/cleanup/senders", { body: { email, decision } });
    expect((await decide("hello@gildedspoon.example", "unsubscribed")).actionIds).toEqual([]);
    await expect(decide("rewards@northwind-rewards.example", "unsubscribed")).rejects.toThrow("409");
    const skipped = await decide("rewards@northwind-rewards.example", "archive");
    expect(skipped.cleanup.decided.map((s) => s.decision)).toEqual(["archive", "unsubscribed"]);
    expect(skipped.actionIds).toHaveLength(1);
    await call(`/api/actions/${skipped.actionIds[0]}/undo`, { method: "POST" });
    expect((await call<Home>("/api/home")).cleanup).toBe(3);
    await expect(decide("hello@gildedspoon.example", "delete")).rejects.toThrow("400");
    expect((await call<Cleanup>("/api/cleanup", { body: { auto: false } })).auto).toBe(false);
  });
});

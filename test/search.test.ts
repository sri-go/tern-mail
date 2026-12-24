import { beforeEach, describe, expect, it } from "vitest";
import type { Db } from "../src/worker/db";
import { getThreadRow } from "../src/worker/db";
import type { Env } from "../src/worker/env";
import { GmailClient } from "../src/worker/gmail";
import { GMAIL_FETCH_PER_SEARCH, searchMail } from "../src/worker/search";
import { refreshThread } from "../src/worker/sync";
import { fakeGmail, gmailThread } from "./fake-gmail";
import { makeDb } from "./sqlite-db";

const env = { GOOGLE_CLIENT_ID: "id", GOOGLE_CLIENT_SECRET: "secret" } as Env;

let db: Db;
beforeEach(async () => {
  db = makeDb();
  await db.prepare("INSERT INTO account (id, email, refresh_token) VALUES (1, 'you@example.com', 'rt')").run();
});

describe("searchMail", () => {
  it("adds Gmail's results and copies in threads Tern hasn't synced", async () => {
    const state = {
      threads: {
        recent: gmailThread("recent", ["INBOX"], "Flight to Austin", 1_700_000_500_000),
        old: gmailThread("old", [], "Flight receipt from 2019", 1_500_000_000_000),
      },
      search: { "from:airline": ["recent", "old"], flight: ["recent", "old"] } as Record<string, string[]>,
    };
    const client = new GmailClient(env, db, fakeGmail(state).impl);
    await refreshThread(client, db, "recent");

    // Tern's copy has no such sender, so only Gmail finds these.
    const found = await searchMail(env, db, "from:airline", 50, client);
    expect(found.map((t) => t.id)).toEqual(["recent", "old"]);
    expect((await getThreadRow(db, "old"))!.subject).toBe("Flight receipt from 2019");
  });

  it("keeps local matches that Gmail didn't return", async () => {
    const state = { threads: { a: gmailThread("a", ["INBOX"], "Dinner plans") }, search: {} as Record<string, string[]> };
    const client = new GmailClient(env, db, fakeGmail(state).impl);
    await refreshThread(client, db, "a");
    expect((await searchMail(env, db, "dinner", 50, client)).map((t) => t.id)).toEqual(["a"]);
  });

  it("copies in a limited number of threads per search", async () => {
    const ids = Array.from({ length: 30 }, (_, i) => `t${i}`);
    const state = { threads: Object.fromEntries(ids.map((id) => [id, gmailThread(id, [])])), search: { tax: ids } };
    const client = new GmailClient(env, db, fakeGmail(state).impl);
    expect(await searchMail(env, db, "tax", 50, client)).toHaveLength(GMAIL_FETCH_PER_SEARCH);
  });

  it("falls back to local results when Gmail fails", async () => {
    const state = { threads: { a: gmailThread("a", ["INBOX"], "Dinner plans") }, search: {} as Record<string, string[]>, searchFails: false };
    const client = new GmailClient(env, db, fakeGmail(state).impl);
    await refreshThread(client, db, "a");
    state.searchFails = true;
    expect((await searchMail(env, db, "dinner", 50, client)).map((t) => t.id)).toEqual(["a"]);
  });

  it("says so when Gmail fails and only Gmail could have answered", async () => {
    const client = new GmailClient(env, db, fakeGmail({ threads: {}, search: {}, searchFails: true }).impl);
    await expect(searchMail(env, db, "larger:10M", 50, client)).rejects.toThrow(/only Gmail can search by larger:/);
  });

  it("searches only locally without a Gmail account", async () => {
    await db.prepare("UPDATE account SET refresh_token = NULL").run();
    const gmail = fakeGmail({ threads: {} });
    expect(await searchMail(env, db, "anything", 50, new GmailClient(env, db, gmail.impl))).toEqual([]);
    expect(gmail.calls).toEqual([]);
  });
});

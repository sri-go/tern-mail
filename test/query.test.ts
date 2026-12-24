import { beforeAll, describe, expect, it } from "vitest";
import type { Db } from "../src/worker/db";
import { upsertLabel, upsertThread } from "../src/worker/db";
import { parseAddress } from "../src/worker/mime";
import { parseQuery, queryWhere } from "../src/worker/query";
import shared from "./search-cases.json";
import { makeDb } from "./sqlite-db";

interface Email {
  from: string;
  to: string;
  cc?: string;
  bcc?: string;
  subject: string;
  date: string;
  body: string;
  files?: { name: string; inline?: boolean }[];
}

let db: Db;
beforeAll(async () => {
  db = makeDb();
  for (const label of shared.labels) await upsertLabel(db, { ...label, type: "user" });
  for (const thread of shared.threads) {
    const emails = (thread.emails as Email[]).map((e, i) => {
      const from = parseAddress(e.from);
      // Only the newest email carries the thread's labels, and only yours is marked as sent.
      const labelIds = [...(from.email === "you@example.com" ? ["SENT"] : []), ...(i === thread.emails.length - 1 ? thread.labels.filter((l) => l !== "SENT") : [])];
      return {
        id: `${thread.id}-${i}`,
        threadId: thread.id,
        fromName: from.name,
        fromEmail: from.email,
        to: e.to,
        cc: e.cc ?? "",
        bcc: e.bcc ?? "",
        replyTo: "",
        subject: e.subject,
        date: Date.parse(e.date),
        snippet: "",
        bodyText: e.body,
        bodyHtml: "",
        messageIdHeader: "",
        referencesHeader: "",
        labelIds,
        attachments: (e.files ?? []).map((f, n) => ({ partId: `${n}`, filename: f.name, mimeType: "", size: 1, contentId: null, inline: f.inline ?? false })),
      };
    });
    await upsertThread(db, thread.id, emails, "snoozed" in thread ? Date.now() : null);
  }
});

describe("Tern's own search", () => {
  it.each(shared.cases)("$query", async ({ query, finds, unsupported }) => {
    const { sql, binds } = queryWhere(db, query, Date.parse(shared.now));
    const { results } = await db.prepare(`SELECT id FROM threads WHERE ${sql}`).bind(...binds).all<{ id: string }>();
    expect(results.map((r) => r.id).sort()).toEqual([...finds].sort());
    expect(parseQuery(query).unsupported).toEqual(unsupported ?? []);
  });
});

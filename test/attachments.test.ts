import { beforeEach, describe, expect, it } from "vitest";
import type { Attachment, Draft, DraftAttachment, ThreadDetail } from "../src/shared/types";
import type { Db } from "../src/worker/db";
import { getMessages, getThreadRow } from "../src/worker/db";
import type { Env } from "../src/worker/env";
import { GmailClient } from "../src/worker/gmail";
import * as mailbox from "../src/worker/mailbox";
import type { GmailMessage, OutgoingMail } from "../src/worker/mime";
import { buildMessage, bytesToBase64, forwardBody, parseGmailMessage, toBase64Url, wrapBase64 } from "../src/worker/mime";
import { GmailProvider } from "../src/worker/provider";
import { refreshThread } from "../src/worker/sync";
import { request, signedInApp } from "./api";
import { fakeGmail, gmailThread } from "./fake-gmail";
import { makeDb } from "./sqlite-db";

const env = { GOOGLE_CLIENT_ID: "id", GOOGLE_CLIENT_SECRET: "secret" } as Env;
const b64 = (text: string) => bytesToBase64(new TextEncoder().encode(text));

const withFiles: GmailMessage = {
  id: "m1",
  threadId: "t1",
  payload: {
    partId: "",
    mimeType: "multipart/mixed",
    headers: [{ name: "From", value: "Ana <ana@x.example>" }],
    parts: [
      {
        partId: "0",
        mimeType: "multipart/related",
        parts: [
          { partId: "0.0", mimeType: "text/html", body: { data: toBase64Url('<p>Hi</p><img src="cid:logo@x">') } },
          { partId: "0.1", mimeType: "image/png", filename: "logo.png", headers: [{ name: "Content-ID", value: "<logo@x>" }], body: { attachmentId: "A1", size: 10 } },
        ],
      },
      { partId: "1", mimeType: "application/pdf", filename: "Q1.pdf", body: { attachmentId: "A2", size: 2000 } },
      { partId: "2", mimeType: "text/plain", filename: "notes.txt", body: { data: toBase64Url("secret notes"), size: 12 } },
      { partId: "3", mimeType: "message/rfc822", filename: "", body: { attachmentId: "A3", size: 50 }, parts: [{ partId: "3.0", mimeType: "image/png", filename: "inner.png", body: { attachmentId: "A4", size: 5 } }] },
    ],
  },
};

describe("reading attachments", () => {
  it("lists the files, tells embedded images apart, and keeps attached text out of the body", () => {
    const m = parseGmailMessage(withFiles);
    expect(m.attachments.map((a) => [a.partId, a.filename, a.inline])).toEqual([
      ["0.1", "logo.png", true],
      ["1", "Q1.pdf", false],
      ["2", "notes.txt", false],
      ["3", "Forwarded email.eml", false],
    ]);
    expect(m.bodyText).toBe("");
  });

  it("knows a picture the email shows by its content ID, also percent-encoded or in other capitals", () => {
    const inline = (html: string, id = "<Logo.png@01DB>") => {
      const picture = { partId: "1", mimeType: "image/png", filename: "logo.png", headers: [{ name: "Content-ID", value: id }], body: { attachmentId: "A1", size: 10 } };
      const parts = [{ partId: "0", mimeType: "text/html", body: { data: toBase64Url(html) } }, picture];
      return parseGmailMessage({ id: "m", threadId: "t", payload: { partId: "", mimeType: "multipart/related", parts } }).attachments[0]!.inline;
    };
    expect(inline('<img src="cid:Logo.png@01DB">')).toBe(true);
    expect(inline('<img src="CID:logo.png%4001db">')).toBe(true);
    expect(inline("<img src=cid:Logo.png@01DB>")).toBe(true);
    expect(inline("<td style=\"background:url(cid:Logo.png@01DB)\">")).toBe(true);
    expect(inline('<img src="cid:50%off">', "<50%off>")).toBe(true);
    expect(inline('<img src="cid:Logo.png@01DB2">')).toBe(false);
    expect(inline("<p>No picture here</p>")).toBe(false);
  });

  it("gives the demo's sale email the pictures its HTML shows", async () => {
    const { call } = await signedInApp();
    const [message] = (await call<ThreadDetail>("/api/threads/demo-promo")).messages;
    const files = message!.attachments!;
    expect(files.map((f) => f.inline)).toEqual([true, true]);
    const starts = await Promise.all(files.map(async (f) => atob((await call<{ data: string }>(`/api/messages/${message!.id}/attachments/${f.partId}`)).data)));
    expect(starts[0]!.slice(1, 4)).toBe("PNG");
    expect(starts[1]!.slice(0, 4)).toBe("GIF8");
    expect(starts.map((s) => s.length)).toEqual(files.map((f) => f.size));
  });

  it("fills in mail stored before attachments were kept", async () => {
    const db = makeDb();
    await db.prepare("INSERT INTO account (id, email, refresh_token) VALUES (1, 'you@example.com', 'rt')").run();
    const client = new GmailClient(env, db, fakeGmail({ threads: { a: gmailThread("a", ["INBOX"]) } }).impl);
    await refreshThread(client, db, "a");
    expect(await refreshThread(client, db, "a")).toBe(false);
    await db.prepare("UPDATE messages SET attachments = NULL").run();
    expect((await getMessages(db, "a"))[0]!.attachments).toBeNull();
    expect(await refreshThread(client, db, "a")).toBe(true);
    expect((await getMessages(db, "a"))[0]!.attachments).toEqual([]);
  });

  it("opens a file, through the app's sign-in only", async () => {
    const { env: demo, call } = await signedInApp();
    const [message] = (await call<ThreadDetail>("/api/threads/demo-invoice")).messages;
    const file = message!.attachments![0] as Attachment;
    const path = `/api/messages/${message!.id}/attachments/${file.partId}`;
    const got = await call<{ size: number; data: string }>(path);
    expect(got.size).toBe(file.size);
    expect(atob(got.data)).toMatch(/^%PDF-1\.4[\s\S]*%%EOF\n$/);
    expect((await request(demo, path)).status).toBe(401);
  });
});

describe("a draft's files", () => {
  const setup = async () => {
    const app = await signedInApp();
    const draft = await app.call<Draft>("/api/drafts", { body: { to: "", subject: "", body: "" } });
    const add = (size: number, filename = "a.txt") => app.call<DraftAttachment>(`/api/drafts/${draft.id}/attachments`, { body: { filename, mimeType: "text/plain", size } });
    const put = async (file: number, seq: number, data: string) => {
      const res = await request(app.env, `/api/drafts/${draft.id}/attachments/${file}/chunks/${seq}`, { method: "PUT", headers: { authorization: `Bearer ${app.token}`, "x-tern": "1" }, body: data });
      return { status: res.status, body: (await res.json()) as { uploaded?: boolean; error?: string } };
    };
    return { ...app, draft, add, put, read: () => app.call<Draft>(`/api/drafts/${draft.id}`) };
  };

  it("takes a file in pieces, and won't send until it has all of them", async () => {
    const { call, draft, add, put, read, env: demo } = await setup();
    const file = await add(9);
    expect((await put(file.id, 0, b64("abcdef"))).body).toEqual({ uploaded: false });
    expect((await read()).attachments).toMatchObject([{ filename: "a.txt", uploaded: false }]);
    await call(`/api/drafts/${draft.id}`, { method: "PATCH", body: { to: "ana@x.example" } });
    await expect(call(`/api/drafts/${draft.id}/send`, { method: "POST" })).rejects.toThrow(/didn't finish uploading/);
    // A piece sent twice replaces itself.
    await put(file.id, 0, b64("abcdef"));
    expect((await put(file.id, 1, b64("ghi"))).body).toEqual({ uploaded: true });

    const { threadId } = await call<{ threadId: string }>(`/api/drafts/${draft.id}/send`, { method: "POST" });
    expect((await call<ThreadDetail>(`/api/threads/${threadId}`)).messages[0]!.attachments).toMatchObject([{ filename: "a.txt", size: 9 }]);
    const left = await (demo.DB as Db).prepare("SELECT COUNT(*) AS n FROM draft_attachment_chunks").first<{ n: number }>();
    expect(left!.n).toBe(0);
  });

  it("refuses bad pieces and too many bytes", async () => {
    const { add, put } = await setup();
    const file = await add(5);
    expect((await put(file.id, 0, "not base64!")).status).toBe(400);
    expect((await put(file.id, 0, b64("abcdefg"))).status).toBe(400);
    expect((await put(file.id, 0, b64("ab"))).body.error).toMatch(/last piece/);
    await expect(add(mailbox.MAX_ATTACHMENT_BYTES)).rejects.toThrow(/20 MB/);
  });

  it("can be removed, and go when the draft is discarded", async () => {
    const { call, draft, add, put, read, env: demo } = await setup();
    const one = await add(3);
    const two = await add(3, "b.txt");
    await put(one.id, 0, b64("abc"));
    await put(two.id, 0, b64("abc"));
    await call(`/api/drafts/${draft.id}/attachments/${one.id}`, { method: "DELETE" });
    expect((await read()).attachments.map((a) => a.filename)).toEqual(["b.txt"]);
    await call(`/api/drafts/${draft.id}/discard`, { method: "POST" });
    for (const t of ["draft_attachments", "draft_attachment_chunks"]) {
      expect(await (demo.DB as Db).prepare(`SELECT COUNT(*) AS n FROM ${t}`).first()).toEqual({ n: 0 });
    }
  });
});

describe("saved drafts", () => {
  it("keeps an unfinished draft as typed, out of the agents' queue", async () => {
    const { call, env: demo } = await signedInApp();
    // The person emptied To; Tern doesn't put it back.
    const draft = await call<Draft>("/api/drafts", { body: { threadId: "demo-dinner", to: "", cc: "", subject: "Re: Dinner", body: "Half a tho" } });
    expect(draft).toMatchObject({ to: "", subject: "Re: Dinner", createdBy: "human", status: "pending" });
    expect((await call<{ pendingDrafts: number }>("/api/me")).pendingDrafts).toBe(0);
    const { token } = await call<{ token: string }>("/api/settings/mcp-token", { method: "POST" });
    const res = await request(demo, "/mcp", { method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "list_review_queue", arguments: {} } }) });
    expect(((await res.json()) as { result: { content: { text: string }[] } }).result.content[0]!.text).toBe("[]");
    await expect(call(`/api/drafts/${draft.id}/send`, { method: "POST" })).rejects.toThrow(/no valid recipient/);
  });
});

describe("forwarding", () => {
  it("puts the original below the note, and starts with no recipient", async () => {
    const { call } = await signedInApp();
    const draft = await call<Draft>("/api/drafts", { body: { threadId: "demo-invoice", forwardOf: "demo-invoice-0", subject: "Fwd: Invoice", body: "Can you pay this?" } });
    expect(draft).toMatchObject({ to: "", forwardOfMessageId: "demo-invoice-0" });
    await call(`/api/drafts/${draft.id}`, { method: "PATCH", body: { to: "pay@x.example" } });
    await call(`/api/drafts/${draft.id}/send`, { method: "POST" });
    const sent = (await call<ThreadDetail>("/api/threads/demo-invoice")).messages.at(-1)!;
    expect(sent.bodyText).toMatch(/^Can you pay this\?\n\n-+ Forwarded message -+\nFrom: Lumen Studio Billing <billing@lumen-studio\.example>\n[\s\S]*invoice #1042/);
  });

  it("refuses an email that isn't in the thread", async () => {
    const { call } = await signedInApp();
    await expect(call("/api/drafts", { body: { threadId: "demo-invoice", forwardOf: "demo-dinner-0", body: "" } })).rejects.toThrow(/no longer in this thread/);
  });

  it("keeps the original's HTML and styles, and drops Tern's own pixel", () => {
    const pixel = `<img src="https://t.test/t/${"a".repeat(32)}.gif" width="1">`;
    const { html, body } = forwardBody("a < b", "<div>a &lt; b</div>", {
      fromName: "Eve", fromEmail: "eve@x.example", to: "me@x.example", cc: "", subject: "<b>S</b>", date: 0, bodyText: "",
      bodyHtml: `<html><head><style>p{color:red}</style></head><body class="x"><p>Hi</p>${pixel}</body></html>`,
    });
    expect(html).toContain("a &lt; b");
    expect(html).toContain("Subject: &lt;b&gt;S&lt;/b&gt;");
    expect(html).toMatch(/<style>p\{color:red\}<\/style><p>Hi<\/p>$/);
    expect(body).toMatch(/\n\nHi$/);
  });
});

describe("sending files through Gmail", () => {
  let db: Db;
  beforeEach(async () => {
    db = makeDb();
    await db.prepare("INSERT INTO account (id, email, refresh_token) VALUES (1, 'you@example.com', 'rt')").run();
  });
  const mail: OutgoingMail = {
    from: "you@example.com", to: "ana@x.example", subject: "Files", body: "Hi", html: '<img src="cid:logo@x">',
    attachments: [
      { filename: "Résumé \"1\".pdf", mimeType: "application/pdf", contentId: null, chunks: [wrapBase64(b64("x".repeat(99))), wrapBase64(b64("yz"))] },
      { filename: "logo.png", mimeType: "image/png", contentId: "logo@x", chunks: [b64("png")] },
    ],
  };

  it("nests embedded images with the HTML and other files beside it", () => {
    const text = buildMessage(mail).join("");
    expect(text.match(/multipart\/\w+/g)).toEqual(["multipart/mixed", "multipart/related", "multipart/alternative"]);
    expect(text).toContain("filename*=UTF-8''R%C3%A9sum%C3%A9%20%221%22.pdf");
    expect(text).toContain("Content-ID: <logo@x>");
    expect(Math.max(...text.split("\r\n").map((l) => l.length))).toBeLessThanOrEqual(100);
    const pdf = text.slice(text.indexOf("application/pdf")).split("\r\n\r\n")[1]!.split("\r\n--")[0]!.replace(/\r\n/g, "");
    expect(atob(pdf)).toBe(`${"x".repeat(99)}yz`);
  });

  it("can't have headers added through a file's name or type", () => {
    const text = buildMessage({ ...mail, html: undefined, attachments: [{ filename: 'a"\r\nBcc: x@y.z', mimeType: "text/plain\r\nBcc: x@y.z", contentId: null, chunks: ["YQ=="] }] }).join("");
    expect(text).not.toMatch(/^Bcc:/m);
  });

  it("uploads the message beside its thread id, and a failed refresh doesn't undo the send", async () => {
    let upload: { url: string; type: string; body: string } | undefined;
    const impl = (async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.includes("oauth2")) return Response.json({ access_token: "at", expires_in: 3600 });
      if (url.includes("/upload/")) {
        const req = new Request(url, init);
        upload = { url, type: req.headers.get("content-type")!, body: await req.text() };
        return Response.json({ id: "sent1", threadId: "t9" });
      }
      return new Response("down", { status: 503 });
    }) as typeof fetch;
    const provider = new GmailProvider(new GmailClient(env, db, impl), db);
    expect(await provider.send(mail, "t9")).toEqual({ messageId: "sent1", threadId: "t9" });
    expect(upload!.url).toContain("/messages/send?uploadType=multipart");
    const boundary = upload!.type.match(/^multipart\/related; boundary=(\S+)$/)![1]!;
    const [, meta, message] = upload!.body.split(`--${boundary}`);
    expect(JSON.parse(meta!.split("\r\n\r\n")[1]!)).toEqual({ threadId: "t9" });
    expect(message).toMatch(/^\r\nContent-Type: message\/rfc822\r\n\r\nFrom: you@example\.com/);
  });

  it("finds a file by its part, whether Gmail sends it along or keeps it apart", async () => {
    const impl = (async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.includes("oauth2")) return Response.json({ access_token: "at", expires_in: 3600 });
      if (url.endsWith("/attachments/A2")) return Response.json({ size: 3, data: "UERG" });
      return Response.json(withFiles);
    }) as typeof fetch;
    const client = new GmailClient(env, db, impl);
    expect(await (await client.attachment("m1", "1")).json()).toEqual({ size: 3, data: "UERG" });
    expect(atob(((await (await client.attachment("m1", "2")).json()) as { data: string }).data)).toBe("secret notes");
    await expect(client.attachment("m1", "9")).rejects.toThrow(/no longer in Gmail/);
    expect(await getThreadRow(db, "none")).toBeNull();
  });
});

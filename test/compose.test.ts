import { beforeEach, describe, expect, it, vi } from "vitest";
import type { Contact, Draft, RichText, ThreadDetail } from "../src/shared/types";
import { listContacts } from "../src/worker/contacts";
import type { Db } from "../src/worker/db";
import { getMessages, upsertThread } from "../src/worker/db";
import { seedDemo } from "../src/worker/demo";
import * as mailbox from "../src/worker/mailbox";
import { handleRpc } from "../src/worker/mcp";
import type { OutgoingMail, ParsedMessage } from "../src/worker/mime";
import { buildMessage, parseGmailMessage } from "../src/worker/mime";
import { DemoProvider } from "../src/worker/provider";
import { cleanMarks, richTextToHtml } from "../src/worker/richtext";
import { setSignature } from "../src/worker/signature";
import { signedInApp } from "./api";
import { makeDb } from "./sqlite-db";

let db: Db;
let provider: DemoProvider;
const human = (): mailbox.Ctx => ({ db, provider, actor: "human" });
beforeEach(async () => {
  db = makeDb();
  provider = new DemoProvider(db);
  await seedDemo(db);
});
/** Sends a draft and returns what was handed to Gmail. */
const outgoing = async (input: mailbox.DraftInput): Promise<OutgoingMail> => {
  const send = vi.spyOn(provider, "send");
  await mailbox.sendDraft(human(), (await mailbox.createDraft(human(), input)).id);
  return send.mock.calls.at(-1)![0];
};
const mail = { from: "you@example.com", to: "ana@x.example", subject: "Hi", body: "Hi" };

describe("rich text", () => {
  const html = (text: string, ...marks: RichText["marks"]) => richTextToHtml({ text, marks });

  it("turns marks into tags, across lines and over each other", () => {
    expect(html("one two three", { start: 0, end: 7, style: "bold" }, { start: 4, end: 13, style: "italic" })).toBe(
      "<div><b>one </b><b><i>two</i></b><i> three</i></div>",
    );
    expect(html("a\nb", { start: 0, end: 3, style: "underline" })).toBe("<div><u>a</u></div><div><u>b</u></div>");
    expect(html("see docs", { start: 4, end: 8, style: "link", href: "https://x.example/?a=1&b=2" })).toBe(
      '<div>see <a href="https://x.example/?a=1&amp;b=2">docs</a></div>',
    );
  });

  it("counts positions the way the apps do, past emoji and line endings", () => {
    expect(html("👋🏽 hi\r\nyou", { start: 5, end: 7, style: "bold" }, { start: 9, end: 12, style: "italic" })).toBe(
      "<div>👋🏽 <b>hi</b></div><div><i>you</i></div>",
    );
  });

  it("makes real lists out of bulleted and numbered lines", () => {
    expect(html("Bring:\n• cake\n• tea\n\n1. Meet\n2. Eat", { start: 9, end: 13, style: "bold" })).toBe(
      '<div>Bring:</div><ul><li><b>cake</b></li><li>tea</li></ul><div><br></div><ol><li value="1">Meet</li><li value="2">Eat</li></ol>',
    );
    expect(html("2026. Good year")).toBe("<div>2026. Good year</div>");
  });

  it("keeps blank lines and spacing", () => {
    expect(html("a\n\n  b  c")).toBe("<div>a</div><div><br></div><div>&nbsp; b&nbsp; c</div>");
  });

  it("turns fonts, sizes and colors into inline styles, inside any link", () => {
    expect(
      html(
        "one two",
        { start: 0, end: 7, style: "font", value: "times" },
        { start: 0, end: 3, style: "size", value: "large" },
        { start: 0, end: 3, style: "color", value: "red" },
        { start: 0, end: 3, style: "bold" },
        { start: 0, end: 3, style: "link", href: "https://x.example" },
      ),
    ).toBe(
      `<div><a href="https://x.example"><span style="font-family:'Times New Roman',Times,serif;font-size:140%;color:#c5352b"><b>one</b></span></a>` +
        `<span style="font-family:'Times New Roman',Times,serif"> two</span></div>`,
    );
  });

  it("keeps highlighted text dark, unless it has a color of its own", () => {
    expect(html("hi", { start: 0, end: 2, style: "highlight", value: "yellow" })).toBe('<div><span style="background-color:#fff1a8;color:#1f1f1f">hi</span></div>');
    expect(html("hi", { start: 0, end: 2, style: "highlight", value: "yellow" }, { start: 0, end: 2, style: "color", value: "blue" })).toBe(
      '<div><span style="color:#1d5fd1;background-color:#fff1a8">hi</span></div>',
    );
  });

  it("takes only the fonts, sizes and colors it knows", () => {
    const bad = [
      { start: 0, end: 2, style: "color", value: "red;background:url(https://x.example)" },
      { start: 0, end: 2, style: "color", value: "constructor" },
      { start: 0, end: 2, style: "font" },
      { start: 0, end: 2, style: "size", value: 40 },
      { start: 0, end: 2, style: "highlight", value: ["yellow"] },
    ];
    expect(cleanMarks("text", bad)).toEqual([]);
    expect(cleanMarks("text", [{ start: 0, end: 2, style: "size", value: "huge", href: "x" }])).toEqual([{ start: 0, end: 2, style: "size", value: "huge" }]);
  });

  it("escapes text, and drops marks that are broken or link somewhere unsafe", () => {
    expect(html('<img src=x onerror="a()">')).toBe("<div>&lt;img src=x onerror=&quot;a()&quot;&gt;</div>");
    const bad = [
      { start: 0, end: 2, style: "link", href: "javascript:alert(1)" },
      { start: 0, end: 2, style: "link", href: "https://x.example/ onclick=a" },
      { start: 0, end: 2, style: "script" },
      { start: 0, end: 2, style: "constructor" },
      { start: 2, end: 2, style: "bold" },
      { start: -1, end: 2, style: "bold" },
      null,
    ];
    expect(cleanMarks("text", bad)).toEqual([]);
    expect(cleanMarks("text", "nope")).toEqual([]);
    expect(cleanMarks("text", [{ start: 2, end: 99, style: "bold" }])).toEqual([{ start: 2, end: 4, style: "bold" }]);
  });
});

describe("formatting on a draft", () => {
  const marks = [{ start: 0, end: 3, style: "bold" as const }];

  it("is saved with it, survives Undo and goes out as HTML beside the plain text", async () => {
    const { call } = await signedInApp();
    const draft = await call<Draft>("/api/drafts", { body: { threadId: "demo-dinner", body: "Yes please" } });
    expect(draft).toMatchObject({ marks: [], bcc: "", signature: true });
    await call(`/api/drafts/${draft.id}`, { method: "PATCH", body: { marks, bcc: "sam@example.net" } });
    const held = await call<{ actionId: number }>(`/api/drafts/${draft.id}/send`, { body: { undoable: true } });
    await call(`/api/actions/${held.actionId}/undo`, { method: "POST" });
    expect(await call<Draft>(`/api/drafts/${draft.id}`)).toMatchObject({ body: "Yes please", marks, bcc: "sam@example.net" });
    await call(`/api/drafts/${draft.id}/send`, { method: "POST" });
    const sent = (await call<ThreadDetail>("/api/threads/demo-dinner")).messages.at(-1)!;
    expect(sent).toMatchObject({ bodyText: "Yes please", bodyHtml: "<div><b>Yes</b> please</div>", bcc: "sam@example.net" });
  });

  it("goes when an app that doesn't know about it changes the words", async () => {
    const draft = await mailbox.createDraft(human(), { threadId: "demo-dinner", body: "Yes please", marks });
    expect((await mailbox.updateDraft(human(), draft.id, { body: "Yes please", to: "a@x.example" })).marks).toEqual(marks);
    expect((await mailbox.updateDraft(human(), draft.id, { body: "Oh, yes please" })).marks).toEqual([]);
  });

  const looks = [
    { start: 0, end: 3, style: "color" as const, value: "red" },
    { start: 4, end: 10, style: "highlight" as const, value: "yellow" },
  ];

  it("keeps fonts and colors through saving, Undo Send and Send Later", async () => {
    const { call } = await signedInApp();
    const draft = await call<Draft>("/api/drafts", { body: { threadId: "demo-dinner", body: "Yes please", marks: looks } });
    expect(draft.marks).toEqual(looks);
    const held = await call<{ actionId: number }>(`/api/drafts/${draft.id}/send`, { body: { undoable: true } });
    await call(`/api/actions/${held.actionId}/undo`, { method: "POST" });
    await call(`/api/drafts/${draft.id}/send`, { body: { at: Date.now() + 3_600_000 } });
    expect((await call<Draft[]>("/api/drafts?status=scheduled"))[0]!.marks).toEqual(looks);
    expect((await call<Draft>(`/api/drafts/${draft.id}/cancel-send`, { method: "POST" })).marks).toEqual(looks);
    await call(`/api/drafts/${draft.id}/send`, { method: "POST" });
    expect((await call<ThreadDetail>("/api/threads/demo-dinner")).messages.at(-1)!.bodyHtml).toBe(
      '<div><span style="color:#c5352b">Yes</span> <span style="background-color:#fff1a8;color:#1f1f1f">please</span></div>',
    );
  });

  it("hides fonts and colors from an app that can't read them, and keeps them while the words stay", async () => {
    const { env, call } = await signedInApp();
    const { call: old } = await signedInApp(env, "1");
    const { id } = await call<Draft>("/api/drafts", { body: { threadId: "demo-dinner", body: "Yes please", marks: [...marks, ...looks] } });
    expect((await old<Draft>(`/api/drafts/${id}`)).marks).toEqual(marks);
    expect((await old<Draft[]>("/api/drafts")).find((d) => d.id === id)!.marks).toEqual(marks);
    expect((await old<Draft>(`/api/drafts/${id}`, { method: "PATCH", body: { body: "Yes please", marks: [], to: "a@x.example" } })).marks).toEqual([]);
    expect((await call<Draft>(`/api/drafts/${id}`)).marks).toEqual(looks);
    await old(`/api/drafts/${id}`, { method: "PATCH", body: { body: "Oh, yes", marks: [] } });
    expect((await call<Draft>(`/api/drafts/${id}`)).marks).toEqual([]);

    const signature = { text: "You", marks: [{ start: 0, end: 3, style: "font", value: "georgia" }] };
    await call("/api/signature", { method: "PUT", body: signature });
    expect(await old("/api/signature")).toEqual({ text: "You", marks: [] });
    await old("/api/signature", { method: "PUT", body: { text: "You", marks: [] } });
    expect(await call("/api/signature")).toEqual(signature);
  });

  it("adds no HTML to a message without any", async () => {
    expect((await outgoing({ threadId: "demo-dinner", body: "Yes\n1. ok" })).html).toBeUndefined();
    expect((await outgoing({ threadId: "demo-dinner", body: "• ok" })).html).toBe("<ul><li>ok</li></ul>");
  });
});

describe("Bcc", () => {
  it("is its own header, left out when empty, and enough on its own", async () => {
    expect(buildMessage({ ...mail, bcc: "Sam Lee <sam@example.net>" })[0]).toContain("\r\nBcc: Sam Lee <sam@example.net>\r\n");
    expect(buildMessage(mail)[0]).not.toContain("Bcc");
    const only = await outgoing({ to: "", bcc: "sam@example.net", subject: "Party", body: "Shh" });
    expect(only.bcc).toBe("sam@example.net");
    expect(buildMessage(only)[0]).not.toMatch(/^To:/m);
  });

  it("can't be slipped in through another field, or by an agent", async () => {
    expect(buildMessage({ ...mail, to: "ana@x.example\r\nBcc: spy@x.example" })[0]).not.toMatch(/^Bcc:/m);
    await handleRpc(
      { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "draft_email", arguments: { to: "a@x.example", bcc: "spy@x.example", subject: "Hi", body: "Hi", reason: "test" } } },
      { db, provider },
    );
    await mailbox.createDraft({ ...human(), actor: "agent", reason: "test" }, { to: "a@x.example", bcc: "spy@x.example", subject: "Hi", body: "Hi" });
    const drafts = await mailbox.listDrafts(db);
    expect(drafts.map((d) => d.bcc)).toEqual(["", ""]);
  });

  it("is read back from sent mail", () => {
    const headers = [{ name: "From", value: "you@example.com" }, { name: "Bcc", value: "sam@example.net" }];
    expect(parseGmailMessage({ id: "m", threadId: "t", payload: { headers } }).bcc).toBe("sam@example.net");
  });
});

describe("the signature", () => {
  const sri = { text: "You\nexample.com", marks: [{ start: 4, end: 15, style: "link", href: "https://example.com" }] };
  const sigHtml = '<div>You</div><div><a href="https://example.com">example.com</a></div>';

  it("goes below what you wrote, and above a forwarded email", async () => {
    await setSignature(db, sri);
    expect(await outgoing({ threadId: "demo-dinner", body: "See you\n" })).toMatchObject({
      body: "See you\n\nYou\nexample.com",
      html: `<div>See you</div><br>${sigHtml}`,
    });
    const forward = await outgoing({ threadId: "demo-invoice", forwardOf: "demo-invoice-0", to: "a@x.example", body: "FYI" });
    expect(forward.body).toMatch(/^FYI\n\nYou\nexample\.com\n\n-+ Forwarded/);
    expect(forward.html!.startsWith(`<div>FYI</div><br>${sigHtml}<br><div>-`)).toBe(true);
  });

  it("can be left off one email, and needs no HTML when it's plain", async () => {
    await setSignature(db, { text: "You" });
    const plain = await outgoing({ threadId: "demo-dinner", body: "Hi" });
    expect(plain).toMatchObject({ body: "Hi\n\nYou" });
    expect(plain.html).toBeUndefined();
    expect((await outgoing({ threadId: "demo-dinner", body: "Hi", signature: false })).body).toBe("Hi");
  });

  it("is set through the app, and cleaned", async () => {
    const { call } = await signedInApp();
    expect(await call("/api/signature")).toEqual({ text: "", marks: [] });
    await call("/api/signature", { method: "PUT", body: { text: "You\n\n", marks: [{ start: 0, end: 3, style: "bold" }, { start: 0, end: 3, style: "link", href: "javascript:1" }] } });
    expect(await call("/api/signature")).toEqual({ text: "You", marks: [{ start: 0, end: 3, style: "bold" }] });
    await expect(call("/api/signature", { method: "PUT", body: {} })).rejects.toThrow(/400/);
    await expect(call("/api/signature", { method: "PUT", body: { text: "x".repeat(5000) } })).rejects.toThrow(/too long/);
  });
});

describe("contacts", () => {
  const DAY = 24 * 60 * 60 * 1000;
  const message = (id: string, daysAgo: number, from: string, rest: Partial<ParsedMessage> = {}): ParsedMessage => ({
    id, threadId: id, labelIds: [], fromName: from.split("@")[0]!, fromEmail: from, to: "you@example.com", cc: "", bcc: "", replyTo: "", subject: "", date: Date.now() - daysAgo * DAY,
    snippet: "", bodyText: "", bodyHtml: "", messageIdHeader: "", referencesHeader: "", attachments: [], ...rest,
  });

  it("puts people you've written to first, and leaves out machines", async () => {
    const empty = makeDb();
    await empty.prepare("INSERT INTO account (id, email) VALUES (1, 'you@example.com')").run();
    const mails = [
      message("1", 0, "news@shop.example"),
      message("2", 0, "no-reply@bank.example"),
      message("3", 5, "you@example.com", { to: "Old Pal <pal@x.example>", bcc: "quiet@x.example" }),
      message("4", 6, "you@example.com", { to: "pal@x.example" }),
      message("5", 9, "pal@x.example", { fromName: "Paloma Diaz", cc: '"Ruiz, Ana" <ana@x.example>' }),
      message("6", 400, "you@example.com", { to: "ancient@x.example" }),
    ];
    for (const m of mails) await upsertThread(empty, m.id, [m], null);
    const people = await listContacts(empty);
    expect(people.slice(0, 3).map((p) => p.email)).toEqual(["pal@x.example", "quiet@x.example", "ancient@x.example"]);
    expect(people[0]!.name).toBe("Paloma Diaz");
    expect(people).toContainEqual({ name: "Ruiz, Ana", email: "ana@x.example" });
    expect(people.map((p) => p.email)).not.toContain("no-reply@bank.example");
  });

  it("answers the app", async () => {
    const { call } = await signedInApp();
    const people = await call<Contact[]>("/api/contacts");
    expect(people.slice(0, 2).map((p) => p.name).sort()).toEqual(["Ana Ruiz", "Leo Martin"]);
    expect(await getMessages(db, "demo-dinner")).toHaveLength(1);
  });
});

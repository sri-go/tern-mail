import { beforeEach, describe, expect, it } from "vitest";
import type { Db } from "../src/worker/db";
import { getMessages, getThreadRow, listThreads } from "../src/worker/db";
import { seedDemo } from "../src/worker/demo";
import * as mailbox from "../src/worker/mailbox";
import { handleRpc, TOOLS } from "../src/worker/mcp";
import { DemoProvider } from "../src/worker/provider";
import { makeDb } from "./sqlite-db";

let db: Db;
let provider: DemoProvider;
const agent = (reason = "test"): mailbox.Ctx => ({ db, provider, actor: "agent", reason });
const human = (): mailbox.Ctx => ({ db, provider, actor: "human" });

beforeEach(async () => {
  db = makeDb();
  provider = new DemoProvider(db);
  await seedDemo(db);
});

describe("mailbox actions", () => {
  it("archives with a logged reason and undoes it", async () => {
    const res = await mailbox.archive(agent("Newsletter, nothing to do"), "demo-newsletter");
    expect(res.changed).toBe(true);
    expect((await getThreadRow(db, "demo-newsletter"))!.inInbox).toBe(false);
    const [action] = await mailbox.listActions(db);
    expect(action).toMatchObject({ actor: "agent", kind: "archive", reason: "Newsletter, nothing to do", canUndo: true });

    await mailbox.undoAction(human(), action!.id);
    expect((await getThreadRow(db, "demo-newsletter"))!.inInbox).toBe(true);
    expect((await mailbox.listActions(db))[0]!.canUndo).toBe(false);
  });

  it("logs nothing when a change does nothing", async () => {
    const res = await mailbox.archive(agent(), "demo-old");
    expect(res).toMatchObject({ actionId: null, changed: false });
    expect(await mailbox.listActions(db)).toHaveLength(0);
  });

  it("snoozes out of the inbox and wakes back up unread", async () => {
    const until = Date.now() + 60_000;
    await mailbox.snooze(agent(), "demo-landlord", until);
    let t = (await getThreadRow(db, "demo-landlord"))!;
    expect(t.inInbox).toBe(false);
    expect(t.snoozedUntil).toBe(until);
    expect((await listThreads(db, { mailbox: "snoozed" })).map((x) => x.id)).toEqual(["demo-landlord"]);

    await db.prepare("UPDATE threads SET snoozed_until = ? WHERE id = ?").bind(Date.now() - 1, "demo-landlord").run();
    expect(await mailbox.wakeSnoozed(db, provider)).toBe(1);
    t = (await getThreadRow(db, "demo-landlord"))!;
    expect(t.inInbox).toBe(true);
    expect(t.unread).toBe(true);
    expect(t.snoozedUntil).toBeNull();
  });

  it("undoing a snooze restores the inbox", async () => {
    const { actionId } = await mailbox.snooze(agent(), "demo-dinner", Date.now() + 3_600_000);
    await mailbox.undoAction(human(), actionId!);
    const t = (await getThreadRow(db, "demo-dinner"))!;
    expect(t.inInbox).toBe(true);
    expect(t.snoozedUntil).toBeNull();
  });

  it("creates a label on first use and refuses protected ones", async () => {
    await mailbox.label(agent(), "demo-recruiter", ["Hiring", "Follow up"], []);
    const t = (await getThreadRow(db, "demo-recruiter"))!;
    expect(t.labels).toContain("Label_hiring");
    expect(t.labels).toContain("Label_follow_up");
    await expect(mailbox.label(agent(), "demo-recruiter", ["TRASH"], [])).rejects.toThrow(/can't be set/);
  });
});

describe("drafts", () => {
  it("addresses a reply to the last sender and reply-all to the rest, minus me", async () => {
    const r = await mailbox.replyRecipients(db, "demo-project", true);
    expect(r.to).toBe("Ana Ruiz <ana@northpeak.example>");
    expect(r.cc).toBe("Leo Martin <leo@northpeak.example>");
    expect(r.subject).toBe("Re: Q1 roadmap draft");
  });

  it("answers an earlier email of the thread when asked to", async () => {
    const [mine, leo, ana] = (await getMessages(db, "demo-project")).map((m) => m.id);
    const toLeo = await mailbox.replyRecipients(db, "demo-project", false, leo);
    expect(toLeo).toMatchObject({ to: "Leo Martin <leo@northpeak.example>", cc: "", inReplyTo: leo });
    // Your own goes to the people you wrote to.
    expect(await mailbox.replyRecipients(db, "demo-project", false, mine)).toMatchObject({ to: "Leo Martin <leo@northpeak.example>, Ana Ruiz <ana@northpeak.example>", inReplyTo: mine });
    // One that isn't in the thread doesn't count.
    expect(await mailbox.replyRecipients(db, "demo-project", false, "gone")).toMatchObject({ inReplyTo: ana });

    const draft = await mailbox.createDraft(human(), { threadId: "demo-project", body: "Will do.", to: toLeo.to, answering: leo });
    expect(draft).toMatchObject({ to: "Leo Martin <leo@northpeak.example>", inReplyToMessageId: leo });
  });

  it("lets agents draft but never send", async () => {
    const draft = await mailbox.createDraft(agent("Maya asked about Thursday"), { threadId: "demo-dinner", body: "Thursday works, 7:30 is great." });
    expect(draft).toMatchObject({ status: "pending", createdBy: "agent", to: "Maya Brooks <maya@example.org>", subject: "Re: Dinner Thursday?" });
    await expect(mailbox.sendDraft(agent(), draft.id)).rejects.toThrow(/Only you can send/);

    const sent = await mailbox.sendDraft(human(), draft.id);
    expect(sent.threadId).toBe("demo-dinner");
    const messages = await getMessages(db, "demo-dinner");
    expect(messages.at(-1)!.bodyText).toBe("Thursday works, 7:30 is great.");
    expect((await mailbox.getDraft(db, draft.id))!.status).toBe("sent");
    await expect(mailbox.sendDraft(human(), draft.id)).rejects.toThrow(/already sent/);
    expect((await mailbox.listActions(db)).find((a) => a.kind === "draft")!.canUndo).toBe(false);
  });

  it("undoing a draft action discards the draft", async () => {
    const draft = await mailbox.createDraft(agent(), { threadId: "demo-dinner", body: "Yes!" });
    const action = (await mailbox.listActions(db)).find((a) => a.kind === "draft")!;
    await mailbox.undoAction(human(), action.id);
    expect((await mailbox.getDraft(db, draft.id))!.status).toBe("discarded");
  });
});

describe("MCP", () => {
  const call = (name: string, args: Record<string, unknown>) =>
    handleRpc({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: args } }, { db, provider });

  it("initializes and lists tools, with no way to send", async () => {
    const init = (await handleRpc({ jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-06-18" } }, { db, provider })) as {
      result: { protocolVersion: string; instructions: string };
    };
    expect(init.result.protocolVersion).toBe("2025-06-18");
    expect(init.result.instructions).toMatch(/cannot send/);
    expect(TOOLS.map((t) => t.name).some((n) => /send/.test(n))).toBe(false);
  });

  it("requires a reason for changes and reports errors as tool results", async () => {
    const missing = (await call("archive_thread", { thread_id: "demo-promo" })) as { result: { isError: boolean } };
    expect(missing.result.isError).toBe(true);
    const ok = (await call("archive_thread", { thread_id: "demo-promo", reason: "Promotion" })) as { result: { isError?: boolean } };
    expect(ok.result.isError).toBeUndefined();
    expect((await getThreadRow(db, "demo-promo"))!.inInbox).toBe(false);
  });

  it("reads a thread as plain text", async () => {
    const res = (await call("get_thread", { thread_id: "demo-project" })) as { result: { content: { text: string }[] } };
    const thread = JSON.parse(res.result.content[0]!.text) as { messages: { body: string }[] };
    expect(thread.messages).toHaveLength(3);
  });

  it("searches with Gmail's filters, and refuses those it can't answer", async () => {
    const found = (await call("list_threads", { mailbox: "all", query: "from:leo roadmap" })) as { result: { content: { text: string }[] } };
    expect((JSON.parse(found.result.content[0]!.text) as { id: string }[]).map((t) => t.id)).toEqual(["demo-project"]);
    const refused = (await call("list_threads", { query: "larger:10M" })) as { result: { isError: boolean; content: { text: string }[] } };
    expect(refused.result.isError).toBe(true);
    expect(refused.result.content[0]!.text).toMatch(/larger:/);
  });

  it("only lets agents undo their own actions", async () => {
    const { actionId } = await mailbox.star(human(), "demo-dinner", true);
    const res = (await call("undo_action", { action_id: actionId })) as { result: { isError: boolean; content: { text: string }[] } };
    expect(res.result.isError).toBe(true);
    expect(res.result.content[0]!.text).toMatch(/their own/);
  });

  it("answers notifications with nothing", async () => {
    expect(await handleRpc({ jsonrpc: "2.0", method: "notifications/initialized" }, { db, provider })).toBeNull();
  });
});

describe("sections", () => {
  it("lists inbox, starred and labels with mail, and filters by label", async () => {
    const { listSections } = await import("../src/worker/db");
    const sections = await listSections(db);
    expect(sections.map((s) => s.name)).toEqual(["Inbox", "Starred", "Travel", "Receipts"]);
    expect(sections[0]!.count).toBe(12);
    expect(sections.find((s) => s.name === "Travel")!.count).toBe(1);
    const unread = async () => (await listSections(db)).map((s) => [s.name, s.unread]);
    const before = Object.fromEntries(await unread());
    expect(before.Inbox).toBe((await listThreads(db, { mailbox: "inbox" })).filter((t) => t.unread).length);
    expect(before.Travel).toBe(0);
    await mailbox.markRead(human(), "demo-flight", false);
    expect(Object.fromEntries(await unread())).toEqual({ ...before, Inbox: Number(before.Inbox) + 1, Travel: 1 });
    const travel = await listThreads(db, { mailbox: "label:Label_travel" });
    expect(travel.map((t) => t.id)).toEqual(["demo-flight"]);
    await mailbox.snooze(agent(), "demo-dinner", Date.now() + 60_000);
    expect((await listSections(db)).at(-1)).toMatchObject({ id: "snoozed", count: 1 });
  });

  it("takes mail out of its label's section when it's done or snoozed, and back on undo", async () => {
    const { listSections } = await import("../src/worker/db");
    const inTravel = async () => (await listThreads(db, { mailbox: "label:Label_travel" })).map((t) => t.id);
    const travel = async () => (await listSections(db)).find((s) => s.name === "Travel");

    const { actionId } = await mailbox.archive(human(), "demo-flight");
    expect(await inTravel()).toEqual([]);
    // Still listed, so the apps know its name; it keeps its label too.
    expect(await travel()).toEqual({ id: "label:Label_travel", name: "Travel", count: 0, unread: 0 });
    expect((await getThreadRow(db, "demo-flight"))!.labels).toContain("Label_travel");

    await mailbox.undoAction(human(), actionId!);
    expect(await inTravel()).toEqual(["demo-flight"]);
    await mailbox.snooze(human(), "demo-flight", Date.now() + 60_000);
    expect(await inTravel()).toEqual([]);
  });

  it("leaves out labels the sorter didn't make, even ones with mail", async () => {
    const { listSections, upsertLabel } = await import("../src/worker/db");
    await upsertLabel(db, { id: "Label_other", name: "[Superhuman]/AI/Marketing", type: "user" });
    await db.prepare("UPDATE threads SET label_ids = ? WHERE id = ?").bind(JSON.stringify(["INBOX", "Label_other"]), "demo-dinner").run();
    expect((await listSections(db)).map((s) => s.name)).not.toContain("[Superhuman]/AI/Marketing");
  });
});

import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { ActionRecord, Draft, SendResult, ThreadDetail } from "../src/shared/types";
import type { Db } from "../src/worker/db";
import { getMessages } from "../src/worker/db";
import { seedDemo } from "../src/worker/demo";
import { GmailError } from "../src/worker/gmail";
import { syncAndSort } from "../src/worker/index";
import * as mailbox from "../src/worker/mailbox";
import { handleRpc } from "../src/worker/mcp";
import { DemoProvider } from "../src/worker/provider";
import { signedInApp } from "./api";
import { makeDb } from "./sqlite-db";

const MIN = 60_000;
const HOUR = 60 * MIN;
const START = new Date("2026-03-02T09:00:00Z").getTime();

let db: Db;
let provider: DemoProvider;
const human = (): mailbox.Ctx => ({ db, provider, actor: "human" });
const agent = (): mailbox.Ctx => ({ db, provider, actor: "agent", reason: "test" });
const reply = (body = "Thursday works.") => mailbox.createDraft(human(), { threadId: "demo-dinner", body });
const sentBodies = async () => (await getMessages(db, "demo-dinner")).slice(1).map((m) => m.bodyText);

beforeEach(async () => {
  vi.useFakeTimers({ now: START, toFake: ["Date"] });
  db = makeDb();
  provider = new DemoProvider(db);
  await seedDemo(db);
});
afterEach(() => {
  vi.useRealTimers();
  vi.restoreAllMocks();
});

describe("scheduled sends", () => {
  it("go out once their time comes, and only once", async () => {
    const draft = await reply();
    await mailbox.scheduleSend(human(), draft.id, START + HOUR);
    expect(await mailbox.listDrafts(db)).toHaveLength(0);
    expect(await mailbox.listDrafts(db, "scheduled")).toMatchObject([{ id: draft.id, status: "pending", sendAt: START + HOUR }]);

    vi.setSystemTime(START + HOUR - 1);
    expect(await mailbox.sendDue(db, provider)).toBe(0);
    expect(await sentBodies()).toEqual([]);

    vi.setSystemTime(START + HOUR);
    await Promise.all([mailbox.sendDue(db, provider), mailbox.sendDue(db, provider)]);
    await mailbox.sendDue(db, provider);
    expect(await sentBodies()).toEqual(["Thursday works."]);
    expect((await mailbox.getDraft(db, draft.id))!.status).toBe("sent");
    expect(await mailbox.listDrafts(db, "scheduled")).toHaveLength(0);
    const log = await mailbox.listActions(db);
    expect(log.map((a) => a.kind)).toEqual(["send", "schedule_send", "draft"]);
    expect(log.some((a) => a.canUndo)).toBe(false);
  });

  it("can be taken back until they go, by undoing them or by cancelling", async () => {
    const draft = await reply();
    const first = await mailbox.scheduleSend(human(), draft.id, START + HOUR);
    await mailbox.undoAction(human(), first.actionId);
    expect(await mailbox.listDrafts(db)).toMatchObject([{ id: draft.id, sendAt: null, body: "Thursday works." }]);

    await mailbox.scheduleSend(human(), draft.id, START + HOUR);
    await mailbox.cancelSend(human(), draft.id);
    expect((await mailbox.listActions(db)).filter((a) => a.kind === "schedule_send").every((a) => a.undoneAt !== null && !a.canUndo)).toBe(true);
    vi.setSystemTime(START + 2 * HOUR);
    expect(await mailbox.sendDue(db, provider)).toBe(0);

    const { actionId } = await mailbox.scheduleSend(human(), draft.id, START + 3 * HOUR);
    vi.setSystemTime(START + 3 * HOUR);
    await mailbox.sendDue(db, provider);
    await expect(mailbox.cancelSend(human(), draft.id)).rejects.toThrow(/too late/);
    await expect(mailbox.undoAction(human(), actionId)).rejects.toThrow(/can't be undone/);
  });

  it("can't be edited, discarded or scheduled twice while they wait, but can be sent now", async () => {
    const draft = await reply();
    await mailbox.scheduleSend(human(), draft.id, START + HOUR);
    await expect(mailbox.updateDraft(human(), draft.id, { body: "Changed" })).rejects.toThrow(/Cancel the send/);
    await expect(mailbox.discardDraft(human(), draft.id)).rejects.toThrow();
    await expect(mailbox.scheduleSend(human(), draft.id, START + 2 * HOUR)).rejects.toThrow(/already on its way/);
    await mailbox.sendDraft(human(), draft.id);
    expect(await sentBodies()).toEqual(["Thursday works."]);
    vi.setSystemTime(START + HOUR);
    expect(await mailbox.sendDue(db, provider)).toBe(0);
  });

  it("need a time in the next year", async () => {
    const draft = await reply();
    for (const at of [START, START - 1, NaN, START + 400 * 24 * HOUR]) {
      await expect(mailbox.scheduleSend(human(), draft.id, at)).rejects.toThrow();
    }
    expect(await mailbox.listDrafts(db, "scheduled")).toHaveLength(0);
  });
});

describe("files on a scheduled send", () => {
  const withFile = async (size: number) => {
    const draft = await reply("See attached.");
    const file = await mailbox.addAttachment(human(), draft.id, { filename: "a.txt", mimeType: "text/plain", size });
    return { draft, file };
  };

  it("are locked while it waits and go out with it", async () => {
    const { draft, file } = await withFile(5);
    await mailbox.addChunk(human(), draft.id, file.id, 0, "aGVsbG8=");
    await mailbox.scheduleSend(human(), draft.id, START + HOUR);
    await expect(mailbox.removeAttachment(human(), draft.id, file.id)).rejects.toThrow(/Cancel the send/);
    await expect(mailbox.addAttachment(human(), draft.id, { filename: "b.txt", size: 1 })).rejects.toThrow(/Cancel the send/);
    const send = vi.spyOn(provider, "send");
    vi.setSystemTime(START + HOUR);
    await mailbox.sendDue(db, provider);
    expect(send.mock.calls[0]![0].attachments).toMatchObject([{ filename: "a.txt" }]);
    expect((await mailbox.getDraft(db, draft.id))!.attachments).toEqual([]);
  });

  it("have to be uploaded before it can be scheduled", async () => {
    const { draft } = await withFile(5);
    await expect(mailbox.scheduleSend(human(), draft.id, START + HOUR)).rejects.toThrow(/didn't finish uploading/);
  });
});

describe("agents and scheduled sends", () => {
  it("can't schedule, cancel or send, or see a scheduled draft in the queue", async () => {
    const draft = await mailbox.createDraft(agent(), { threadId: "demo-dinner", body: "Yes!" });
    await expect(mailbox.scheduleSend(agent(), draft.id, START + HOUR)).rejects.toMatchObject({ status: 403 });
    vi.setSystemTime(START + 2 * HOUR);
    await mailbox.sendDue(db, provider);
    expect(await sentBodies()).toEqual([]);

    await mailbox.scheduleSend(human(), draft.id, START + 3 * HOUR);
    await expect(mailbox.cancelSend(agent(), draft.id)).rejects.toMatchObject({ status: 403 });
    expect(await mailbox.listDrafts(db)).toHaveLength(0);

    // Undoing its own "drafted" entry must not throw away what the person has already sent off.
    const drafted = (await mailbox.listActions(db)).find((a) => a.kind === "draft")!;
    const res = (await handleRpc(
      { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "undo_action", arguments: { action_id: drafted.id } } },
      { db, provider },
    )) as { result: { isError: boolean } };
    expect(res.result.isError).toBe(true);
    expect(await mailbox.listDrafts(db, "scheduled")).toHaveLength(1);
  });
});

describe("a scheduled send that fails", () => {
  beforeEach(() => void vi.spyOn(console, "error").mockImplementation(() => undefined));

  const failing = async (err: Error) => {
    const draft = await reply();
    await mailbox.scheduleSend(human(), draft.id, START + HOUR);
    const send = vi.spyOn(provider, "send").mockRejectedValue(err);
    vi.setSystemTime(START + HOUR);
    await mailbox.sendDue(db, provider);
    return { draft, send, now: () => mailbox.getDraft(db, draft.id).then((d) => d!) };
  };

  it("comes back to review with the reason when Gmail refuses it", async () => {
    const { send, now } = await failing(new GmailError("Google refused the token refresh. Sign in again.", 401));
    expect(await now()).toMatchObject({ status: "pending", sendAt: null, sendError: expect.stringMatching(/^Not sent\. .*Sign in again/) });
    expect(await mailbox.listDrafts(db)).toHaveLength(1);
    expect((await mailbox.listActions(db))[0]).toMatchObject({ kind: "send_failed", actor: "human" });
    await mailbox.sendDue(db, provider);
    expect(send).toHaveBeenCalledTimes(1);
  });

  it("is never retried when it may have gone out", async () => {
    const { send, now } = await failing(new TypeError("network connection lost"));
    expect((await now()).sendError).toMatch(/may have gone out/);
    vi.setSystemTime(START + 2 * HOUR);
    await mailbox.sendDue(db, provider);
    expect(send).toHaveBeenCalledTimes(1);
  });

  it("is tried again while Gmail is busy, then given back", async () => {
    const { send, now } = await failing(new GmailError("Too many requests", 429));
    expect(await now()).toMatchObject({ status: "pending", sendAt: START + HOUR, sendError: null });
    vi.setSystemTime(START + HOUR + 31 * MIN);
    await mailbox.sendDue(db, provider);
    expect(send).toHaveBeenCalledTimes(2);
    expect(await now()).toMatchObject({ sendAt: null, sendError: expect.stringMatching(/^Not sent/) });
  });

  it("comes back to review when the run was cut off mid-send", async () => {
    const draft = await reply();
    await mailbox.scheduleSend(human(), draft.id, START + HOUR);
    await db.prepare("UPDATE drafts SET status = 'sent', updated_at = ? WHERE id = ?").bind(START + HOUR, draft.id).run();
    vi.setSystemTime(START + HOUR + 2 * MIN);
    await mailbox.sendDue(db, provider);
    expect((await mailbox.getDraft(db, draft.id))!.status).toBe("sent");
    vi.setSystemTime(START + HOUR + 6 * MIN);
    await mailbox.sendDue(db, provider);
    expect(await mailbox.getDraft(db, draft.id)).toMatchObject({ status: "pending", sendAt: null, sendError: expect.stringMatching(/Check Sent/) });
    expect(await sentBodies()).toEqual([]);
  });

  it("doesn't stop the others", async () => {
    const [a, b] = [await reply("one"), await reply("two")];
    await mailbox.scheduleSend(human(), a.id, START + HOUR);
    await mailbox.scheduleSend(human(), b.id, START + HOUR + 1);
    vi.spyOn(provider, "send").mockRejectedValueOnce(new GmailError("Bad request", 400));
    vi.setSystemTime(START + 2 * HOUR);
    await mailbox.sendDue(db, provider);
    expect(await sentBodies()).toEqual(["two"]);
  });
});

describe("the send API", () => {
  const dinner = { threadId: "demo-dinner", body: "See you there." };

  it("holds an undoable send for the chosen seconds, and undo takes it back", async () => {
    const { call } = await signedInApp();
    expect(await call("/api/undo-send")).toEqual({ seconds: 10, choices: [0, 5, 10, 20] });
    const draft = await call<Draft>("/api/drafts", { body: dinner });
    const held = await call<SendResult>(`/api/drafts/${draft.id}/send`, { body: { undoable: true } });
    expect(held).toMatchObject({ sendAt: START + 10_000, undoSeconds: 10 });
    expect((await call<ThreadDetail>("/api/threads/demo-dinner")).messages).toHaveLength(1);

    await call(`/api/actions/${held.actionId}/undo`, { method: "POST" });
    expect(await call<Draft[]>("/api/drafts")).toMatchObject([{ id: draft.id, sendAt: null }]);
  });

  it("sends at once with Undo Send off, and for apps that don't ask for a hold", async () => {
    const { call } = await signedInApp();
    const old = await call<Draft>("/api/drafts", { body: dinner });
    expect(await call<SendResult>(`/api/drafts/${old.id}/send`, { method: "POST" })).toMatchObject({ actionId: null, messageId: expect.any(String) });

    await call("/api/undo-send", { body: { seconds: 0 } });
    vi.setSystemTime(START + 1);
    const draft = await call<Draft>("/api/drafts", { body: dinner });
    expect((await call<SendResult>(`/api/drafts/${draft.id}/send`, { body: { undoable: true } })).actionId).toBeNull();
    expect(await call<Draft[]>("/api/drafts?status=sent")).toHaveLength(2);
    await expect(call("/api/undo-send", { body: { seconds: 45 } })).rejects.toThrow(/400/);
  });

  it("lists a scheduled send, cancels it, and the schedule sends it with read status", async () => {
    const { env, call } = await signedInApp();
    const draft = await call<Draft>("/api/drafts", { body: dinner });
    await call(`/api/drafts/${draft.id}/send`, { body: { at: START + HOUR } });
    expect(await call<Draft[]>("/api/drafts?status=scheduled")).toMatchObject([{ id: draft.id, sendAt: START + HOUR }]);
    expect(await call<Draft[]>("/api/drafts")).toHaveLength(0);

    await call(`/api/drafts/${draft.id}/cancel-send`, { method: "POST" });
    expect(await call<Draft[]>("/api/drafts?status=scheduled")).toHaveLength(0);

    await call(`/api/drafts/${draft.id}/send`, { body: { at: START + HOUR } });
    vi.setSystemTime(START + HOUR + MIN);
    await syncAndSort(env as never, env.DB as Db);
    const { messages } = await call<ThreadDetail>("/api/threads/demo-dinner");
    expect(messages.at(-1)).toMatchObject({ bodyText: "See you there.", readStatus: { opens: 0 } });
    expect((await call<ActionRecord[]>("/api/actions"))[0]!.kind).toBe("send");
  });
});

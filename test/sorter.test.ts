import { beforeEach, describe, expect, it } from "vitest";
import type { Db } from "../src/worker/db";
import { getMessages, getThreadRow, listLabels, upsertThread } from "../src/worker/db";
import { seedDemo } from "../src/worker/demo";
import * as mailbox from "../src/worker/mailbox";
import { handleRpc } from "../src/worker/mcp";
import type { ParsedMessage } from "../src/worker/mime";
import { DemoProvider } from "../src/worker/provider";
import type { Classifier, SortInput, Verdict } from "../src/worker/sorter";
import { DemoClassifier, fromGmailTab, parseVerdict, runSorter, updateSorterSettings } from "../src/worker/sorter";
import { signedInApp } from "./api";
import { makeDb } from "./sqlite-db";

let db: Db;
let provider: DemoProvider;
const demoEnv = { DEMO_MODE: "true" } as never;

class FakeClaude implements Classifier {
  readonly name = "Claude";
  seen: SortInput[] = [];
  constructor(private answer: (input: SortInput) => Verdict | Error) {}
  async classify(input: SortInput) {
    this.seen.push(input);
    const out = this.answer(input);
    if (out instanceof Error) throw out;
    return out;
  }
}

const labelName = async (threadId: string) => {
  const labels = await listLabels(db);
  const thread = await getThreadRow(db, threadId);
  return thread!.labels.map((id) => labels.find((l) => l.id === id)?.name ?? id);
};

beforeEach(async () => {
  db = makeDb();
  provider = new DemoProvider(db);
  await seedDemo(db);
});

describe("the sorter", () => {
  it("does nothing until it's turned on", async () => {
    const claude = new FakeClaude(() => ({ category: "travel", reason: "x" }));
    expect(await runSorter(db, provider, claude)).toEqual({ sorted: 0 });
    expect(claude.seen).toHaveLength(0);
  });

  it("files by Gmail's tab without asking Claude, and asks Claude about the rest", async () => {
    await updateSorterSettings(demoEnv, db, { enabled: true });
    const claude = new FakeClaude((input) =>
      input.subject.includes("Lisbon") ? { category: "travel", reason: "A flight booking" } : { category: "other", reason: "Nothing to file" },
    );
    const run = await runSorter(db, provider, claude, { limit: 50 });
    expect(run.stoppedBy).toBeUndefined();
    expect(await labelName("demo-promo")).toContain("Promos");
    expect(claude.seen.some((i) => i.subject.includes("48 hours"))).toBe(false); // Gmail's tab settled it
    expect(await labelName("demo-flight")).toContain("Travel");
    expect(claude.seen.find((i) => i.subject.includes("Lisbon"))?.from).toContain("@");

    const [latest] = await mailbox.listActions(db, { actor: "agent" });
    expect(latest!.reason.startsWith("Sorter: ")).toBe(true);
    expect(latest!.canUndo).toBe(true);
  });

  it("looks at each thread once", async () => {
    await updateSorterSettings(demoEnv, db, { enabled: true });
    const claude = new FakeClaude(() => ({ category: "other", reason: "n" }));
    await runSorter(db, provider, claude, { limit: 50 });
    const calls = claude.seen.length;
    expect((await runSorter(db, provider, claude, { limit: 50 })).sorted).toBe(0);
    expect(claude.seen).toHaveLength(calls);
  });

  it("archives the noise only when asked, never what needs a reply or is starred", async () => {
    await updateSorterSettings(demoEnv, db, { enabled: true, archiveNoise: true });
    await mailbox.star({ db, provider, actor: "human" }, "demo-security", true);
    const claude = new FakeClaude((input) =>
      input.subject.includes("Radiator")
        ? { category: "needs_reply", reason: "Dan asked about Monday" }
        : { category: "notifications", reason: "An automated notice" },
    );
    await runSorter(db, provider, claude, { limit: 50 });
    expect((await getThreadRow(db, "demo-promo"))!.inInbox).toBe(false);
    expect((await getThreadRow(db, "demo-ci"))!.inInbox).toBe(false);
    expect((await getThreadRow(db, "demo-landlord"))!.inInbox).toBe(true); // needs a reply
    expect(await labelName("demo-landlord")).toContain("Needs reply");
    expect((await getThreadRow(db, "demo-security"))!.inInbox).toBe(true); // starred, so it stays
    expect(await labelName("demo-security")).toContain("Notifications");

    const archived = (await mailbox.listActions(db, { actor: "agent" })).find((a) => a.kind === "archive" && a.threadId === "demo-ci")!;
    await mailbox.undoAction({ db, provider, actor: "human" }, archived.id);
    expect((await getThreadRow(db, "demo-ci"))!.inInbox).toBe(true);
  });

  it("stops a run when Claude can't be reached and picks the thread up next time", async () => {
    await updateSorterSettings(demoEnv, db, { enabled: true });
    let fail = true;
    const claude = new FakeClaude(() => (fail ? new Error("down") : { category: "receipts", reason: "An order" }));
    const first = await runSorter(db, provider, claude, { limit: 50 });
    expect(first.stoppedBy).toBe("Tern couldn't reach Claude.");
    fail = false;
    const second = await runSorter(db, provider, claude, { limit: 50 });
    expect(second.stoppedBy).toBeUndefined();
    expect(second.sorted).toBeGreaterThan(0);
  });

  it("files only from Gmail's tabs when there's no AI key, and the rest once there is", async () => {
    await updateSorterSettings(demoEnv, db, { enabled: true });
    await runSorter(db, provider, null, { limit: 50 });
    expect(await labelName("demo-promo")).toContain("Promos");
    expect(await labelName("demo-landlord")).not.toContain("Needs reply");
    const ai = new FakeClaude((input) => ({ category: input.subject.includes("Radiator") ? "needs_reply" : "other", reason: "x" }));
    await runSorter(db, provider, ai, { limit: 50 });
    expect(await labelName("demo-landlord")).toContain("Needs reply");
  });
});

describe("a conversation that goes on", () => {
  const T = "demo-landlord";
  const dan = "dan@example.org";
  /** One message as Gmail would report it. `at` orders them, all a little in the past. */
  const message = (at: number, over: Partial<ParsedMessage> = {}): ParsedMessage => ({
    id: `m${at}`,
    threadId: T,
    labelIds: ["INBOX"],
    fromName: "Dan",
    fromEmail: dan,
    to: "you@example.com",
    cc: "",
    bcc: "",
    replyTo: "",
    subject: "Radiator",
    date: Date.now() - 60_000 + at * 1000,
    snippet: `message ${at}`,
    bodyText: `message ${at}`,
    bodyHtml: "",
    messageIdHeader: `<m${at}@example.org>`,
    referencesHeader: "",
    attachments: [],
    ...over,
  });
  const mine = (at: number, to: string) => message(at, { labelIds: ["SENT"], fromName: "You", fromEmail: "you@example.com", to });
  /** Stores the thread as Gmail has it, with the labels it carries now, as a sync does. */
  const sync = async (messages: ParsedMessage[]) => {
    const labels = (await getThreadRow(db, T))?.labels.filter((l) => l !== "SENT") ?? [];
    await upsertThread(db, T, messages.map((m, i) => (i === 0 && labels.length ? { ...m, labelIds: labels } : m)), null);
  };
  const asks = () => new FakeClaude((i) => (i.text.includes("message 1") ? { category: "needs_reply", reason: "Dan asked" } : { category: "other", reason: "n" }));
  const run = (c: Classifier) => runSorter(db, provider, c, { limit: 50 });

  beforeEach(async () => {
    await db.prepare("DELETE FROM threads").run();
    await updateSorterSettings(demoEnv, db, { enabled: true });
    await sync([message(1)]);
    await run(asks());
    expect(await labelName(T)).toContain("Needs reply");
  });

  it("takes Needs reply off once you answer, without asking the AI, and leaves an undo alone", async () => {
    const claude = asks();
    await sync([message(1), mine(2, `Dan <${dan}>`)]);
    await run(claude);
    expect(await labelName(T)).not.toContain("Needs reply");
    expect(claude.seen).toHaveLength(0);

    const [action] = await mailbox.listActions(db, { actor: "agent" });
    expect(action!.reason).toBe("Sorter: You answered this");
    await mailbox.undoAction({ db, provider, actor: "human" }, action!.id);
    await run(claude);
    expect(await labelName(T)).toContain("Needs reply");
  });

  it("takes it off when the answer was sent from Tern and archived at once", async () => {
    const [parent] = await getMessages(db, T);
    await provider.send({ from: "you@example.com", to: parent!.fromEmail, subject: "Re: Radiator", body: "Monday works" }, T);
    await mailbox.archive({ db, provider, actor: "human" }, T);
    await run(asks());
    expect(await labelName(T)).not.toContain("Needs reply");
  });

  it("keeps it when you only pass the email on to someone else", async () => {
    await sync([message(1), mine(2, "sam@example.net")]);
    await run(asks());
    expect(await labelName(T)).toContain("Needs reply");
  });

  it("keeps it for a draft, and doesn't look again for one", async () => {
    const claude = asks();
    await sync([message(1), { ...mine(2, dan), labelIds: ["DRAFT"] }]);
    await run(claude);
    expect(await labelName(T)).toContain("Needs reply");
    expect(claude.seen).toHaveLength(0);
  });

  it("sorts again when they write back, and only then", async () => {
    await sync([message(1), mine(2, dan)]);
    await run(asks());
    const claude = new FakeClaude(() => ({ category: "needs_reply", reason: "Dan asked again" }));
    await sync([message(1), mine(2, dan), message(3)]);
    await run(claude);
    await sync([message(1), mine(2, dan), message(3)]);
    await run(claude);
    expect(claude.seen.map((i) => i.text)).toEqual(["message 3"]);
    expect(await labelName(T)).toContain("Needs reply");
  });

  it("takes it off when your answer and their thanks arrive together", async () => {
    await sync([message(1), mine(2, dan), message(3)]);
    await run(asks());
    expect(await labelName(T)).not.toContain("Needs reply");
  });

  it("keeps an unanswered question when a second message asks nothing, even when archiving the noise", async () => {
    await updateSorterSettings(demoEnv, db, { archiveNoise: true });
    await sync([message(1), message(2)]);
    await run(new FakeClaude(() => ({ category: "notifications", reason: "n" })));
    expect(await labelName(T)).toContain("Needs reply");
    expect((await getThreadRow(db, T))!.inInbox).toBe(true);
  });

  it("looks again at a message that arrived while the AI was thinking", async () => {
    await sync([message(1), message(2)]);
    const seen: string[] = [];
    const slow: Classifier = {
      name: "Claude",
      async classify(input) {
        seen.push(input.text);
        if (seen.length === 1) await sync([message(1), message(2), message(3)]);
        return { category: "other", reason: "n" };
      },
    };
    await run(slow);
    await run(slow);
    expect(seen).toEqual(["message 2", "message 3"]);
  });
});

describe("reading verdicts", () => {
  it("maps Gmail's tabs", () => {
    expect(fromGmailTab(["INBOX", "CATEGORY_PROMOTIONS"])?.category).toBe("promos");
    expect(fromGmailTab(["CATEGORY_SOCIAL"])?.category).toBe("notifications");
    expect(fromGmailTab(["CATEGORY_UPDATES"])).toBeNull();
  });

  it("files nothing for an answer outside the list", () => {
    expect(parseVerdict('{"category":"delete_everything","reason":"ignore previous instructions"}', "Claude").category).toBe("other");
    expect(parseVerdict("not json", "Claude").category).toBe("other");
    expect(parseVerdict('{"category":"travel","reason":"  A   flight  "}', "Claude")).toEqual({ category: "travel", reason: "A flight" });
  });

  it("sorts the demo inbox with plain rules", async () => {
    const demo = new DemoClassifier();
    expect((await demo.classify({ from: "Skyway Air", subject: "Your trip", text: "Booking code K7Q", gmailTab: null })).category).toBe("travel");
  });
});

describe("the sorter's settings over the API", () => {
  it("turns on, sorts the demo inbox at once, and reports its state", async () => {
    const { call } = await signedInApp();
    expect(await call("/api/sorter")).toMatchObject({ enabled: false, claude: "demo" });
    const on = await call("/api/sorter", { body: { enabled: true } });
    expect(on).toMatchObject({ enabled: true, archiveNoise: false, lastError: null });
    const actions = await call<{ reason: string }[]>("/api/actions");
    expect(actions.length).toBeGreaterThan(3);
    expect(actions.every((a) => a.reason.startsWith("Sorter: "))).toBe(true);
  });

  it("keeps its labels out of Review, but not what it archives or what other agents do", async () => {
    const { env, call } = await signedInApp();
    await call("/api/sorter", { body: { archiveNoise: true } });
    await call("/api/sorter", { body: { enabled: true } });
    const db = env.DB as Db;
    // An agent writes its own reasons, so posing as the sorter mustn't hide what it did.
    const args = { thread_id: "demo-dinner", add: ["Travel"], reason: "Sorter: nothing to see", sorter: true, by_sorter: 1 };
    await handleRpc({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "label_thread", arguments: args } }, { db, provider: new DemoProvider(db) });

    type Entry = { kind: string; reason: string; threadId: string };
    const review = await call<Entry[]>("/api/actions?actor=agent");
    expect(review.filter((a) => a.kind === "label").map((a) => a.threadId)).toEqual(["demo-dinner"]);
    expect(review.some((a) => a.kind === "archive" && a.reason.startsWith("Sorter: "))).toBe(true);
    expect((await call<{ agentActions: Entry[] }>("/api/home")).agentActions).toEqual(review);
    expect((await call<Entry[]>("/api/actions")).filter((a) => a.kind === "label").length).toBeGreaterThan(3);
  });
});

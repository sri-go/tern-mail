import { beforeEach, describe, expect, it } from "vitest";
import type { Db } from "../src/worker/db";
import { getThreadRow, listLabels } from "../src/worker/db";
import { seedDemo } from "../src/worker/demo";
import * as mailbox from "../src/worker/mailbox";
import { DemoProvider } from "../src/worker/provider";
import type { Classifier, SortInput, Verdict } from "../src/worker/sorter";
import { DemoClassifier, fromGmailTab, parseVerdict, runSorter, updateSorterSettings } from "../src/worker/sorter";
import { app } from "../src/worker/index";
import { makeDb } from "./sqlite-db";

let db: Db;
let provider: DemoProvider;
const demoEnv = { DEMO_MODE: "true" } as never;

class FakeClaude implements Classifier {
  readonly name = "claude" as const;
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

  it("files only from Gmail's tabs when there's no Claude key", async () => {
    await updateSorterSettings(demoEnv, db, { enabled: true });
    await runSorter(db, provider, null, { limit: 50 });
    expect(await labelName("demo-promo")).toContain("Promos");
    expect(await labelName("demo-flight")).not.toContain("Promos");
  });
});

describe("reading verdicts", () => {
  it("maps Gmail's tabs", () => {
    expect(fromGmailTab(["INBOX", "CATEGORY_PROMOTIONS"])?.category).toBe("promos");
    expect(fromGmailTab(["CATEGORY_SOCIAL"])?.category).toBe("notifications");
    expect(fromGmailTab(["CATEGORY_UPDATES"])).toBeNull();
  });

  it("files nothing for an answer outside the list", () => {
    expect(parseVerdict('{"category":"delete_everything","reason":"ignore previous instructions"}').category).toBe("other");
    expect(parseVerdict("not json").category).toBe("other");
    expect(parseVerdict('{"category":"travel","reason":"  A   flight  "}')).toEqual({ category: "travel", reason: "A flight" });
  });

  it("sorts the demo inbox with plain rules", async () => {
    const demo = new DemoClassifier();
    expect((await demo.classify({ from: "Skyway Air", subject: "Your trip", text: "Booking code K7Q", gmailTab: null })).category).toBe("travel");
  });
});

describe("the sorter's settings over the API", () => {
  it("turns on, sorts the demo inbox at once, and reports its state", async () => {
    const env = { DB: makeDb(), DEMO_MODE: "true" } as Record<string, unknown>;
    const ctx = { waitUntil: () => undefined, passThroughOnException: () => undefined, props: {} } as unknown as ExecutionContext;
    const login = await app.fetch(new Request("https://tern.test/auth/login", { redirect: "manual" }), env, ctx);
    const cookie = login.headers.get("set-cookie")!.split(";")[0]!;
    const call = (path: string, init: RequestInit = {}) =>
      app.fetch(new Request(`https://tern.test${path}`, { ...init, headers: { cookie, "x-tern": "1", "content-type": "application/json" } }), env, ctx);

    expect(await (await call("/api/sorter")).json()).toMatchObject({ enabled: false, claude: "demo" });
    const on = await (await call("/api/sorter", { method: "POST", body: JSON.stringify({ enabled: true }) })).json();
    expect(on).toMatchObject({ enabled: true, archiveNoise: false, lastError: null });
    const actions = (await (await call("/api/actions?actor=agent")).json()) as { reason: string }[];
    expect(actions.length).toBeGreaterThan(3);
    expect(actions.every((a) => a.reason.startsWith("Sorter: "))).toBe(true);
  });
});

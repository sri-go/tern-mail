import { afterEach, beforeEach, expect, it, vi } from "vitest";
import type { Db } from "../src/worker/db";
import { getSetting, setSetting } from "../src/worker/db";
import { seedDemo } from "../src/worker/demo";
import type { Env } from "../src/worker/env";
import { listActions } from "../src/worker/mailbox";
import type { Trial } from "../src/worker/trial";
import { runTrial, TRIAL_KEY } from "../src/worker/trial";
import { makeDb } from "./sqlite-db";

const env = { DEMO_MODE: "false", OPENAI_API_KEY: "k" } as Env;
const models = ["gpt-6-luna", "gpt-6.1-terra"];
let db: Db;
let asked: string[];
let sent: string[];
let status: number;

const trial = async () => JSON.parse((await getSetting(db, TRIAL_KEY))!) as Trial;
const mail = async () => (await db.prepare("SELECT id, label_ids, in_inbox, unread, sorted_at FROM threads ORDER BY id").all()).results;
const start = async (which = models) => {
  const { results } = await db.prepare("SELECT id FROM messages").all<{ id: string }>();
  await setSetting(db, TRIAL_KEY, JSON.stringify({ models: which, messages: results.map((r) => r.id) }));
  return results.length;
};

beforeEach(async () => {
  db = makeDb();
  await seedDemo(db);
  asked = [];
  sent = [];
  status = 200;
  vi.stubGlobal("fetch", async (_url: string, init: RequestInit) => {
    sent.push(String(init.body));
    asked.push((JSON.parse(String(init.body)) as { model: string }).model);
    const text = JSON.stringify({ category: "receipts", reason: "An order" });
    return new Response(JSON.stringify({ output: [{ type: "message", content: [{ type: "output_text", text }] }] }), { status });
  });
});
afterEach(() => vi.unstubAllGlobals());

it("does nothing without a trial", async () => {
  expect(await runTrial(env, db)).toBe(0);
  expect(asked).toEqual([]);
});

it("asks every model about every email once, over several runs, and changes no mail", async () => {
  const total = await start();
  const before = await mail();
  let runs = 0;
  while (await runTrial(env, db)) runs++;
  expect(runs).toBeGreaterThan(1);
  const { results, error } = await trial();
  expect(error).toBeUndefined();
  expect(Object.keys(results!)).toHaveLength(total);
  expect(Object.values(results!).every((r) => models.every((m) => r[m]!.category === "receipts"))).toBe(true);
  expect(asked).toHaveLength(total * models.length);
  expect(await mail()).toEqual(before);
  expect(await listActions(db, { actor: "agent" })).toEqual([]);
});

it("tells the models what it's given as lessons, and teaches the sorter none of them", async () => {
  await start(["gpt-6-luna"]);
  const messages = (await db.prepare("SELECT id FROM messages WHERE from_email = 'maya@example.org'").all<{ id: string }>()).results.map((r) => r.id);
  const lesson = { threadId: "t", createdAt: 1, category: "travel", fromName: "Maya", fromEmail: "maya@example.org", subject: "A trial lesson", gmailTab: null };
  await setSetting(db, TRIAL_KEY, JSON.stringify({ ...(await trial()), messages, lessons: [lesson] }));
  await runTrial(env, db);
  expect(sent.length).toBeGreaterThan(0);
  expect(sent.every((body) => body.includes("A trial lesson"))).toBe(true);
  expect((await db.prepare("SELECT * FROM lessons").all()).results).toEqual([]);

  sent = [];
  await setSetting(db, TRIAL_KEY, JSON.stringify({ ...(await trial()), results: undefined, taught: "Another wording" }));
  await runTrial(env, db);
  expect(sent.every((body) => body.includes("Another wording") && !body.includes("sorted by hand"))).toBe(true);
});

it("stops at the first error and says why", async () => {
  await start();
  status = 401;
  await runTrial(env, db);
  expect((await trial()).error).toContain("didn't accept the API key");
  asked = [];
  expect(await runTrial(env, db)).toBe(0);
  expect(asked).toEqual([]);
  await start(["claude-haiku-5-5"]);
  await runTrial(env, db);
  expect((await trial()).error).toContain("ANTHROPIC_API_KEY");
  expect(asked).toEqual([]);
});

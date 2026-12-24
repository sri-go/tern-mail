import { beforeEach, describe, expect, it } from "vitest";
import type { Db } from "../src/worker/db";
import { seedDemo } from "../src/worker/demo";
import type { Env } from "../src/worker/env";
import { GmailClient } from "../src/worker/gmail";
import { syncAndSort } from "../src/worker/index";
import { exclusively, LEASE_MS } from "../src/worker/lease";
import { DemoProvider } from "../src/worker/provider";
import type { Classifier, SortInput } from "../src/worker/sorter";
import { runSorter, updateSorterSettings } from "../src/worker/sorter";
import { fakeGmail, gmailThread } from "./fake-gmail";
import { makeDb } from "./sqlite-db";

/** A promise to finish by hand, to hold a run open while another arrives. */
function gate() {
  let open!: () => void;
  const closed = new Promise<void>((r) => (open = r));
  return { closed, open };
}

let db: Db;
beforeEach(() => {
  db = makeDb();
});

describe("exclusively", () => {
  it("runs the work, and again the next time", async () => {
    let runs = 0;
    expect(await exclusively(db, "job", async () => void runs++)).toBe(true);
    expect(await exclusively(db, "job", async () => void runs++)).toBe(true);
    expect(runs).toBe(2);
  });

  it("keeps a second caller out, and goes round once more for it", async () => {
    const hold = gate();
    const rounds: number[] = [];
    let active = 0;
    let most = 0;
    const work = async (round: number) => {
      rounds.push(round);
      most = Math.max(most, ++active);
      if (round === 0) await hold.closed;
      active--;
    };
    const first = exclusively(db, "job", work);
    // Let the first caller take its turn and start working.
    await new Promise((r) => setTimeout(r, 5));
    expect(await exclusively(db, "job", work)).toBe(false);
    hold.open();
    expect(await first).toBe(true);
    expect(most).toBe(1);
    expect(rounds).toEqual([0, 1]);
  });

  it("gives the turn back when the work fails", async () => {
    await expect(exclusively(db, "job", async () => Promise.reject(new Error("boom")))).rejects.toThrow("boom");
    expect(await exclusively(db, "job", async () => undefined)).toBe(true);
  });

  it("lets someone else in once a run that never finished has had its time", async () => {
    let now = 1_000_000;
    const stuck = gate();
    void exclusively(db, "job", () => stuck.closed, () => now);
    await new Promise((r) => setTimeout(r, 5));
    expect(await exclusively(db, "job", async () => undefined, () => now)).toBe(false);
    now += LEASE_MS + 1;
    expect(await exclusively(db, "job", async () => undefined, () => now)).toBe(true);
    stuck.open();
  });
});

describe("syncAndSort", () => {
  it("fetches each thread once when two runs arrive together", async () => {
    await db.prepare("INSERT INTO account (id, email, refresh_token) VALUES (1, 'you@example.com', 'rt')").run();
    const env = { DB: db, GOOGLE_CLIENT_ID: "id", GOOGLE_CLIENT_SECRET: "secret" } as unknown as Env;
    const gmail = fakeGmail({ threads: { a: gmailThread("a", ["INBOX"]), b: gmailThread("b", ["INBOX"]) } });
    const client = new GmailClient(env, db, gmail.impl);

    const [one, two] = await Promise.all([syncAndSort(env, db, client), syncAndSort(env, db, client)]);
    expect([one, two].filter((r) => "busy" in r)).toHaveLength(1);
    expect(gmail.calls.filter((c) => c === "GET /gmail/v1/users/me/threads/a")).toHaveLength(1);
    expect(gmail.calls.filter((c) => c === "GET /gmail/v1/users/me/threads/b")).toHaveLength(1);
    // The run that kept its turn went round again for the other: one more look at Gmail's history.
    expect(gmail.calls.filter((c) => c === "GET /gmail/v1/users/me/history")).toHaveLength(1);
  });
});

describe("the sorter, twice at once", () => {
  it("asks Claude about each email once", async () => {
    await seedDemo(db);
    await updateSorterSettings({ DEMO_MODE: "true" } as never, db, { enabled: true });
    const seen: SortInput[] = [];
    const claude: Classifier = {
      name: "Claude",
      async classify(input) {
        seen.push(input);
        await new Promise((r) => setTimeout(r, 1));
        return { category: "other", reason: "nothing to file" };
      },
    };
    const provider = new DemoProvider(db);
    const [one, two] = await Promise.all([runSorter(db, provider, claude, { limit: 50 }), runSorter(db, provider, claude, { limit: 50 })]);
    expect(seen.length).toBeGreaterThan(0);
    expect(new Set(seen.map((s) => s.subject)).size).toBe(seen.length);
    // Every thread was counted by one run or the other, never both.
    const done = await db.prepare("SELECT COUNT(*) AS n FROM threads WHERE sorted_at IS NOT NULL").first<{ n: number }>();
    expect(one.sorted + two.sorted).toBe(done!.n);
  });
});

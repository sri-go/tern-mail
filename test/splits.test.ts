import { describe, expect, it } from "vitest";
import type { SplitTab, ThreadSummary } from "../src/shared/types";
import { signedInApp } from "./api";

/** The split inbox, through the same API the apps call. The demo inbox has 12 threads. */
const tabs = (list: SplitTab[]) => list.map((t) => [t.name, t.count]);

describe("the split inbox", () => {
  it("has no tabs until the person adds a split", async () => {
    const { call } = await signedInApp();
    expect(await call<SplitTab[]>("/api/splits")).toEqual([]);
  });

  it("puts every inbox thread in exactly one tab, with an Inbox tab first holding the rest", async () => {
    const { call } = await signedInApp();
    const saved = await call<SplitTab[]>("/api/splits", {
      method: "PUT",
      body: { splits: [
        { name: "Important", labels: ["IMPORTANT"] },
        { name: "Promos", labels: ["CATEGORY_PROMOTIONS"] },
        { name: "Life", labels: ["Label_travel", "Label_receipts"] },
      ] },
    });
    expect(tabs(saved)).toEqual([["Inbox", 6], ["Important", 2], ["Promos", 2], ["Life", 2]]);
    expect(saved[0]!.id).toBe("other");

    const life = await call<ThreadSummary[]>(`/api/threads?mailbox=split:${saved[3]!.id}`);
    expect(life.map((t) => t.labels.some((l) => l === "Label_travel" || l === "Label_receipts"))).toEqual([true, true]);
    const other = await call<ThreadSummary[]>("/api/threads?mailbox=split:other");
    expect(other).toHaveLength(6);
    expect(other.flatMap((t) => t.labels)).not.toContain("IMPORTANT");
  });

  it("shows a thread only in the first split it matches", async () => {
    const { call } = await signedInApp();
    const saved = await call<SplitTab[]>("/api/splits", {
      method: "PUT",
      body: { splits: [{ name: "Important", labels: ["IMPORTANT"] }, { name: "Unread", labels: ["UNREAD"] }] },
    });
    // Six inbox threads are unread; the two important ones stay in Important.
    expect(tabs(saved)).toEqual([["Inbox", 6], ["Important", 2], ["Unread", 4]]);
    expect(saved[1]!.unread).toBe(2);
    const unread = await call<ThreadSummary[]>(`/api/threads?mailbox=split:${saved[2]!.id}`);
    expect(unread.every((t) => t.unread && !t.labels.includes("IMPORTANT"))).toBe(true);
  });

  it("follows the mail: archiving a thread takes it out of its tab", async () => {
    const { call } = await signedInApp();
    const [, important] = await call<SplitTab[]>("/api/splits", { method: "PUT", body: { splits: [{ name: "Important", labels: ["IMPORTANT"] }] } });
    const before = await call<ThreadSummary[]>(`/api/threads?mailbox=split:${important!.id}`);
    await call(`/api/threads/${before[0]!.id}/actions`, { body: { action: "archive" } });
    expect(await call<ThreadSummary[]>(`/api/threads?mailbox=split:${important!.id}`)).toHaveLength(1);
    expect(tabs(await call<SplitTab[]>("/api/splits"))).toEqual([["Inbox", 10], ["Important", 1]]);
  });

  it("keeps ids across edits, and shows nothing for a split that's gone", async () => {
    const { call } = await signedInApp();
    const first = await call<SplitTab[]>("/api/splits", { method: "PUT", body: { splits: [{ name: "Important", labels: ["IMPORTANT"] }] } });
    const renamed = await call<SplitTab[]>("/api/splits", { method: "PUT", body: { splits: [{ ...first[1], name: "VIP" }] } });
    expect(renamed[1]!.id).toBe(first[1]!.id);
    expect(renamed[1]!.name).toBe("VIP");
    expect(await call<ThreadSummary[]>("/api/threads?mailbox=split:nope")).toEqual([]);
    await call("/api/splits", { method: "PUT", body: { splits: [] } });
    expect(await call<SplitTab[]>("/api/splits")).toEqual([]);
  });

  it("refuses splits without a name or with labels Tern doesn't know", async () => {
    const { call } = await signedInApp();
    await expect(call("/api/splits", { method: "PUT", body: { splits: [{ name: " ", labels: ["IMPORTANT"] }] } })).rejects.toThrow(/400/);
    await expect(call("/api/splits", { method: "PUT", body: { splits: [{ name: "X", labels: [] }] } })).rejects.toThrow(/400/);
    await expect(call("/api/splits", { method: "PUT", body: { splits: [{ name: "X", labels: ["Label_nope"] }] } })).rejects.toThrow(/doesn't know/);
    await expect(call("/api/splits", { method: "PUT", body: { splits: [{ name: "X", labels: ["INBOX"] }] } })).rejects.toThrow(/400/);
  });
});

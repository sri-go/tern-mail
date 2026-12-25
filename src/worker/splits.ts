import type { Label, Split, SplitTab } from "../shared/types";
import type { Ask, Db } from "./db";
import { askOne, getSetting, isHiddenLabel, listLabels, ours, setSetting } from "./db";

// The split inbox: tabs the person defines, each one the inbox threads that carry any of its labels.
// A thread shows in the first split it matches, so every inbox thread is in exactly one tab, and
// the "Inbox" tab, shown first, holds the ones that match none. Splits are settings, not mailbox changes: no label moves.

export const SPLITS_KEY = "splits";
export const OTHER = "other";
const MAX_SPLITS = 8;
const MAX_LABELS = 10;

/** The inbox itself, as `MAILBOX_WHERE.inbox` in db.ts. */
const INBOX = "in_inbox = 1";

export async function getSplits(db: Db): Promise<Split[]> {
  return parseSplits((await getSetting(db, SPLITS_KEY)) ?? undefined);
}

export function parseSplits(stored: string | undefined): Split[] {
  try {
    const parsed = stored ? (JSON.parse(stored) as Split[]) : [];
    return Array.isArray(parsed) ? parsed : [];
  } catch {
    return [];
  }
}

export class SplitError extends Error {}

/**
 * Checks what the apps send and stores it in order. Labels must be ones Tern knows about. The apps
 * never see a split's hidden labels, so a split that has some keeps them: they go when it's deleted.
 */
export async function saveSplits(db: Db, input: unknown): Promise<Split[]> {
  if (!Array.isArray(input)) throw new SplitError("Send splits as a list.");
  if (input.length > MAX_SPLITS) throw new SplitError(`Tern keeps up to ${MAX_SPLITS} splits.`);
  const all = await listLabels(db);
  const known = new Set(all.map((l) => l.id));
  const hidden = new Set(all.filter((l) => isHiddenLabel(l.name)).map((l) => l.id));
  const before = new Map((await getSplits(db)).map((s) => [s.id, s.labels]));
  known.delete("INBOX");
  const seen = new Set<string>();
  const splits: Split[] = input.map((raw: Partial<Split>) => {
    const name = String(raw?.name ?? "").trim().slice(0, 40);
    if (!name) throw new SplitError("Every split needs a name.");
    const picked = Array.isArray(raw.labels) ? raw.labels.map(String) : [];
    const had = before.get(String(raw.id)) ?? [];
    const kept = had.filter((l) => hidden.has(l));
    const labels = [...new Set([...picked, ...kept])];
    // Hidden labels don't count as picked, unless the split never had any others.
    if (!picked.length && !(kept.length && kept.length === had.length)) throw new SplitError(`Pick at least one label for “${name}”.`);
    if (labels.length > MAX_LABELS) throw new SplitError(`“${name}” can use up to ${MAX_LABELS} labels.`);
    const unknown = labels.find((l) => !known.has(l));
    if (unknown) throw new SplitError(`Tern doesn't know the label ${unknown}.`);
    let id = typeof raw.id === "string" && /^[a-z0-9-]{1,40}$/.test(raw.id) && raw.id !== OTHER ? raw.id : crypto.randomUUID().slice(0, 8);
    while (seen.has(id)) id = crypto.randomUUID().slice(0, 8);
    seen.add(id);
    return { id, name, labels };
  });
  await setSetting(db, SPLITS_KEY, JSON.stringify(splits));
  return splits;
}

/**
 * Puts the splits in this order, by id, and changes nothing else about them. Any it leaves out, such as one
 * another device has just added, go last.
 */
export async function orderSplits(db: Db, ids: unknown): Promise<void> {
  if (!Array.isArray(ids)) throw new SplitError("Send the order as a list of ids.");
  const place = (s: Split) => (ids.includes(s.id) ? ids.indexOf(s.id) : ids.length);
  const splits = (await getSplits(db)).sort((a, b) => place(a) - place(b));
  await setSetting(db, SPLITS_KEY, JSON.stringify(splits));
}

/** SQL that matches a thread carrying any of these labels, with its binds. */
function anyLabel(labels: string[]): { sql: string; binds: string[] } {
  return {
    sql: `(${labels.map(() => "label_ids LIKE ?").join(" OR ")})`,
    binds: labels.map((l) => `%${JSON.stringify(l)}%`),
  };
}

/**
 * The WHERE clause for one tab: `id` is a split's id or "other". Null when there's no such split.
 * A split takes the inbox threads that match it and none of the splits before it.
 */
export function splitWhere(splits: Split[], id: string): { sql: string; binds: string[] } | null {
  const at = id === OTHER ? splits.length : splits.findIndex((s) => s.id === id);
  if (at < 0) return null;
  const parts = [INBOX];
  const binds: string[] = [];
  if (at < splits.length) {
    const match = anyLabel(splits[at]!.labels);
    parts.push(match.sql);
    binds.push(...match.binds);
  }
  for (const earlier of splits.slice(0, at)) {
    const skip = anyLabel(earlier.labels);
    parts.push(`NOT ${skip.sql}`);
    binds.push(...skip.binds);
  }
  return { sql: parts.join(" AND "), binds };
}

/**
 * The tabs as the apps show them, each with its counts: Inbox (whatever no split takes) first, so
 * it's where the inbox opens, then the splits in order. None until the person adds a split.
 */
export async function listSplitTabs(db: Db): Promise<SplitTab[]> {
  const splits = await getSplits(db);
  return splits.length ? askOne(db, splitTabs(db, splits)) : [];
}

/** The tabs for these splits, of which there has to be at least one. */
export function splitTabs(db: Db, splits: Split[]): Ask<SplitTab[]> {
  const tabs = [{ id: OTHER, name: "Inbox", labels: [] }, ...splits];
  // Every count in one pass over the inbox. CASE stops at the first split that matches, the same
  // rule as splitWhere, and binds each label once (D1 allows 100 values a query).
  const matches = splits.map((s) => anyLabel(s.labels));
  const tab = `CASE ${matches.map((m, i) => `WHEN ${m.sql} THEN ${i}`).join(" ")} ELSE -1 END`;
  return {
    stmt: db
      .prepare(`SELECT ${tab} AS tab, COUNT(*) AS n, SUM(unread) AS u FROM threads WHERE ${ours(db)} AND ${INBOX} GROUP BY 1`)
      .bind(...matches.flatMap((m) => m.binds)),
    read: (rows) => {
      const counts = new Map(rows.map((r) => [Number(r.tab), r]));
      return tabs.map((s, i) => {
        const r = counts.get(i - 1); // the Inbox tab comes first and holds what no split matched
        return { ...s, count: Number(r?.n ?? 0), unread: Number(r?.u ?? 0) };
      });
    },
  };
}

/** The tabs without the labels Tern hides. */
export function shownTabs(tabs: SplitTab[], labels: Label[]): SplitTab[] {
  const hidden = new Set(labels.filter((l) => isHiddenLabel(l.name)).map((l) => l.id));
  return tabs.map((t) => ({ ...t, labels: t.labels.filter((l) => !hidden.has(l)) }));
}

/** `listSplitTabs` for the apps: the same tabs and counts, without the labels Tern hides. */
export async function listShownSplitTabs(db: Db): Promise<SplitTab[]> {
  // Side by side, so the labels don't add a wait.
  const [tabs, labels] = await Promise.all([listSplitTabs(db), listLabels(db)]);
  return shownTabs(tabs, labels);
}

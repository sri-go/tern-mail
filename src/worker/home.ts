import type { Account, AccountStatus, Changes, Counts, Home, Label, Mailbox, RecentMail, Section, Split, SplitTab, ThreadSummary } from "../shared/types";
import { MCP_TOKEN_KEY } from "./auth";
import { suggestionCount } from "./cleanup";
import type { AccountRow, Ask, Db } from "./db";
import { accountRow, allLabels, ask, askOne, isHiddenLabel, ours, sectionsFrom, settingKey, settingsFor, threadsIn } from "./db";
import type { Env } from "./env";
import { isDemo } from "./env";
import { actionsToReview, draftsIn, MailboxError } from "./mailbox";
import { noticesSince, packageThreads } from "./package-list";
import { packagesFrom } from "./packages";
import { parseSignature, SIGNATURE_KEY } from "./signature";
import { OTHER, parseSplits, shownTabs, SPLITS_KEY, splitTabs } from "./splits";
import { MAIL_CHANGED_KEY } from "./sync";
import { tripNoticesSince, tripThreads } from "./trip-list";
import { bookingsFrom } from "./trips";

// What the apps show before an email is opened, in one answer. Asked for piece by piece it took them
// about fifteen requests, several of which had to wait for the one before.

/** As many as the apps keep of a list. */
const LIST = 100;
/** The most threads an app copies to its device. */
const RECENT = 1000;

const pendingAgentDrafts = (db: Db): Ask<number> => ({
  stmt: db.prepare(`SELECT COUNT(*) AS n FROM drafts WHERE ${ours(db)} AND status = 'pending' AND created_by = 'agent' AND send_at IS NULL`),
  read: ([r]) => Number(r?.n ?? 0),
});

const status = (env: Env, account: AccountRow, pendingDrafts: number, mcpToken: string | undefined): AccountStatus => ({
  email: account.email,
  demo: isDemo(env),
  gmailConnected: Boolean(account.refresh_token),
  lastSyncAt: account.last_sync_at,
  lastSyncError: account.last_sync_error,
  pendingDrafts,
  mcpTokenSet: Boolean(mcpToken),
});

/** The account this is about, which can have been removed since an app last asked. */
function still(account: AccountRow | null): AccountRow {
  if (!account) throw new MailboxError("That account is no longer in Tern.", 410);
  return account;
}

export async function accountStatus(env: Env, db: Db): Promise<AccountStatus> {
  const [account, pending, settings] = await ask(db, accountRow(db), pendingAgentDrafts(db), settingsFor(db, MCP_TOKEN_KEY));
  return status(env, still(account), pending, settings[MCP_TOKEN_KEY]);
}

/**
 * When sync last stored changed mail and when the last change was made, kept apart so an app can skip
 * reloading for its own change, and how the last sync went. With them, how each account is doing, for
 * switching between them. Every open app asks every few seconds.
 */
const changesNow = (db: Db): Ask<Changes> => ({
  stmt: db
    .prepare(
      `SELECT (SELECT value FROM settings WHERE key = ?1) AS synced, (SELECT MAX(created_at) FROM actions WHERE ${ours(db)}) AS acted,
       (SELECT last_sync_at FROM account WHERE id = ?2) AS last_sync_at, (SELECT last_sync_error FROM account WHERE id = ?2) AS last_sync_error,
       (SELECT json_group_array(json_object('id', id, 'email', email, 'problem', last_sync_error,
          'unread', (SELECT COUNT(*) FROM threads WHERE account_id = account.id AND unread = 1 AND in_inbox = 1))) FROM account) AS accounts`,
    )
    .bind(settingKey(db, MAIL_CHANGED_KEY), db.account),
  read: ([r]) => {
    const syncedAt = Number(r?.synced ?? 0);
    const actedAt = Number(r?.acted ?? 0);
    return {
      changedAt: Math.max(syncedAt, actedAt),
      syncedAt,
      actedAt,
      lastSyncAt: r?.last_sync_at == null ? null : Number(r.last_sync_at),
      lastSyncError: r?.last_sync_error == null ? null : String(r.last_sync_error),
      accounts: (JSON.parse(String(r?.accounts ?? "[]")) as Account[]).sort((a, b) => a.id - b.id),
    };
  },
});

export const getChanges = (db: Db): Promise<Changes> => askOne(db, changesNow(db));

const countsOf = (db: Db, labels: Label[], splits: Split[]): [Ask<Section[]>, Ask<SplitTab[]>] => [
  sectionsFrom(db, labels, splits.length > 0),
  splits.length ? splitTabs(db, splits) : { stmt: db.prepare("SELECT 1"), read: () => [] },
];

/** What changes around the lists when an app changes a thread, which it has already moved in them itself. */
export async function counts(db: Db): Promise<Counts> {
  const [changes, settings, labels] = await ask(db, changesNow(db), settingsFor(db, SPLITS_KEY), allLabels(db));
  const [sections, tabs] = await ask(db, ...countsOf(db, labels, parseSplits(settings[SPLITS_KEY])));
  return { changes, sections, splits: shownTabs(tabs, labels) };
}

/** Everything on screen: the tabs with their lists, the sections, drafts and what agents did. `open` is the mailbox being looked at, whose list comes too. `zone` says which day it is for whoever asks. */
export async function home(env: Env, db: Db, open: Mailbox = "inbox", zone = "UTC"): Promise<Home> {
  // The first trip is for what the second one's questions depend on, along with everything that depends on nothing.
  const [changes, settings, labels, account, pending, drafts, draftFiles, scheduled, scheduledFiles, agentActions, notices, mail, tripNotices, tripMail, cleanup] = await ask(
    db,
    // First, so a change made while the rest is read is noticed the next time an app asks.
    changesNow(db),
    settingsFor(db, SPLITS_KEY, MCP_TOKEN_KEY, SIGNATURE_KEY),
    allLabels(db),
    accountRow(db),
    pendingAgentDrafts(db),
    ...draftsIn(db, "pending"),
    ...draftsIn(db, "scheduled"),
    actionsToReview(db),
    noticesSince(db),
    packageThreads(db),
    tripNoticesSince(db),
    tripThreads(db),
    suggestionCount(db),
  );
  const splits = parseSplits(settings[SPLITS_KEY]);
  // With splits the inbox shows as its tabs, and every email in it is in one of them.
  const boxes = new Set<Mailbox>(splits.length ? [OTHER, ...splits.map((s) => s.id)].map((id): Mailbox => `split:${id}`) : ["inbox"]);
  if (!open.startsWith("split:") && !(open === "inbox" && splits.length)) boxes.add(open);
  const [sections, tabs, ...lists] = await ask(
    db,
    ...countsOf(db, labels, splits),
    ...[...boxes].map((mailbox) => threadsIn(db, { mailbox, limit: LIST }, splits)),
  );
  return {
    changes,
    account: status(env, still(account), pending, settings[MCP_TOKEN_KEY]),
    sections,
    splits: shownTabs(tabs, labels),
    lists: Object.fromEntries([...boxes].map((box, i) => [box, lists[i]!])),
    drafts: drafts(draftFiles),
    scheduled: scheduled(scheduledFiles),
    agentActions,
    labels: labels.filter((l) => !isHiddenLabel(l.name)),
    signature: parseSignature(settings[SIGNATURE_KEY]),
    packages: packagesFrom(notices, mail, zone),
    bookings: bookingsFrom(tripNotices, tripMail, zone),
    cleanup,
  };
}

/** The mail an app copies to its device: everything since a time, and the top of each list that can hold older mail. */
export async function recentMail(db: Db, since: number): Promise<RecentMail> {
  const boxes = ["starred", "snoozed", "sent"] as const;
  const [recent, ...lists] = await ask(
    db,
    threadsIn(db, { mailbox: "all", since, limit: RECENT }, []),
    ...boxes.map((mailbox) => threadsIn(db, { mailbox, limit: LIST }, [])),
  );
  // Most of a list is recent mail too, so each thread comes once and the lists name them.
  const threads = new Map<string, ThreadSummary>([...recent, ...lists.flat()].map((t) => [t.id, t]));
  return { threads: [...threads.values()], lists: Object.fromEntries(boxes.map((box, i) => [box, lists[i]!.map((t) => t.id)])) };
}

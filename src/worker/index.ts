import { type Context, Hono } from "hono";
import type { Attachment, Mailbox, CleanupResult, Mark, RichText, SenderDecision, SendResult, ThreadDetail, ThreadSummary } from "../shared/types";
import { accountIds, makeAccountLink, removeAccount } from "./accounts";
import { endSession, exchangeAppCode, finishLogin, mcpTokenAccount, rotateMcpToken, sessionEmail, startLogin } from "./auth";
import { MAX_DAYS, readCalendar, readInvitation } from "./calendar";
import { CALLS_PER_SENDER, CLEANUP_NEXT_KEY, cleans, cleanupDue, countSenders, mailFrom, readCleanup, SENDERS_PER_RUN, setCleanupAuto, sweep } from "./cleanup";
import type { Db, MessageMark } from "./db";
import { ask, askOne, FIRST_ACCOUNT, forAccount, listSections, listShownLabels, listThreads, messageMarks, messagesIn, ours, settingsFor, threadRow } from "./db";
import type { AppEnv, Env } from "./env";
import { isDemo } from "./env";
import { GmailClient, GmailError } from "./gmail";
import { fingerprint, hasVersion, versioned } from "./etag";
import { accountStatus, counts, getChanges, home, recentMail } from "./home";
import { exclusively } from "./lease";
import { forgettingLesson } from "./lessons";
import { listContacts } from "./contacts";
import * as mailbox from "./mailbox";
import { MailboxError } from "./mailbox";
import { proxyImage } from "./images";
import { HOME_PAGE, PAGE_HEADERS, PRIVACY_PAGE } from "./pages";
import { isNewStyle } from "./richtext";
import { draftAhead, parseRepliesSettings, REPLIES_KEY, repliesStatus, settleReplies, updateRepliesSettings, writeReply } from "./replies";
import { searchMail } from "./search";
import { handleRpc } from "./mcp";
import { isCalendarFile } from "./mime";
import { providerFor } from "./provider";
import { PIXEL, readStatusEnabled, recordOpen, setReadStatusEnabled } from "./readstatus";
import type { SorterSettings } from "./sorter";
import { classifierFor, parseSorterSettings, runSorter, SORTER_KEY, SorterError, sorterStatus, updateSorterSettings } from "./sorter";
import { getSplits, listShownSplitTabs, orderSplits, saveSplits, SplitError } from "./splits";
import { ensureWatch, pushedAccounts, pushEnabled, verifyPushToken, WATCH_KEY, watchEndsSoon } from "./push";
import { getSignature, MAX_SIGNATURE_LENGTH, setSignature } from "./signature";
import { setUndoSendSeconds, UNDO_SEND_CHOICES, undoSendSeconds } from "./undosend";
import { REPLY_TRIAL_KEY, runReplyTrial, runTrial, TRIAL_KEY } from "./trial";
import type { SyncResult } from "./sync";
import { READ_ALL } from "./older-mail";
import { PACKAGES_READ_KEY, readOlderPackages } from "./package-list";
import { zoneOf } from "./packages";
import { ATTACHMENTS_FILLED_KEY, fillAttachments, refreshThread, syncGmail, THREADS_PER_RUN } from "./sync";
import { findOlderTrips, readOlderTrips, TRIPS_FOUND_KEY, TRIPS_READ_KEY } from "./trip-list";

type App = AppEnv;
const app = new Hono<App>();

const stored = (env: Env, account = FIRST_ACCOUNT): Db => forAccount(env.DB as unknown as Db, account);
/** The mail of the account the app is showing. */
const db = (c: Context<App>): Db => stored(c.env, c.get("account"));
const human = (c: Context<App>): mailbox.Ctx => ({ db: db(c), provider: providerFor(c.env, db(c)), actor: "human" });

app.onError((err, c) => {
  if (err instanceof MailboxError) return c.json({ error: err.message }, err.status as 400);
  // Never a 4xx for "slow down": the apps try a 5xx again later, and give up on a change that gets a 4xx.
  if (err instanceof GmailError) return c.json({ error: err.message }, err.status === 401 ? 401 : err.status === 429 ? 503 : 502);
  console.error(err);
  return c.json({ error: "Something went wrong on the server." }, 500);
});

// ---------- public pages ----------

app.get("/", (c) => c.html(HOME_PAGE, 200, PAGE_HEADERS));
app.get("/privacy", (c) => c.html(PRIVACY_PAGE, 200, PAGE_HEADERS));

// ---------- sign-in ----------

app.get("/auth/info", (c) => c.json({ demo: isDemo(c.env) }));
app.get("/auth/login", (c) => startLogin(c, stored(c.env)));
app.get("/auth/callback", (c) => finishLogin(c, stored(c.env)));
app.post("/auth/app-token", async (c) => {
  const body = await c.req.json<{ code?: string; verifier?: string }>().catch(() => ({}) as { code?: string; verifier?: string });
  const token = await exchangeAppCode(stored(c.env), String(body.code ?? ""), String(body.verifier ?? ""));
  if (!token) return c.json({ error: "That sign-in has expired. Sign in again from the app." }, 400);
  return c.json({ token });
});
app.post("/auth/logout", async (c) => {
  await endSession(c, stored(c.env));
  return c.json({ ok: true });
});

// ---------- read status ----------

// Public: recipients' mail apps load this image. It always answers with the same pixel,
// so it gives nothing away about which tokens exist.
app.get("/t/:token", async (c) => {
  await recordOpen(stored(c.env), c.req.param("token").replace(/\.gif$/, ""), c.req.header("cf-connecting-ip"));
  return c.body(PIXEL, 200, { "Content-Type": "image/gif", "Cache-Control": "no-store, max-age=0" });
});

// ---------- the app's API ----------

// Gmail push, through Google Cloud Pub/Sub. Acknowledged right away (Pub/Sub retries anything
// slower or not 2xx); the sync runs after the response.
app.post("/gmail/push", async (c) => {
  if (!pushEnabled(c.env) || !(await verifyPushToken(c.env, c.req.header("authorization")))) {
    return c.json({ error: "Not a Tern push." }, 401);
  }
  const body = await c.req.text();
  c.executionCtx.waitUntil(
    pushedAccounts(stored(c.env), body)
      .then((accounts) => syncAccounts(c.env, accounts))
      .catch((err) => console.error("push sync failed", err)),
  );
  return c.body(null, 204);
});

app.use("/api/*", async (c, next) => {
  const email = await sessionEmail(c, stored(c.env));
  if (!email) return c.json({ error: "Sign in first." }, 401);
  // Browsers won't add this header to a cross-site form post, which blocks CSRF.
  if (c.req.method !== "GET" && c.req.header("x-tern") !== "1") return c.json({ error: "Missing x-tern header." }, 400);
  c.set("email", email);
  // Which account it's for. Apps from before there were several don't say, and mean the first.
  const account = Number(c.req.header("x-tern-account") ?? FIRST_ACCOUNT);
  if (!Number.isSafeInteger(account) || account < 1) return c.json({ error: "Tern doesn't know that account." }, 400);
  c.set("account", account);
  await next();
});

app.get("/api/me", async (c) => c.json(await accountStatus(c.env, db(c))));

app.get("/api/home", async (c) => {
  const answer = await home(c.env, db(c), (c.req.query("mailbox") as Mailbox) || undefined, zoneOf(c.req.query("zone")));
  answer.drafts = answer.drafts.map((d) => forApp(c, d));
  answer.scheduled = answer.scheduled.map((d) => forApp(c, d));
  answer.signature = forApp(c, answer.signature);
  // Sync runs every two minutes and mostly finds nothing. The apps get its time from /api/changes too, so it alone isn't news.
  const news = { ...answer, changes: null, account: { ...answer.account, lastSyncAt: null } };
  return versioned(c, await fingerprint(JSON.stringify(news)), () => JSON.stringify(answer));
});

app.get("/api/counts", async (c) => c.json(await counts(db(c))));

app.get("/api/recent", async (c) => {
  const days = Math.min(Math.max(Number(c.req.query("days")) || 30, 1), 90);
  // From the start of a day, so the answer doesn't change by the minute.
  const today = Math.floor(Date.now() / 86_400_000);
  const body = JSON.stringify(await recentMail(db(c), (today - days) * 86_400_000));
  return versioned(c, await fingerprint(body), body);
});

app.get("/api/threads", async (c) => {
  const mailbox = (c.req.query("mailbox") as Mailbox) || "inbox";
  const query = c.req.query("q")?.trim();
  const before = Number(c.req.query("before")) || undefined;
  const limit = Math.min(Math.max(Number(c.req.query("limit")) || 50, 1), 200);
  // Searching all mail, the apps' search box, also asks Gmail so older mail turns up. An app can
  // ask for Tern's copy alone (local=1) while the person is still typing.
  if (query && mailbox === "all" && !before && c.req.query("local") !== "1") return c.json(await searchMail(c.env, db(c), query, limit));
  const threads = await listThreads(db(c), { mailbox, query, before, limit });
  return c.json(threads);
});

/** Raise this when what a thread's answer holds changes, so apps don't keep the old shape. */
const DETAIL_VERSION = 1;

/** A thread's version, in two parts: its emails, and everything else about it, such as whether it's read. */
async function detailVersion(thread: ThreadSummary, messages: MessageMark[]) {
  const [emails, rest] = await Promise.all([fingerprint(JSON.stringify([DETAIL_VERSION, messages])), fingerprint(JSON.stringify(thread))]);
  return { emails, whole: `${emails}.${rest}` };
}

app.get("/api/threads/:id", async (c) => {
  const d = db(c);
  const id = c.req.param("id");
  const complete = (marks: MessageMark[]) => isDemo(c.env) || marks.every((m) => !m.incomplete);
  // An app that has the thread first asks whether it's still the same, which takes none of its emails' text to answer.
  if (c.req.header("if-none-match")) {
    const [thread, marks] = await ask(d, threadRow(d, id), messageMarks(d, id));
    if (!thread) return c.json({ error: "Not found" }, 404);
    const { emails, whole } = await detailVersion(thread, marks);
    if (complete(marks)) {
      if (hasVersion(c, whole)) return versioned(c, whole, "");
      // Reading or starring an email changes nothing in it. An app that says it can fill in the emails itself gets only the rest.
      if (c.req.header("x-tern-partial") === "1" && hasVersion(c, emails, "start")) return versioned(c, whole, () => JSON.stringify(thread));
    }
  }
  const read = () => ask(d, threadRow(d, id), messageMarks(d, id), messagesIn(d, id));
  let [thread, marks, messages] = await read();
  // Mail stored before Tern kept attachments, which the schedule (fillAttachments) hasn't got to yet:
  // ask Gmail now, as a forward needs to know which files to take along.
  if (thread && !complete(marks)) {
    try {
      await refreshThread(new GmailClient(c.env, d), d, id);
      const fresh = await read();
      if (fresh[0]) [thread, marks, messages] = fresh;
    } catch (err) {
      console.warn("couldn't look up attachments", err);
    }
  }
  if (!thread) return c.json({ error: "Not found" }, 404);
  const detail: ThreadDetail = { ...thread, messages };
  return versioned(c, (await detailVersion(thread, marks)).whole, () => JSON.stringify(detail));
});

// A file from an email, straight from Gmail: { size, data }, with data in base64url for the app to decode.
app.get("/api/messages/:id/attachments/:part", async (c) => {
  const file = await providerFor(c.env, db(c)).attachment(c.req.param("id"), c.req.param("part"));
  return new Response(file.body, { status: file.status, headers: { "Content-Type": "application/json", "Cache-Control": "private, no-store" } });
});

// Email images, fetched on the app's behalf so senders never see your IP address.
app.get("/api/img", (c) => proxyImage(c.req.query("u")));

app.get("/api/threads/:id/reply", async (c) =>
  c.json(await mailbox.replyRecipients(db(c), c.req.param("id"), c.req.query("all") === "1", c.req.query("message"))),
);

// The words of a reply, for the app to put in the composer. `note` is what the person wants it to say.
app.post("/api/threads/:id/write", async (c) => {
  const body = await c.req.json<{ note?: unknown }>().catch(() => ({}) as { note?: unknown });
  return c.json(await writeReply(c.env, db(c), c.req.param("id"), typeof body.note === "string" ? body.note : ""));
});

app.post("/api/threads/:id/actions", async (c) => {
  const id = c.req.param("id");
  const body = await c.req.json<{ action: string; until?: number; add?: string[]; remove?: string[]; category?: string }>();
  const ctx = human(c);
  let result: mailbox.ThreadChange;
  switch (body.action) {
    case "archive":
      result = await mailbox.archive(ctx, id);
      break;
    case "unarchive":
      result = await mailbox.unarchive(ctx, id);
      break;
    case "read":
      result = await mailbox.markRead(ctx, id, true);
      break;
    case "unread":
      result = await mailbox.markRead(ctx, id, false);
      break;
    case "star":
      result = await mailbox.star(ctx, id, true);
      break;
    case "unstar":
      result = await mailbox.star(ctx, id, false);
      break;
    case "snooze":
      result = await mailbox.snooze(ctx, id, Number(body.until));
      break;
    case "unsnooze":
      result = await mailbox.unsnooze(ctx, id);
      break;
    case "label":
      result = await mailbox.label(ctx, id, body.add ?? [], body.remove ?? []);
      break;
    case "categorize":
      result = await mailbox.categorize(ctx, id, String(body.category ?? ""));
      break;
    default:
      throw new MailboxError(`Unknown action ${body.action}`);
  }
  return c.json(result);
});

// The event an email invites you to, found through the calendar file on the email.
app.get("/api/messages/:id/invitation", async (c) => {
  const row = await db(c).prepare(`SELECT attachments FROM messages WHERE id = ? AND ${ours(db(c))}`).bind(c.req.param("id")).first<{ attachments: string | null }>();
  const file = (JSON.parse(row?.attachments ?? "[]") as Attachment[]).find(isCalendarFile);
  if (!file) return c.json({ error: "That email has no invitation." }, 404);
  return c.json(await readInvitation(c.env, db(c), await providerFor(c.env, db(c)).attachment(c.req.param("id"), file.partId)));
});

app.post("/api/calendar/answer", async (c) => {
  const body = await c.req.json<{ event?: string; response?: string; threadId?: string }>();
  return c.json(await mailbox.answerInvitation(human(c), String(body.event ?? ""), String(body.response ?? ""), body.threadId ?? null));
});

app.post("/api/calendar/events", async (c) => {
  const body = await c.req.json<unknown>().catch(() => null);
  return c.json(await mailbox.addEvent(human(c), body && typeof body === "object" ? body : {}));
});

// Google Calendar between two times, read live. Agents have no tool for it.
app.get("/api/calendar", async (c) => {
  const from = Number(c.req.query("from"));
  const to = Number(c.req.query("to"));
  if (!(from > 0 && to > from && to - from <= MAX_DAYS * 86_400_000)) return c.json({ error: `Ask for up to ${MAX_DAYS} days of calendar.` }, 400);
  return c.json(await readCalendar(c.env, db(c), from, to));
});

app.get("/api/sections", async (c) => c.json(await listSections(db(c), (await getSplits(db(c))).length > 0)));

app.get("/api/splits", async (c) => c.json(await listShownSplitTabs(db(c))));

app.put("/api/splits", async (c) => {
  const body = await c.req.json<{ splits?: unknown }>().catch(() => ({}) as { splits?: unknown });
  try {
    await saveSplits(db(c), body.splits);
  } catch (err) {
    if (err instanceof SplitError) return c.json({ error: err.message }, 400);
    throw err;
  }
  return c.json(await listShownSplitTabs(db(c)));
});

app.put("/api/splits/order", async (c) => {
  const body = await c.req.json<{ ids?: unknown }>().catch(() => ({}) as { ids?: unknown });
  try {
    await orderSplits(db(c), body.ids);
  } catch (err) {
    if (err instanceof SplitError) return c.json({ error: err.message }, 400);
    throw err;
  }
  return c.json(await listShownSplitTabs(db(c)));
});

app.get("/api/labels", async (c) => c.json(await listShownLabels(db(c))));

app.get("/api/actions", async (c) => {
  const actor = c.req.query("actor");
  const limit = Number(c.req.query("limit")) || 50;
  // Asked for the agents' part, the apps show it in Review. Without an actor it's the whole log.
  if (actor === "agent") return c.json(await askOne(db(c), mailbox.actionsToReview(db(c), limit)));
  return c.json(await mailbox.listActions(db(c), { limit, actor: actor === "human" ? actor : undefined }));
});

app.post("/api/actions/:id/undo", async (c) => {
  await mailbox.undoAction(human(c), Number(c.req.param("id")));
  return c.json({ ok: true });
});

/** Whether the app reads fonts, sizes and colors. Ones from before them fail on a style they don't know. */
const knowsLooks = (c: Context) => c.req.header("x-tern-marks") === "2";

/** A draft or signature with only the marks this app can read. */
const forApp = <T extends { marks: Mark[] }>(c: Context, it: T): T => (knowsLooks(c) ? it : { ...it, marks: it.marks.filter((m) => !isNewStyle(m)) });

/** An older app's marks, plus the ones it wasn't shown, as long as the words they sit on are the same. */
const withHidden = (marks: unknown, text: string, before: RichText): unknown =>
  Array.isArray(marks) && text === before.text ? [...marks, ...before.marks.filter(isNewStyle)] : marks;

app.get("/api/drafts", async (c) => {
  const status = c.req.query("status");
  const drafts = await mailbox.listDrafts(db(c), mailbox.isDraftList(status) ? status : "pending");
  return c.json(drafts.map((d) => forApp(c, d)));
});

app.post("/api/drafts", async (c) => {
  const body = await c.req.json<mailbox.DraftInput>();
  return c.json(forApp(c, await mailbox.createDraft(human(c), body)));
});

app.get("/api/drafts/:id", async (c) => {
  const draft = await mailbox.getDraft(db(c), Number(c.req.param("id")));
  return draft ? c.json(forApp(c, draft)) : c.json({ error: "Not found" }, 404);
});

// A file goes up in pieces: its name and size first, then each piece as base64 text.
app.post("/api/drafts/:id/attachments", async (c) => {
  const body = await c.req.json<{ filename?: string; mimeType?: string; size?: number; contentId?: string | null }>();
  return c.json(await mailbox.addAttachment(human(c), Number(c.req.param("id")), body));
});

app.put("/api/drafts/:id/attachments/:file/chunks/:seq", async (c) =>
  c.json(await mailbox.addChunk(human(c), Number(c.req.param("id")), Number(c.req.param("file")), Number(c.req.param("seq")), await c.req.text())),
);

app.delete("/api/drafts/:id/attachments/:file", async (c) => {
  await mailbox.removeAttachment(human(c), Number(c.req.param("id")), Number(c.req.param("file")));
  return c.json({ ok: true });
});

app.patch("/api/drafts/:id", async (c) => {
  const body = await c.req.json<Parameters<typeof mailbox.updateDraft>[2]>();
  const id = Number(c.req.param("id"));
  if (!knowsLooks(c) && body.marks !== undefined) {
    const draft = await mailbox.getDraft(db(c), id);
    if (draft) body.marks = withHidden(body.marks, body.body ?? draft.body, { text: draft.body, marks: draft.marks });
  }
  return c.json(forApp(c, await mailbox.updateDraft(human(c), id, body)));
});

/** The most a message's files can add up to and still be sent in the seconds left after a hold. */
const HELD_SEND_MAX_BYTES = 3 * 1024 * 1024;

// `at` sends it later. `undoable` holds it for the Undo Send seconds first. With neither it goes at
// once, which is also what apps from before Undo Send ask for.
app.post("/api/drafts/:id/send", async (c) => {
  const body = await c.req.json<{ at?: number; undoable?: boolean }>().catch(() => ({}) as { at?: number; undoable?: boolean });
  const ctx = { ...human(c), origin: new URL(c.req.url).origin };
  const id = Number(c.req.param("id"));
  if (body.at !== undefined) {
    const result: SendResult = { ...(await mailbox.scheduleSend(ctx, id, Number(body.at))), undoSeconds: null };
    return c.json(result);
  }
  const seconds = body.undoable ? await undoSendSeconds(ctx.db) : 0;
  if (!seconds) {
    const result: SendResult = { ...(await mailbox.sendDraft(ctx, id)), actionId: null, sendAt: null, undoSeconds: null };
    return c.json(result);
  }
  const held = await mailbox.scheduleSend(ctx, id, Date.now() + seconds * 1000);
  // The Worker stays up to send it when the hold ends. It gets 30 seconds in all, which big files
  // could outlast, so those go with the sync the app asks for then, or with the 2-minute schedule.
  const files = (await mailbox.getDraft(ctx.db, id))?.attachments ?? [];
  if (files.reduce((n, a) => n + a.size, 0) <= HELD_SEND_MAX_BYTES) {
    c.executionCtx.waitUntil(
      new Promise((done) => setTimeout(done, held.sendAt - Date.now()))
        .then(() => mailbox.sendDue(ctx.db, ctx.provider))
        .catch((err) => console.error("held send failed", err)),
    );
  }
  const result: SendResult = { ...held, undoSeconds: seconds };
  return c.json(result);
});

app.post("/api/drafts/:id/cancel-send", async (c) => c.json(forApp(c, await mailbox.cancelSend(human(c), Number(c.req.param("id"))))));

app.post("/api/drafts/:id/discard", async (c) => {
  await mailbox.discardDraft(human(c), Number(c.req.param("id")));
  return c.json({ ok: true });
});

app.get("/api/changes", async (c) => c.json(await getChanges(db(c))));

app.post("/api/sync", async (c) => c.json(await syncAndSort(c.env, db(c))));

app.get("/api/sorter", async (c) => c.json(await sorterStatus(c.env, db(c))));

app.post("/api/sorter", async (c) => {
  type Patch = { enabled?: boolean; model?: string };
  const body = await c.req.json<Patch>().catch(() => ({}) as Patch);
  try {
    const settings = await updateSorterSettings(c.env, db(c), body);
    if (settings.enabled) await sortNewMail(c.env, db(c), settings, 25);
  } catch (err) {
    if (err instanceof SorterError) return c.json({ error: err.message }, 400);
    throw err;
  }
  return c.json(await sorterStatus(c.env, db(c)));
});

// Has the sorter forget one thing it was taught. The email keeps its category.
app.delete("/api/sorter/lessons/:thread", async (c) => {
  await forgettingLesson(db(c), c.req.param("thread")).run();
  return c.json(await sorterStatus(c.env, db(c)));
});

app.get("/api/cleanup", async (c) => c.json(await readCleanup(db(c))));

app.get("/api/cleanup/senders/:email", async (c) => c.json(await mailFrom(c.env, db(c), c.req.param("email"))));

app.post("/api/cleanup", async (c) => {
  const body = await c.req.json<{ auto?: unknown }>().catch(() => ({}) as { auto?: unknown });
  if (typeof body.auto === "boolean") await setCleanupAuto(db(c), body.auto);
  return c.json(await readCleanup(db(c)));
});

const DECISIONS: unknown[] = ["keep", "archive", "unsubscribed", null] satisfies (SenderDecision | null)[];

// One sender at a time, since each can take a request to them and one to Gmail for each email in the inbox.
app.post("/api/cleanup/senders", async (c) => {
  const body = await c.req.json<{ email?: unknown; decision?: unknown }>().catch(() => ({}) as { email?: unknown; decision?: unknown });
  if (typeof body.email !== "string" || !DECISIONS.includes(body.decision)) return c.json({ error: "Tern doesn't know what to do with that sender." }, 400);
  const ctx = human(c);
  const decision = body.decision as SenderDecision | null;
  const { actionId, changed } = await mailbox.decideSender(ctx, body.email, decision);
  const archived = changed && decision && decision !== "keep" ? await sweep(ctx.db, ctx.provider, { only: body.email }) : [];
  const result: CleanupResult = {
    actionIds: decision === "unsubscribed" || actionId === null ? [] : [actionId, ...archived],
    cleanup: await readCleanup(ctx.db),
  };
  return c.json(result);
});

app.get("/api/replies", async (c) => c.json(await repliesStatus(c.env, db(c))));

app.post("/api/replies", async (c) => {
  type Patch = { ahead?: boolean; model?: string };
  const settings = await updateRepliesSettings(c.env, db(c), await c.req.json<Patch>().catch(() => ({}) as Patch));
  // For real mail the schedule starts within two minutes: writing takes too long to wait for here.
  if (settings.ahead && isDemo(c.env)) {
    for (let i = 0; i < 5; i++) await draftAhead(c.env, db(c), providerFor(c.env, db(c)));
  }
  return c.json(await repliesStatus(c.env, db(c)));
});

app.get("/api/read-status", async (c) => c.json({ enabled: await readStatusEnabled(db(c)) }));

app.post("/api/read-status", async (c) => {
  const body = await c.req.json<{ enabled?: boolean }>().catch(() => ({}) as { enabled?: boolean });
  if (body.enabled !== undefined) await setReadStatusEnabled(db(c), Boolean(body.enabled));
  return c.json({ enabled: await readStatusEnabled(db(c)) });
});

app.get("/api/contacts", async (c) => c.json(await listContacts(db(c))));

app.get("/api/signature", async (c) => c.json(forApp(c, await getSignature(db(c)))));

app.put("/api/signature", async (c) => {
  const body = await c.req.json<{ text?: unknown; marks?: unknown }>().catch(() => ({}) as { text?: unknown; marks?: unknown });
  if (typeof body.text !== "string") return c.json({ error: "A signature needs its text." }, 400);
  if (body.text.length > MAX_SIGNATURE_LENGTH) return c.json({ error: "That signature is too long." }, 400);
  const marks = knowsLooks(c) ? body.marks : withHidden(body.marks, body.text.trimEnd(), await getSignature(db(c)));
  return c.json(forApp(c, await setSignature(db(c), { text: body.text, marks })));
});

app.get("/api/undo-send", async (c) => c.json({ seconds: await undoSendSeconds(db(c)), choices: UNDO_SEND_CHOICES }));

app.post("/api/undo-send", async (c) => {
  const body = await c.req.json<{ seconds?: number }>().catch(() => ({}) as { seconds?: number });
  if (body.seconds === undefined || !UNDO_SEND_CHOICES.includes(body.seconds)) {
    return c.json({ error: `Undo Send can hold mail for ${UNDO_SEND_CHOICES.join(", ")} seconds.` }, 400);
  }
  await setUndoSendSeconds(db(c), body.seconds);
  return c.json({ seconds: body.seconds, choices: UNDO_SEND_CHOICES });
});

// ---------- accounts ----------

/** What an app opens in a browser, as /auth/login?link=…, to add an account or sign in to one again. */
app.post("/api/accounts/link", async (c) => {
  const body = await c.req.json<{ account?: number }>().catch(() => ({}) as { account?: number });
  return c.json({ link: await makeAccountLink(db(c), body.account === undefined ? null : Number(body.account)) });
});

app.delete("/api/accounts/:id", async (c) => {
  const id = Number(c.req.param("id"));
  if (!Number.isSafeInteger(id)) return c.json({ error: "Tern doesn't know that account." }, 400);
  await removeAccount(stored(c.env, id));
  return c.json({ ok: true });
});

app.post("/api/settings/mcp-token", async (c) => c.json({ token: await rotateMcpToken(db(c)) }));

// ---------- MCP for agents ----------

app.on(["GET", "DELETE"], "/mcp", (c) => c.json({ error: "Tern's MCP endpoint takes POST only." }, 405));

app.post("/mcp", async (c) => {
  const account = await mcpTokenAccount(stored(c.env), c.req.header("authorization"));
  if (account === null) {
    c.header("WWW-Authenticate", 'Bearer realm="tern"');
    return c.json({ error: "Missing or wrong agent token. Make one in Tern's settings." }, 401);
  }
  let payload: unknown;
  try {
    payload = await c.req.json();
  } catch {
    return c.json({ jsonrpc: "2.0", id: null, error: { code: -32700, message: "Parse error" } }, 400);
  }
  const d = stored(c.env, account);
  const ctx = { db: d, provider: providerFor(c.env, d) };
  if (Array.isArray(payload)) {
    const out = (await Promise.all(payload.map((p) => handleRpc(p, ctx)))).filter(Boolean);
    return out.length ? c.json(out) : c.body(null, 202);
  }
  const out = await handleRpc(payload as Parameters<typeof handleRpc>[0], ctx);
  return out ? c.json(out) : c.body(null, 202);
});

/** Files new inbox mail when the sorter is on. Gmail's tabs are used even without an AI key. */
async function sortNewMail(env: Env, d: Db, settings: SorterSettings, limit = 10) {
  if (!settings.enabled) return { sorted: 0 };
  return runSorter(d, providerFor(env, d), classifierFor(env, settings), { limit, settings });
}

/**
 * What there is to do, looked up in one go: most runs have nothing to send or wake, and none of the
 * upkeep is due, so they needn't ask about each on its own.
 */
async function lookAhead(d: Db, now = Date.now()) {
  const [due, settings] = await ask(
    d,
    {
      stmt: d
        .prepare(
          `SELECT EXISTS (SELECT 1 FROM drafts WHERE ${ours(d)} AND send_at IS NOT NULL
             AND ((status = 'pending' AND send_at <= ?1) OR (status = 'sent' AND sent_message_id IS NULL))) AS sends,
           EXISTS (SELECT 1 FROM threads WHERE ${ours(d)} AND snoozed_until IS NOT NULL AND snoozed_until <= ?1) AS wakes,
           ${cleans(d)} AS cleans`,
        )
        .bind(now),
      read: ([r]) => ({ sends: Boolean(r?.sends), wakes: Boolean(r?.wakes), cleans: Boolean(r?.cleans) }),
    },
    settingsFor(d, SORTER_KEY, REPLIES_KEY, TRIAL_KEY, REPLY_TRIAL_KEY, WATCH_KEY, ATTACHMENTS_FILLED_KEY, PACKAGES_READ_KEY, TRIPS_READ_KEY, TRIPS_FOUND_KEY, CLEANUP_NEXT_KEY),
  );
  return { ...due, settings };
}

type Ahead = Awaited<ReturnType<typeof lookAhead>>;

/** Sends what is due, if anything is. Returns how many it tried. */
async function sendsDue(env: Env, d: Db, ahead: Ahead): Promise<number> {
  if (!ahead.sends) return 0;
  return mailbox.sendDue(d, providerFor(env, d)).catch((err) => {
    console.error("scheduled sends failed", err);
    return 0;
  });
}

/** A run's part of what one Worker run may do, when it's shared between accounts. */
interface Share {
  ahead: Ahead;
  /** How many threads it may fetch from Gmail, and how many it may sort. */
  fetches: number;
  sorts: number;
}

/**
 * Sends one account's mail that is due, wakes its snoozes, syncs and sorts: the 2-minute schedule, each
 * Gmail push and pull-to-refresh. Only one run syncs an account at a time. A second one that arrives
 * meanwhile reports `busy` and leaves the first to go round again for it (see lease.ts).
 */
async function syncAndSort(env: Env, d: Db, gmail?: GmailClient, share?: Share) {
  const ahead = share?.ahead ?? (await lookAhead(d));
  // Each send used two requests of the allowance. Outside the lease and first, so a long or failing sync never holds up a scheduled message.
  const fetches = share?.fetches ?? THREADS_PER_RUN - (await sendsDue(env, d, ahead)) * 2;
  const { wakes, settings } = ahead;
  const done: { woke: number; fetched: number; synced: SyncResult | { demo: true } | null } = { woke: 0, fetched: 0, synced: null };
  const ran = await exclusively(d, "sync", async (round) => {
    if (wakes || round) done.woke += await mailbox.wakeSnoozed(d, providerFor(env, d));
    if (isDemo(env)) {
      done.synced = { demo: true };
      return;
    }
    // A second round shares the first one's allowance of threads to fetch.
    const result = await syncGmail(env, d, gmail, fetches - done.fetched);
    done.fetched += result.fetched;
    done.synced = { ...result, fetched: done.fetched };
  });
  if (!ran) return { busy: true, woke: 0, sorted: 0 };
  const sorted = await sortNewMail(env, d, parseSorterSettings(settings[SORTER_KEY]), share?.sorts);
  // After sorting, which says what matters.
  if (ahead.cleans) {
    await sweep(d, providerFor(env, d)).catch((err) => console.error("cleaning up failed", err));
  }
  if (parseRepliesSettings(settings[REPLIES_KEY]).ahead) {
    await settleReplies(d, providerFor(env, d)).catch((err) => console.error("settling replies failed", err));
  }
  return { ...done.synced, woke: done.woke, sorted: sorted.sorted };
}

/** What every account can count on fetching in a run, however much another has to catch up on. */
const FETCHES_KEPT = 5;
const SORTS_PER_RUN = 10;

/**
 * Syncs these accounts one after another. Cloudflare limits how many requests one run can make, so they
 * share one allowance: what an account with nothing new leaves goes to the next. One that fails, such as
 * an account that has to sign in again, doesn't stop the others. `then` is for each account once it's synced.
 */
async function syncAccounts(env: Env, accounts: number[], then?: (d: Db, ahead: Ahead, fetched: number, left: number) => Promise<void>) {
  const runs = await Promise.all(
    accounts.map(async (id) => {
      const d = stored(env, id);
      return { d, ahead: await lookAhead(d) };
    }),
  );
  // Everyone's due mail first, so none waits for another account's sync.
  const sends = await Promise.all(runs.map(({ d, ahead }) => sendsDue(env, d, ahead)));
  let left = THREADS_PER_RUN - sends.reduce((a, b) => a + b, 0) * 2;
  for (const [i, { d, ahead }] of runs.entries()) {
    const after = runs.length - 1 - i;
    try {
      const synced = await syncAndSort(env, d, undefined, { ahead, fetches: left - after * FETCHES_KEPT, sorts: Math.ceil(SORTS_PER_RUN / runs.length) });
      const fetched = "fetched" in synced ? synced.fetched : 0;
      left -= fetched;
      await then?.(d, ahead, fetched, left - after * FETCHES_KEPT);
    } catch (err) {
      console.error(`syncing account ${d.account} failed`, err);
    }
  }
}

/** Looking for earlier mail takes requests to Gmail too, of the same allowance as the sync's. */
const MAX_FETCHED_TO_WRITE = 15;

export default {
  fetch: app.fetch,
  async scheduled(_event: ScheduledController, env: Env, ctx: ExecutionContext) {
    ctx.waitUntil(
      (async () => {
        await syncAccounts(env, await accountIds(stored(env)), async (d, { settings }, fetched, left) => {
          // Only on the schedule, which has the minutes that writing can take. After a big sync it waits for the next run.
          if (parseRepliesSettings(settings[REPLIES_KEY]).ahead && fetched <= MAX_FETCHED_TO_WRITE) {
            await draftAhead(env, d, providerFor(env, d));
          }
          if (settings[TRIAL_KEY]) await runTrial(env, d);
          if (settings[REPLY_TRIAL_KEY]) await runReplyTrial(env, d);
          if (watchEndsSoon(settings[WATCH_KEY])) await ensureWatch(env, d);
          if (settings[PACKAGES_READ_KEY] !== READ_ALL) await readOlderPackages(d);
          else if (settings[TRIPS_READ_KEY] !== READ_ALL) await readOlderTrips(d);
          if (!isDemo(env) && !settings[ATTACHMENTS_FILLED_KEY]) await fillAttachments(d, new GmailClient(env, d), left);
          else if (!isDemo(env) && settings[TRIPS_FOUND_KEY] !== READ_ALL) await findOlderTrips(d, new GmailClient(env, d), left);
          else if (!isDemo(env) && cleanupDue(settings[CLEANUP_NEXT_KEY])) {
            await countSenders(d, new GmailClient(env, d), Math.min(SENDERS_PER_RUN, Math.floor(left / CALLS_PER_SENDER)));
          }
        });
      })().catch((err) => console.error("scheduled sync failed", err)),
    );
  },
} satisfies ExportedHandler<Env>;

export { app, syncAccounts, syncAndSort };

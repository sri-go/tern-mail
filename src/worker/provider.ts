import type { CalendarEvent, CalendarResponse, Label, NewEvent } from "../shared/types";
import { deleteEvent, insertEvent, setAnswer } from "./calendar";
import type { Db } from "./db";
import { getMessages, getThreadRow, upsertLabel, upsertThread } from "./db";
import type { Env } from "./env";
import { isDemo } from "./env";
import { demoAdd, demoAnswer, demoFile, demoRemove } from "./demo";
import { GmailClient } from "./gmail";
import type { OutgoingMail, ParsedMessage } from "./mime";
import { buildMessage, buildRawMessage, bytesToBase64, parseAddress } from "./mime";
import { refreshThread } from "./sync";
import { askToStop } from "./unsubscribe";

/** Where mailbox changes go after they are applied locally: Gmail, or nowhere in demo mode. */
export interface MailProvider {
  kind: "gmail" | "demo";
  /** Says a change is likely to follow, so what it needs can load while the database is read. */
  prepare(): void;
  modifyThread(threadId: string, add: string[], remove: string[]): Promise<void>;
  createLabel(name: string): Promise<Label>;
  send(mail: OutgoingMail, threadId: string | null): Promise<{ messageId: string; threadId: string }>;
  /** A file from an email, as JSON: { size, data }, with data in base64url. */
  attachment(messageId: string, partId: string): Promise<Response>;
  /** Answers an invitation on the person's calendar and returns the answer it replaces. */
  answer(eventId: string, response: CalendarResponse): Promise<CalendarResponse>;
  /** Adds an event to one of the person's calendars. Asked twice, it's still there once. */
  addEvent(event: NewEvent): Promise<CalendarEvent>;
  removeEvent(eventId: string): Promise<void>;
  /** Asks a sender to take the person off their list. False when they didn't say yes. */
  unsubscribe(url: string): Promise<boolean>;
}

export function providerFor(env: Env, db: Db): MailProvider {
  return isDemo(env) ? new DemoProvider(db) : new GmailProvider(new GmailClient(env, db), db);
}

export class GmailProvider implements MailProvider {
  kind = "gmail" as const;
  constructor(
    private gmail: GmailClient,
    private db: Db,
  ) {}

  prepare() {
    this.gmail.prepare();
  }

  async modifyThread(threadId: string, add: string[], remove: string[]) {
    await this.gmail.modifyThread(threadId, add, remove);
  }

  async createLabel(name: string) {
    const created = await this.gmail.createLabel(name);
    const label: Label = { id: created.id, name: created.name, type: "user" };
    await upsertLabel(this.db, label);
    return label;
  }

  async send(mail: OutgoingMail, threadId: string | null) {
    const sent = mail.attachments?.length
      ? await this.gmail.sendLarge(buildMessage(mail), threadId ?? undefined)
      : await this.gmail.send(buildRawMessage(mail), threadId ?? undefined);
    // The mail is out. Failing here would put the draft back and invite a second send; sync catches up.
    await refreshThread(this.gmail, this.db, sent.threadId).catch((err) => console.error("refresh after send failed", err));
    return { messageId: sent.id, threadId: sent.threadId };
  }

  attachment(messageId: string, partId: string) {
    return this.gmail.attachment(messageId, partId);
  }

  answer(eventId: string, response: CalendarResponse) {
    return setAnswer(this.gmail, eventId, response);
  }

  addEvent(event: NewEvent) {
    return insertEvent(this.gmail, event);
  }

  removeEvent(eventId: string) {
    return deleteEvent(this.gmail, eventId);
  }

  unsubscribe(url: string) {
    return askToStop(url);
  }
}

export class DemoProvider implements MailProvider {
  kind = "demo" as const;
  constructor(private db: Db) {}

  prepare() {}

  async modifyThread() {
    // Nothing leaves the Worker in demo mode.
  }

  async createLabel(name: string) {
    const label: Label = { id: `Label_${name.toLowerCase().replace(/[^a-z0-9]+/g, "_")}`, name, type: "user" };
    await upsertLabel(this.db, label);
    return label;
  }

  async attachment(messageId: string, partId: string) {
    const bytes = demoFile(messageId, partId);
    if (!bytes) return Response.json({ error: "The demo doesn't keep the files you send." }, { status: 404 });
    return Response.json({ size: bytes.length, data: bytesToBase64(bytes) });
  }

  answer(eventId: string, response: CalendarResponse) {
    return demoAnswer(this.db, eventId, response);
  }

  addEvent(event: NewEvent) {
    return demoAdd(this.db, event);
  }

  removeEvent(eventId: string) {
    return demoRemove(this.db, eventId);
  }

  async unsubscribe() {
    // Nobody is asked: the demo's senders are made up.
    return true;
  }

  async send(mail: OutgoingMail, threadId: string | null) {
    const id = `demo-sent-${crypto.randomUUID()}`;
    const tid = threadId ?? id;
    const from = parseAddress(mail.from);
    const sent: ParsedMessage = {
      id,
      threadId: tid,
      labelIds: ["SENT"],
      fromName: from.name || "You",
      fromEmail: from.email,
      to: mail.to,
      cc: mail.cc ?? "",
      bcc: mail.bcc ?? "",
      replyTo: "",
      subject: mail.subject,
      date: Date.now(),
      snippet: mail.body.slice(0, 140),
      bodyText: mail.body,
      bodyHtml: mail.html ?? "",
      messageIdHeader: `<${id}@demo.tern>`,
      referencesHeader: mail.references ?? "",
      attachments: (mail.attachments ?? []).map((a, i) => ({
        partId: String(i + 1),
        filename: a.filename,
        mimeType: a.mimeType,
        size: a.chunks.reduce((n, c) => n + Math.floor((c.replace(/[\r\n=]/g, "").length * 3) / 4), 0),
        contentId: a.contentId,
        inline: false,
      })),
    };
    const existing = threadId ? await getMessages(this.db, threadId) : [];
    const thread = threadId ? await getThreadRow(this.db, threadId) : null;
    const previous: ParsedMessage[] = existing.map((m) => ({
      ...m,
      attachments: m.attachments ?? [],
      labelIds: thread?.labels.filter((l) => l !== "UNREAD") ?? [],
    }));
    await upsertThread(this.db, tid, [...previous, sent], thread?.snoozedUntil ?? null);
    return { messageId: id, threadId: tid };
  }
}

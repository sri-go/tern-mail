import type { Label } from "../shared/types";
import type { Db } from "./db";
import { getMessages, getThreadRow, upsertLabel, upsertThread } from "./db";
import type { Env } from "./env";
import { isDemo } from "./env";
import { GmailClient } from "./gmail";
import type { OutgoingMail, ParsedMessage } from "./mime";
import { buildRawMessage, parseAddress } from "./mime";
import { refreshThread } from "./sync";

/** Where mailbox changes go after they are applied locally: Gmail, or nowhere in demo mode. */
export interface MailProvider {
  kind: "gmail" | "demo";
  modifyThread(threadId: string, add: string[], remove: string[]): Promise<void>;
  createLabel(name: string): Promise<Label>;
  send(mail: OutgoingMail, threadId: string | null): Promise<{ messageId: string; threadId: string }>;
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
    const sent = await this.gmail.send(buildRawMessage(mail), threadId ?? undefined);
    await refreshThread(this.gmail, this.db, sent.threadId);
    return { messageId: sent.id, threadId: sent.threadId };
  }
}

export class DemoProvider implements MailProvider {
  kind = "demo" as const;
  constructor(private db: Db) {}

  async modifyThread() {
    // Nothing leaves the Worker in demo mode.
  }

  async createLabel(name: string) {
    const label: Label = { id: `Label_${name.toLowerCase().replace(/[^a-z0-9]+/g, "_")}`, name, type: "user" };
    await upsertLabel(this.db, label);
    return label;
  }

  async send(mail: OutgoingMail, threadId: string | null) {
    const id = `demo-sent-${Date.now()}`;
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
      replyTo: "",
      subject: mail.subject,
      date: Date.now(),
      snippet: mail.body.slice(0, 140),
      bodyText: mail.body,
      bodyHtml: "",
      messageIdHeader: `<${id}@demo.tern>`,
      referencesHeader: mail.references ?? "",
    };
    const existing = threadId ? await getMessages(this.db, threadId) : [];
    const thread = threadId ? await getThreadRow(this.db, threadId) : null;
    const previous: ParsedMessage[] = existing.map((m) => ({
      ...m,
      labelIds: thread?.labels.filter((l) => l !== "UNREAD") ?? [],
    }));
    await upsertThread(this.db, tid, [...previous, sent], thread?.snoozedUntil ?? null);
    return { messageId: id, threadId: tid };
  }
}

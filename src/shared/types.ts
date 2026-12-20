// Shapes shared by the Worker and the web app.

export type Actor = "agent" | "human";

export interface ThreadSummary {
  id: string;
  subject: string;
  snippet: string;
  fromName: string;
  fromEmail: string;
  participants: string[];
  lastMessageAt: number;
  messageCount: number;
  labels: string[];
  unread: boolean;
  starred: boolean;
  inInbox: boolean;
  snoozedUntil: number | null;
}

export interface Message {
  id: string;
  threadId: string;
  fromName: string;
  fromEmail: string;
  to: string;
  cc: string;
  replyTo: string;
  subject: string;
  date: number;
  snippet: string;
  bodyText: string;
  bodyHtml: string;
  messageIdHeader: string;
  referencesHeader: string;
}

export interface ThreadDetail extends ThreadSummary {
  messages: Message[];
}

export interface Label {
  id: string;
  name: string;
  type: "system" | "user";
}

export type ActionKind =
  | "archive"
  | "unarchive"
  | "mark_read"
  | "mark_unread"
  | "star"
  | "unstar"
  | "label"
  | "snooze"
  | "unsnooze"
  | "draft"
  | "discard_draft"
  | "send";

export interface ActionRecord {
  id: number;
  createdAt: number;
  actor: Actor;
  kind: ActionKind;
  threadId: string | null;
  threadSubject: string | null;
  params: Record<string, unknown>;
  reason: string;
  canUndo: boolean;
  undoneAt: number | null;
}

export interface Draft {
  id: number;
  createdAt: number;
  updatedAt: number;
  createdBy: Actor;
  threadId: string | null;
  threadSubject: string | null;
  inReplyToMessageId: string | null;
  to: string;
  cc: string;
  subject: string;
  body: string;
  reason: string;
  status: "pending" | "sent" | "discarded";
}

export interface AccountStatus {
  email: string;
  demo: boolean;
  gmailConnected: boolean;
  lastSyncAt: number | null;
  lastSyncError: string | null;
  pendingDrafts: number;
  mcpTokenSet: boolean;
}

export type Mailbox = "inbox" | "starred" | "snoozed" | "all" | "sent";

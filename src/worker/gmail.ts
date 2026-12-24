import type { AccountRow, Db } from "./db";
import { getAccount } from "./db";
import type { Env } from "./env";
import type { GmailHeader, GmailMessage } from "./mime";
import { findPart } from "./mime";

const API = "https://gmail.googleapis.com/gmail/v1/users/me";
/** Takes messages too big for the plain API, up to 35 MB. */
const UPLOAD_API = "https://gmail.googleapis.com/upload/gmail/v1/users/me";
const TOKEN_URL = "https://oauth2.googleapis.com/token";

export const GMAIL_SCOPES = ["openid", "email", "https://www.googleapis.com/auth/gmail.modify"];

export class GmailError extends Error {
  constructor(
    message: string,
    readonly status: number,
    /** Google's whole answer, which says why it refused. */
    readonly detail = "",
  ) {
    super(message);
  }
}

/**
 * Whether Google refused because too much was asked of it in the last minute. Gmail can say so with a
 * 403, the same status as a missing permission, and only the body tells the two apart.
 */
const isRateLimit = (status: number, detail: string) =>
  status === 429 || (status === 403 && /rateLimitExceeded|RATE_LIMIT_EXCEEDED/i.test(detail));

export interface GmailThread {
  id: string;
  historyId?: string;
  messages?: GmailMessage[];
}

export interface GmailLabel {
  id: string;
  name: string;
  type?: "system" | "user";
}

export interface GmailHistoryRecord {
  id: string;
  messages?: { id: string; threadId: string }[];
  messagesAdded?: { message: { id: string; threadId: string } }[];
  messagesDeleted?: { message: { id: string; threadId: string } }[];
  labelsAdded?: { message: { id: string; threadId: string } }[];
  labelsRemoved?: { message: { id: string; threadId: string } }[];
}

/** A small Gmail REST client that keeps its access token fresh in D1. */
export class GmailClient {
  constructor(
    private env: Env,
    private db: Db,
    // Wrapped so `this.fetchImpl(...)` doesn't call the global fetch with the client as `this`:
    // the Workers runtime rejects that with "Illegal invocation".
    private fetchImpl: typeof fetch = (input, init) => fetch(input, init),
  ) {}

  /** The current access token, kept for this client's life so a sync's dozens of Gmail calls
   * don't each read the account row; one refresh is shared by calls made at the same time. */
  private token?: { value: string; expiresAt: number };
  private refreshing?: Promise<string>;

  /** Loads the access token now, for a call that is about to come. If that fails, the call says so. */
  prepare() {
    this.accessToken().catch(() => undefined);
  }

  /** Takes the token from an account row that was just read, which saves reading it again. */
  use(account: AccountRow) {
    if (account.access_token) this.token = { value: account.access_token, expiresAt: account.access_expires_at ?? 0 };
  }

  private async accessToken(force = false): Promise<string> {
    if (!force && this.token && this.token.expiresAt > Date.now() + 60_000) return this.token.value;
    if (this.refreshing) return this.refreshing;
    this.refreshing = this.loadToken(force).finally(() => (this.refreshing = undefined));
    return this.refreshing;
  }

  private async loadToken(force: boolean): Promise<string> {
    const account = await getAccount(this.db);
    if (!account?.refresh_token) throw new GmailError("Gmail is not connected", 401);
    if (!force && account.access_token && (account.access_expires_at ?? 0) > Date.now() + 60_000) {
      this.token = { value: account.access_token, expiresAt: account.access_expires_at ?? 0 };
      return account.access_token;
    }
    const res = await this.fetchImpl(TOKEN_URL, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        client_id: this.env.GOOGLE_CLIENT_ID ?? "",
        client_secret: this.env.GOOGLE_CLIENT_SECRET ?? "",
        refresh_token: account.refresh_token,
        grant_type: "refresh_token",
      }),
    });
    const data = (await res.json()) as { access_token?: string; expires_in?: number; error?: string };
    if (!res.ok || !data.access_token) {
      // An expired or revoked refresh token means the person has to sign in again.
      throw new GmailError(`Google refused the token refresh (${data.error ?? res.status}). Sign in again.`, 401);
    }
    await this.db
      .prepare("UPDATE account SET access_token = ?, access_expires_at = ? WHERE id = ?")
      .bind(data.access_token, Date.now() + (data.expires_in ?? 3600) * 1000, this.db.account)
      .run();
    this.token = { value: data.access_token, expiresAt: Date.now() + (data.expires_in ?? 3600) * 1000 };
    return data.access_token;
  }

  private async request<T>(path: string, init: RequestInit = {}): Promise<T> {
    const res = await this.open(path, init);
    if (res.status === 204) return undefined as T;
    return (await res.json()) as T;
  }

  /** The response itself, for the few calls whose body is too big to read here. */
  private async open(path: string, init: RequestInit = {}, retried = false, api = API): Promise<Response> {
    const token = await this.accessToken(retried);
    const res = await this.fetchImpl(`${api}${path}`, {
      ...init,
      headers: { "content-type": "application/json", ...(init.headers as Record<string, string> | undefined), authorization: `Bearer ${token}` },
    });
    if (res.status === 401 && !retried) return this.open(path, init, true, api);
    if (!res.ok) {
      const text = await res.text();
      // Always 429, so everything that waits and tries again knows it. The text is shown in the apps.
      if (isRateLimit(res.status, text)) throw new GmailError("Google asked Tern to slow down. Try again in a minute.", 429, text);
      throw new GmailError(`Google ${init.method ?? "GET"} ${path.split("?")[0]} failed: ${res.status} ${text.slice(0, 300)}`, res.status, text);
    }
    return res;
  }

  /** A call to another Google API that the same sign-in covers, such as Calendar. */
  async call<T>(api: string, path: string, init: RequestInit = {}): Promise<T> {
    const res = await this.open(path, init, false, api);
    // Deleting answers with nothing.
    if (res.status === 204) return undefined as T;
    return (await res.json()) as T;
  }

  profile() {
    return this.request<{ emailAddress: string; historyId: string }>("/profile");
  }

  listLabels() {
    return this.request<{ labels?: GmailLabel[] }>("/labels").then((r) => r.labels ?? []);
  }

  createLabel(name: string) {
    return this.request<GmailLabel>("/labels", {
      method: "POST",
      body: JSON.stringify({ name, labelListVisibility: "labelShow", messageListVisibility: "show" }),
    });
  }

  listThreads(q: string, maxResults: number, pageToken?: string) {
    const params = new URLSearchParams({ q, maxResults: String(maxResults) });
    if (pageToken) params.set("pageToken", pageToken);
    return this.request<{ threads?: { id: string }[]; nextPageToken?: string }>(`/threads?${params}`);
  }

  /** `minimal` leaves out the emails themselves: each comes with its id and its labels. */
  getThread(id: string, format: "full" | "minimal" = "full") {
    return this.request<GmailThread>(`/threads/${encodeURIComponent(id)}?format=${format}`);
  }

  /** The headers of an email that say whether it's from a list, and how to leave it. */
  async listHeaders(messageId: string): Promise<GmailHeader[]> {
    const params = new URLSearchParams({ format: "metadata" });
    for (const name of ["List-Unsubscribe", "List-Unsubscribe-Post", "List-Post", "Authentication-Results"]) params.append("metadataHeaders", name);
    const message = await this.request<GmailMessage>(`/messages/${encodeURIComponent(messageId)}?${params}`);
    return message.payload?.headers ?? [];
  }

  listHistory(startHistoryId: string, pageToken?: string) {
    const params = new URLSearchParams({ startHistoryId, maxResults: "500" });
    if (pageToken) params.set("pageToken", pageToken);
    return this.request<{ history?: GmailHistoryRecord[]; historyId?: string; nextPageToken?: string }>(`/history?${params}`);
  }

  /** Asks Gmail to post every mailbox change to a Pub/Sub topic, for 7 days. */
  watch(topicName: string) {
    return this.request<{ historyId: string; expiration: string }>("/watch", { method: "POST", body: JSON.stringify({ topicName }) });
  }

  modifyThread(id: string, addLabelIds: string[], removeLabelIds: string[]) {
    return this.request<GmailThread>(`/threads/${encodeURIComponent(id)}/modify`, {
      method: "POST",
      body: JSON.stringify({ addLabelIds, removeLabelIds }),
    });
  }

  send(raw: string, threadId?: string) {
    return this.request<{ id: string; threadId: string }>("/messages/send", {
      method: "POST",
      body: JSON.stringify(threadId ? { raw, threadId } : { raw }),
    });
  }

  /** Sends a message with files on it. It goes up as it is, beside the thread id, not as base64 in JSON. */
  async sendLarge(message: string[], threadId?: string): Promise<{ id: string; threadId: string }> {
    const boundary = `tern-upload-${crypto.randomUUID()}`;
    const body = new Blob([
      `--${boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${JSON.stringify(threadId ? { threadId } : {})}\r\n`,
      `--${boundary}\r\nContent-Type: message/rfc822\r\n\r\n`,
      ...message,
      `\r\n--${boundary}--\r\n`,
    ]);
    const res = await this.open(
      "/messages/send?uploadType=multipart",
      { method: "POST", headers: { "content-type": `multipart/related; boundary=${boundary}` }, body },
      false,
      UPLOAD_API,
    );
    return (await res.json()) as { id: string; threadId: string };
  }

  /**
   * One file from an email, as Gmail's own JSON: { size, data }, with data in base64url. It's passed
   * on as it arrives and the app decodes it, so a big file costs the Worker no time or memory.
   */
  async attachment(messageId: string, partId: string): Promise<Response> {
    const path = `/messages/${encodeURIComponent(messageId)}`;
    const message = await this.request<GmailMessage>(`${path}?format=full`);
    const part = findPart(message.payload, partId);
    if (part?.body?.attachmentId) return this.open(`${path}/attachments/${encodeURIComponent(part.body.attachmentId)}`);
    if (part?.body?.data) return Response.json({ size: part.body.size, data: part.body.data });
    throw new GmailError("That file is no longer in Gmail.", 404);
  }
}

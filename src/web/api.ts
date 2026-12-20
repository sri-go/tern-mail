import type { AccountStatus, ActionRecord, Draft, Label, Mailbox, Section, SorterStatus, ThreadDetail, ThreadSummary } from "../shared/types";

export class ApiError extends Error {
  constructor(
    message: string,
    readonly status: number,
  ) {
    super(message);
  }
}

async function call<T>(path: string, init: RequestInit = {}): Promise<T> {
  const res = await fetch(path, {
    ...init,
    credentials: "same-origin",
    headers: { "content-type": "application/json", "x-tern": "1", ...(init.headers ?? {}) },
  });
  const data = (await res.json().catch(() => ({}))) as T & { error?: string };
  if (!res.ok) throw new ApiError(data.error ?? `Request failed (${res.status})`, res.status);
  return data;
}

const post = <T>(path: string, body?: unknown) => call<T>(path, { method: "POST", body: body === undefined ? undefined : JSON.stringify(body) });

export type ThreadAction =
  | { action: "archive" | "unarchive" | "read" | "unread" | "star" | "unstar" | "unsnooze" }
  | { action: "snooze"; until: number }
  | { action: "label"; add?: string[]; remove?: string[] };

export const api = {
  info: () => call<{ demo: boolean }>("/auth/info"),
  me: () => call<AccountStatus>("/api/me"),
  threads: (mailbox: Mailbox, q?: string) =>
    call<ThreadSummary[]>(`/api/threads?${new URLSearchParams({ mailbox, ...(q ? { q } : {}), limit: "100" })}`),
  thread: (id: string) => call<ThreadDetail>(`/api/threads/${encodeURIComponent(id)}`),
  act: (id: string, action: ThreadAction) =>
    post<{ actionId: number | null; changed: boolean; thread: ThreadSummary | null }>(`/api/threads/${encodeURIComponent(id)}/actions`, action),
  replyTo: (id: string, all: boolean) =>
    call<{ to: string; cc: string; subject: string }>(`/api/threads/${encodeURIComponent(id)}/reply${all ? "?all=1" : ""}`),
  labels: () => call<Label[]>("/api/labels"),
  sections: () => call<Section[]>("/api/sections"),
  actions: (actor?: "agent" | "human") => call<ActionRecord[]>(`/api/actions${actor ? `?actor=${actor}` : ""}`),
  undo: (actionId: number) => post<{ ok: true }>(`/api/actions/${actionId}/undo`),
  drafts: () => call<Draft[]>("/api/drafts"),
  createDraft: (d: { threadId?: string | null; to?: string; cc?: string; subject?: string; body: string; replyAll?: boolean }) =>
    post<Draft>("/api/drafts", d),
  updateDraft: (id: number, patch: Partial<Pick<Draft, "to" | "cc" | "subject" | "body">>) =>
    call<Draft>(`/api/drafts/${id}`, { method: "PATCH", body: JSON.stringify(patch) }),
  sendDraft: (id: number) => post<{ messageId: string; threadId: string }>(`/api/drafts/${id}/send`),
  discardDraft: (id: number) => post<{ ok: true }>(`/api/drafts/${id}/discard`),
  sync: () => post<{ remaining?: number }>("/api/sync"),
  sorter: () => call<SorterStatus>("/api/sorter"),
  setSorter: (patch: { enabled?: boolean; archiveNoise?: boolean }) => post<SorterStatus>("/api/sorter", patch),
  rotateMcpToken: () => post<{ token: string }>("/api/settings/mcp-token"),
  logout: () => post<{ ok: true }>("/auth/logout"),
};

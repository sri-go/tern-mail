import { toBase64Url } from "../src/worker/mime";

export function gmailThread(id: string, labels: string[], subject = `Subject ${id}`, sentAt = 1_700_000_000_000) {
  return {
    id,
    messages: [
      {
        id: `${id}-m`,
        threadId: id,
        labelIds: labels,
        snippet: "hello",
        internalDate: String(sentAt),
        payload: {
          mimeType: "text/plain",
          headers: [
            { name: "From", value: "A Sender <a@example.org>" },
            { name: "Subject", value: subject },
          ],
          body: { data: toBase64Url("body") },
        },
      },
    ],
  };
}

/** A fake Gmail that serves a fixed set of threads and one page of history. */
export function fakeGmail(state: {
  threads: Record<string, ReturnType<typeof gmailThread>>;
  /** Changed threads, or whole history records. */
  history?: (string | object)[];
  historyGone?: boolean;
  /** Gmail search results by query; without it, every thread matches. */
  search?: Record<string, string[]>;
  searchFails?: boolean;
  /** Headers asked for on their own, by email. */
  headers?: Record<string, { name: string; value: string }[]>;
}) {
  const calls: string[] = [];
  const impl = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input));
    const format = url.searchParams.get("format");
    calls.push(`${init?.method ?? "GET"} ${url.pathname}${format === "minimal" ? " minimal" : ""}`);
    const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
    if (url.hostname === "oauth2.googleapis.com") return json({ access_token: "at", expires_in: 3600 });
    const path = url.pathname.replace("/gmail/v1/users/me", "");
    if (path === "/profile") return json({ emailAddress: "you@example.com", historyId: "100" });
    if (path === "/labels") return json({ labels: [{ id: "INBOX", name: "INBOX", type: "system" }] });
    if (path === "/watch") return json({ historyId: "100", expiration: String(Date.now() + 7 * 86_400_000) });
    if (path === "/threads") {
      const q = url.searchParams.get("q") ?? "";
      if (state.searchFails && state.search) return json({ error: "unavailable" }, 503);
      const ids = state.search ? (state.search[q] ?? []) : Object.keys(state.threads);
      return json({ threads: ids.map((id) => ({ id })) });
    }
    if (path === "/history") {
      if (state.historyGone) return json({ error: "gone" }, 404);
      return json({ historyId: "200", history: (state.history ?? []).map((t, i) => ({ id: String(i), ...(typeof t === "string" ? { messages: [{ id: "x", threadId: t }] } : t) })) });
    }
    if (/^\/threads\/[^/]+\/modify$/.test(path)) return json({ id: "ok" });
    const m = path.match(/^\/threads\/([^/]+)$/);
    if (m) {
      const t = state.threads[decodeURIComponent(m[1]!)];
      if (!t) return json({ error: "not found" }, 404);
      return json(format === "minimal" ? { id: t.id, messages: t.messages.map(({ id, threadId, labelIds }) => ({ id, threadId, labelIds })) } : t);
    }
    const mail = path.match(/^\/messages\/([^/]+)$/);
    if (mail && format === "metadata") {
      const headers = state.headers?.[decodeURIComponent(mail[1]!)];
      return headers ? json({ id: mail[1], payload: { headers } }) : json({ error: "not found" }, 404);
    }
    return json({ error: `unexpected ${path}` }, 500);
  }) as typeof fetch;
  return { impl, calls };
}

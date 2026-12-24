// Leaving a mailing list the way its emails say to: the List-Unsubscribe headers (RFC 2369 and RFC 8058).

export interface Unsubscribe {
  /** Always https. Null when the list only takes an email. */
  url: string | null;
  /** The address takes a request from Tern as it is, with no page to fill in. */
  oneClick: boolean;
}

interface Header {
  name: string;
  value: string;
}

const MAX_URL = 4000;

/**
 * A web address from an email that Tern may call or offer to open. The email's sender picks it, so it
 * has to be an ordinary public one: no password in it, no port, no bare IP address or local name.
 */
export function publicUrl(raw: string): string | null {
  if (raw.length > MAX_URL) return null;
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    return null;
  }
  const host = url.hostname.toLowerCase();
  const named = /^([a-z0-9_]([a-z0-9_-]*[a-z0-9_])?\.)+[a-z][a-z0-9-]*[a-z0-9]$/.test(host) && !/\.(local|localhost|internal|lan|home|arpa|test|invalid)$/.test(host);
  return url.protocol === "https:" && !url.username && !url.password && !url.port && named ? url.toString() : null;
}

/** How to leave the list an email came from, or null when it didn't come from one. */
export function readUnsubscribe(headers: Header[] | undefined): Unsubscribe | null {
  const all = (name: string) => (headers ?? []).filter((h) => h.name.toLowerCase() === name).map((h) => h.value);
  const listed = all("list-unsubscribe").join(", ");
  const ways = [...listed.matchAll(/<([^>]*)>/g)].map((m) => m[1]!.replace(/\s+/g, ""));
  if (!ways.length) return null;
  // A discussion group, where the sender is whoever wrote and not the list.
  if (all("list-post").some((v) => /<\s*mailto:/i.test(v))) return null;
  const url = ways.map(publicUrl).find((u) => u !== null) ?? null;
  // Only Google's own check counts, which it puts first: anyone can write one of these into an email.
  const checked = all("authentication-results")[0] ?? "";
  const signed = /^\s*mx\.google\.com\s*;/i.test(checked) && /\bdkim=pass\b/i.test(checked);
  const oneClick = url !== null && signed && all("list-unsubscribe-post").some((v) => /^\s*List-Unsubscribe=One-Click\s*$/i.test(v));
  return { url, oneClick };
}

/** As it's stored with an email: empty for one that's from no list. */
export const storeUnsubscribe = (u: Unsubscribe | null): string => (u ? JSON.stringify(u) : "");

/**
 * Asks a sender to stop, as RFC 8058 says to: this one line, and nothing that says who is asking. A
 * redirect isn't followed or taken for a yes, since it usually leads to a page that wants an answer.
 */
export async function askToStop(url: string, fetchImpl: typeof fetch = (input, init) => fetch(input, init)): Promise<boolean> {
  const safe = publicUrl(url);
  if (!safe) return false;
  try {
    const res = await fetchImpl(safe, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: "List-Unsubscribe=One-Click",
      redirect: "manual",
      signal: AbortSignal.timeout(15_000),
    });
    await res.body?.cancel();
    return res.ok;
  } catch {
    return false;
  }
}

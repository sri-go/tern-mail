import type { Context } from "hono";

/** A short fingerprint of some text. It only tells versions apart; nothing secret rests on it. */
export async function fingerprint(text: string): Promise<string> {
  const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));
  return btoa(String.fromCharCode(...hash.subarray(0, 12)));
}

/** Weak, because Cloudflare compresses the answer on its way out. */
const tag = (version: string) => `W/"${version}"`;

/** Whether the app says it already has this version. */
export const hasVersion = (c: Context, version: string) => c.req.header("if-none-match") === tag(version);

/**
 * Answers with JSON, or with an empty 304 when the app already has this version. That saves sending
 * it, and the app reading it and working out that nothing changed.
 */
export function versioned(c: Context, version: string, body: string | (() => string)) {
  c.header("ETag", tag(version));
  c.header("Cache-Control", "private, no-cache");
  if (hasVersion(c, version)) return c.body(null, 304);
  c.header("Content-Type", "application/json");
  return c.body(typeof body === "string" ? body : body());
}

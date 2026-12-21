import { isPixelUrl, PIXEL } from "./readstatus";

/**
 * Fetches an email's remote images for the apps, so senders see Cloudflare's address instead
 * of yours and can't learn where you are. It sits behind the app's sign-in, so it can't be
 * used as an open proxy. Senders can still tell that an image was fetched.
 */

/** Big enough for any real email image; stops the proxy from streaming huge files. */
const MAX_BYTES = 15 * 1024 * 1024;

export async function proxyImage(raw: string | undefined, fetchImpl: typeof fetch = (input, init) => fetch(input, init)): Promise<Response> {
  let url: URL;
  try {
    url = new URL(raw ?? "");
  } catch {
    return new Response("Bad image address", { status: 400 });
  }
  if (url.protocol !== "https:" && url.protocol !== "http:") return new Response("Bad image address", { status: 400 });

  // Your own read-status pixel, in a sent copy or quoted in a reply: loading it would count you.
  if (isPixelUrl(url)) return new Response(PIXEL, { headers: { "Content-Type": "image/gif", "Cache-Control": "private, max-age=86400" } });

  let upstream: Response;
  try {
    upstream = await fetchImpl(url.toString(), {
      // Nothing that identifies you: no cookies, referrer or app-specific headers.
      headers: { Accept: "image/*", "User-Agent": "Mozilla/5.0 (compatible; TernImageProxy)" },
      redirect: "follow",
      cf: { cacheTtl: 86400, cacheEverything: true },
    } as RequestInit);
  } catch {
    return new Response("Couldn't fetch the image", { status: 502 });
  }
  if (!upstream.ok) return new Response("Couldn't fetch the image", { status: 502 });

  const type = upstream.headers.get("content-type") ?? "";
  // Only images: never pass HTML, scripts or SVG (which can carry scripts) back to the app.
  if (!/^image\/(png|jpe?g|gif|webp|avif|bmp|x-icon|vnd\.microsoft\.icon)\b/i.test(type)) {
    return new Response("Not an image", { status: 415 });
  }
  const length = Number(upstream.headers.get("content-length") ?? 0);
  if (length > MAX_BYTES) return new Response("Image too large", { status: 413 });

  return new Response(upstream.body, {
    headers: { "Content-Type": type, "Cache-Control": "private, max-age=86400", "X-Content-Type-Options": "nosniff" },
  });
}

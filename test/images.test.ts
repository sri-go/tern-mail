import { describe, expect, it } from "vitest";
import { proxyImage } from "../src/worker/images";
import { demoEnv, request } from "./api";

const upstream = (body: string, headers: Record<string, string>, status = 200) => {
  const calls: { url: string; init?: RequestInit }[] = [];
  const impl = (async (input: RequestInfo | URL, init?: RequestInit) => {
    calls.push({ url: String(input), init });
    return new Response(body, { status, headers });
  }) as typeof fetch;
  return { impl, calls };
};

describe("the image proxy", () => {
  it("passes an image through without cookies or a referrer", async () => {
    const fake = upstream("GIF89a", { "content-type": "image/gif" });
    const res = await proxyImage("https://cdn.example.com/logo.gif", fake.impl);
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toBe("image/gif");
    expect(await res.text()).toBe("GIF89a");
    const sent = new Headers(fake.calls[0]!.init?.headers);
    expect(sent.get("cookie")).toBeNull();
    expect(sent.get("referer")).toBeNull();
  });

  it("refuses anything that isn't a raster image", async () => {
    for (const type of ["text/html", "image/svg+xml", "application/javascript", ""]) {
      const res = await proxyImage("https://example.com/x", upstream("<script>", { "content-type": type }).impl);
      expect(res.status, type).toBe(415);
    }
  });

  it("refuses non-web addresses and failed fetches", async () => {
    const fake = upstream("", { "content-type": "image/png" });
    for (const bad of ["file:///etc/passwd", "javascript:alert(1)", "not a url", undefined]) {
      expect((await proxyImage(bad, fake.impl)).status).toBe(400);
    }
    expect(fake.calls).toHaveLength(0);
    expect((await proxyImage("https://example.com/gone.png", upstream("", { "content-type": "image/png" }, 404).impl)).status).toBe(502);
  });

  it("answers Tern's own read-status pixel without loading it, so you aren't counted", async () => {
    const fake = upstream("GIF89a", { "content-type": "image/gif" });
    const res = await proxyImage(`https://tern.test/t/${"a1".repeat(16)}.gif`, fake.impl);
    expect(res.headers.get("content-type")).toBe("image/gif");
    expect(fake.calls).toHaveLength(0);
  });

  it("refuses images over the size cap", async () => {
    const res = await proxyImage("https://example.com/huge.png", upstream("", { "content-type": "image/png", "content-length": String(50 * 1024 * 1024) }).impl);
    expect(res.status).toBe(413);
  });

  it("only works for a signed-in app, so it can't be used as an open proxy", async () => {
    const res = await request(demoEnv(), "/api/img?u=https%3A%2F%2Fexample.com%2Fa.png");
    expect(res.status).toBe(401);
  });
});

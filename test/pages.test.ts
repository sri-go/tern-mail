import { describe, expect, it } from "vitest";
import { demoEnv, request } from "./api";

describe("the public pages", () => {
  it("open without signing in, and load nothing", async () => {
    for (const path of ["/", "/privacy"]) {
      const res = await request(demoEnv(), path);
      expect(res.status).toBe(200);
      expect(res.headers.get("content-type")).toContain("text/html");
      expect(res.headers.get("content-security-policy")).toContain("default-src 'none'");
      expect(await res.text()).not.toMatch(/<script|<img|<link/);
    }
  });

  it("link to each other, as Google asks", async () => {
    expect(await (await request(demoEnv(), "/")).text()).toContain('href="/privacy"');
    expect(await (await request(demoEnv(), "/privacy")).text()).toContain('href="/"');
  });

  it("say nothing about whose Worker it is", async () => {
    const env = { ...demoEnv(), DEMO_MODE: "false", ALLOWED_EMAIL: "someone@example.com" };
    for (const path of ["/", "/privacy"]) expect(await (await request(env, path)).text()).not.toMatch(/[\w.]+@[\w.]+/);
  });
});

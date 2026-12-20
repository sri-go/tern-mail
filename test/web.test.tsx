// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { app } from "../src/worker/index";
import App from "../src/web/App";
import { makeDb } from "./sqlite-db";

/**
 * Runs the real web app against the real Worker routes and a real (in-memory) SQLite
 * database in demo mode, by routing the page's fetch calls straight into the Hono app.
 */
(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
let cookie = "";
let env: Record<string, unknown>;

beforeEach(async () => {
  cookie = "";
  env = { DB: makeDb(), DEMO_MODE: "true" };
  globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input), "http://localhost");
    const headers = new Headers(init?.headers);
    if (cookie) headers.set("cookie", cookie);
    const res = await app.fetch(new Request(url, { ...init, headers }), env, {
      waitUntil: () => undefined,
      passThroughOnException: () => undefined,
      props: {},
    } as unknown as ExecutionContext);
    const set = res.headers.get("set-cookie");
    if (set?.startsWith("tern_session=")) cookie = set.split(";")[0]!;
    return res;
  }) as typeof fetch;
  window.matchMedia = ((q: string) => ({ matches: q.includes("pointer: fine"), media: q, addEventListener() {}, removeEventListener() {} })) as never;
  Element.prototype.scrollIntoView = () => undefined;
  window.location.hash = "#/inbox";
  await fetch("/auth/login", { redirect: "manual" });
});

afterEach(() => cleanup());

const key = (k: string, opts: KeyboardEventInit = {}) => act(() => void window.dispatchEvent(new KeyboardEvent("keydown", { key: k, bubbles: true, ...opts })));
const rows = () => screen.getAllByRole("option");

describe("the web app", () => {
  it("shows the inbox, archives with e, and undoes with z", async () => {
    render(<App />);
    await waitFor(() => expect(rows().length).toBe(12));
    expect(rows()[0]!.textContent).toContain("Dinner Thursday?");

    await key("j");
    expect(rows()[1]!.getAttribute("aria-selected")).toBe("true");
    await key("e");
    await waitFor(() => expect(rows().length).toBe(11));
    expect(screen.getByText("Done")).toBeTruthy();
    expect(screen.queryByText("Invoice #1042 from Lumen Studio")).toBeNull();

    await key("z");
    await waitFor(() => expect(rows().length).toBe(12));
  });

  it("opens a thread with Enter, marks it read, and goes back with Escape", async () => {
    render(<App />);
    await waitFor(() => expect(rows().length).toBe(12));
    await key("Enter");
    await waitFor(() => expect(screen.getByRole("heading", { name: "Dinner Thursday?" })).toBeTruthy());
    expect(window.location.hash).toBe("#/thread/demo-dinner");
    await key("Escape");
    await waitFor(() => expect(rows().length).toBe(12));
    // Opening the thread marked it read.
    expect(rows()[0]!.dataset.unread).toBe("false");
    expect(rows()[1]!.dataset.unread).toBe("true");
  });

  it("snoozes from the keyboard with h and a number", async () => {
    render(<App />);
    await waitFor(() => expect(rows().length).toBe(12));
    await key("h");
    const dialog = await screen.findByRole("dialog", { name: "Snooze until" });
    expect(within(dialog).getByText("Tomorrow morning")).toBeTruthy();
    fireEvent.click(within(dialog).getByText("Next week"));
    await waitFor(() => expect(rows().length).toBe(11));
    const snoozed = (await (await fetch("/api/threads?mailbox=snoozed")).json()) as { id: string }[];
    expect(snoozed.map((t) => t.id)).toEqual(["demo-dinner"]);
  });

  it("archives a row with a right swipe", async () => {
    render(<App />);
    await waitFor(() => expect(rows().length).toBe(12));
    const row = rows()[0]!.querySelector(".swipe-row")!;
    Object.defineProperty(row.parentElement!, "offsetWidth", { value: 400 });
    await act(async () => {
      fireEvent.pointerDown(row, { pointerId: 1, clientX: 10, clientY: 10, pointerType: "touch" });
      fireEvent.pointerMove(row, { pointerId: 1, clientX: 60, clientY: 12, pointerType: "touch" });
      fireEvent.pointerMove(row, { pointerId: 1, clientX: 140, clientY: 12, pointerType: "touch" });
    });
    expect(screen.getAllByText("Done").length).toBeGreaterThan(0);
    await act(async () => {
      fireEvent.pointerUp(row, { pointerId: 1, clientX: 140, clientY: 12, pointerType: "touch" });
      await new Promise((r) => setTimeout(r, 250));
    });
    await waitFor(() => expect(rows().length).toBe(11));
    expect(screen.queryByText("Dinner Thursday?")).toBeNull();
  });

  it("shows an agent's draft in the review queue and sends it", async () => {
    await fetch("/api/drafts", {
      method: "POST",
      headers: { "x-tern": "1", "content-type": "application/json" },
      body: JSON.stringify({ threadId: "demo-landlord", body: "Monday 9 to 12 works." }),
    });
    window.location.hash = "#/review";
    render(<App />);
    await screen.findByDisplayValue("Monday 9 to 12 works.");
    fireEvent.click(screen.getByRole("button", { name: /Send/ }));
    await waitFor(() => expect(screen.getByText(/No drafts to review/)).toBeTruthy());
    expect(screen.getByText(/Sent to Dan Okafor/)).toBeTruthy();
  });

  it("opens the command palette with Cmd+K", async () => {
    render(<App />);
    await waitFor(() => expect(rows().length).toBe(12));
    await key("k", { metaKey: true });
    expect(await screen.findByRole("dialog", { name: "Commands" })).toBeTruthy();
    expect(screen.getByText("Go to review queue")).toBeTruthy();
  });
});

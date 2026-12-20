// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import App from "../src/web/App";
import { installBridge } from "./support/bridge";

/**
 * Runs the real web app against the real Worker routes and a real (in-memory) SQLite
 * database in demo mode, by routing the page's fetch calls straight into the Hono app.
 */
(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
beforeEach(async () => {
  window.location.hash = "#/inbox";
  await installBridge();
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
    const wrap = row.parentElement!;
    // A real browser sends later pointer events only to the capturing element, so it
    // has to be the row that holds the handlers.
    const captured: Element[] = [];
    const orig = Element.prototype.setPointerCapture;
    Element.prototype.setPointerCapture = function (this: Element) { captured.push(this); };
    Object.defineProperty(wrap, "offsetWidth", { value: 400 });
    await act(async () => {
      fireEvent.pointerDown(row, { pointerId: 1, clientX: 40, clientY: 10, pointerType: "touch" });
      fireEvent.pointerMove(row, { pointerId: 1, clientX: 90, clientY: 12, pointerType: "touch" });
      fireEvent.pointerMove(row, { pointerId: 1, clientX: 170, clientY: 12, pointerType: "touch" });
    });
    expect(wrap.dataset.action).toBe("right-short");
    Element.prototype.setPointerCapture = orig;
    expect(captured).toEqual([row]);
    await act(async () => {
      fireEvent.pointerUp(row, { pointerId: 1, clientX: 170, clientY: 12, pointerType: "touch" });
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

  it("moves between sections by swiping the bottom bar and with Tab", async () => {
    window.matchMedia = ((q: string) => ({ matches: false, media: q, addEventListener() {}, removeEventListener() {} })) as never;
    render(<App />);
    await waitFor(() => expect(rows().length).toBe(12));
    const bar = await screen.findByRole("tablist", { name: "Sections" });
    expect(within(bar).getAllByRole("tab").map((t) => t.textContent)).toEqual(["Inbox12", "Starred1", "Travel2", "Receipts1"]);

    // Finger moves left: next section.
    await act(async () => {
      fireEvent.pointerDown(bar, { pointerId: 2, clientX: 300, clientY: 800, pointerType: "touch" });
      fireEvent.pointerMove(bar, { pointerId: 2, clientX: 280, clientY: 801, pointerType: "touch" });
      fireEvent.pointerMove(bar, { pointerId: 2, clientX: 220, clientY: 801, pointerType: "touch" });
      fireEvent.pointerUp(bar, { pointerId: 2, clientX: 220, clientY: 801, pointerType: "touch" });
    });
    await waitFor(() => expect(window.location.hash).toBe("#/starred"));
    await waitFor(() => expect(rows().length).toBe(1));

    await key("Tab");
    await waitFor(() => expect(window.location.hash).toBe("#/label/Label_travel"));
    await waitFor(() => expect(rows().length).toBe(2));

    // Finger moves right: back to the previous section.
    await act(async () => {
      fireEvent.pointerDown(bar, { pointerId: 3, clientX: 100, clientY: 800, pointerType: "touch" });
      fireEvent.pointerMove(bar, { pointerId: 3, clientX: 120, clientY: 800, pointerType: "touch" });
      fireEvent.pointerMove(bar, { pointerId: 3, clientX: 180, clientY: 800, pointerType: "touch" });
      fireEvent.pointerUp(bar, { pointerId: 3, clientX: 180, clientY: 800, pointerType: "touch" });
    });
    await waitFor(() => expect(window.location.hash).toBe("#/starred"));
  });

  it("opens the command palette with Cmd+K", async () => {
    render(<App />);
    await waitFor(() => expect(rows().length).toBe(12));
    await key("k", { metaKey: true });
    expect(await screen.findByRole("dialog", { name: "Commands" })).toBeTruthy();
    expect(screen.getByText("Go to review queue")).toBeTruthy();
  });
});

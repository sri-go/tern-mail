// @vitest-environment jsdom
import { findAllByRole, findByText, fireEvent, waitFor } from "@testing-library/dom";
import { existsSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { describe, expect, it } from "vitest";
import { installBridge } from "./support/bridge";

/**
 * Smoke-tests the production bundle (Preact, minified) against the real Worker code.
 * Run `npm run build` first; the test is skipped when there is no build.
 */
const assets = join(process.cwd(), "dist/client/assets");
const bundle = existsSync(assets) ? readdirSync(assets).find((f) => f.endsWith(".js")) : undefined;

describe.skipIf(!bundle)("the production build", () => {
  it("renders the inbox and archives with e", async () => {
    (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = false;
    window.location.hash = "#/inbox";
    await installBridge();
    document.body.innerHTML = '<div id="root"></div>';
    await import(/* @vite-ignore */ pathToFileURL(join(assets, bundle!)).href);
    const rows = await findAllByRole(document.body, "option", {}, { timeout: 3000 });
    expect(rows.length).toBe(12);
    fireEvent.keyDown(window, { key: "e" });
    await waitFor(async () => expect((await findAllByRole(document.body, "option")).length).toBe(11));
    expect(await findByText(document.body, "Done")).toBeTruthy();
  });
});

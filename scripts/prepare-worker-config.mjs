// Used by .github/workflows/worker.yml before it deploys. The Worker's settings (the allowed
// email, the database id, the Google project) come from a repository secret, but Wrangler prints
// them when it deploys, and this repository's CI logs are public. This tells GitHub to hide each
// value in the log. It also turns off `preview_urls`, whatever the secret says: with it on, every old
// version of the Worker keeps its own public address, with the live mail and without later security
// fixes. It fails, so nothing deploys, if the settings can't be read.
import { readFileSync, writeFileSync } from "node:fs";

const file = process.argv[2];
if (!file) throw new Error("Usage: node scripts/prepare-worker-config.mjs <wrangler config>");

/** Wrangler's config allows comments and trailing commas; JSON.parse doesn't. */
function parseJsonc(text) {
  const bare = text.replace(/("(?:\\.|[^"\\])*")|\/\/[^\n]*|\/\*[\s\S]*?\*\//g, (_, string) => string ?? "");
  return JSON.parse(bare.replace(/,(\s*[}\]])/g, "$1"));
}

const config = parseJsonc(readFileSync(file, "utf8"));
const values = [
  config.name,
  config.account_id,
  ...(config.d1_databases ?? []).flatMap((d) => [d.database_id, d.database_name]),
  ...Object.values(config.vars ?? {}),
];
// Short values such as "false" would blank out ordinary words in the log and give nothing away.
const whole = values.filter((v) => typeof v === "string" && v.length > 5);
// Wrangler cuts long values short when it prints them, and a mask only hides an exact match. So
// the names inside a value (a project id, a subdomain) are hidden on their own too; plain words
// such as "projects" are left alone.
const names = whole.flatMap((v) => v.split(/[@/:.]/)).filter((part) => part.length > 5 && /[-_\d]/.test(part));
const secret = [...new Set([...whole, ...names])];
for (const value of secret) console.log(`::add-mask::${value}`);
console.log(`Hid ${secret.length} settings from this log.`);

writeFileSync(file, JSON.stringify({ ...config, preview_urls: false }, null, 2));

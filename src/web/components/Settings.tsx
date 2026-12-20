import { useState } from "react";
import type { AccountStatus } from "../../shared/types";
import { api } from "../api";
import { relative } from "../format";

export function Settings({ me, onSync, onSignOut }: { me: AccountStatus; onSync: () => void; onSignOut: () => void }) {
  const [token, setToken] = useState<string | null>(null);
  const [copied, setCopied] = useState<string | null>(null);
  const endpoint = `${window.location.origin}/mcp`;
  const claudeCode = `claude mcp add --transport http tern ${endpoint} --header "Authorization: Bearer ${token ?? "YOUR_TOKEN"}"`;

  const copy = async (text: string, what: string) => {
    await navigator.clipboard.writeText(text);
    setCopied(what);
    window.setTimeout(() => setCopied(null), 1500);
  };

  const section = "border-b border-line bg-panel px-4 py-5 md:rounded-lg md:border md:px-6";
  return (
    <div className="flex-1 overflow-y-auto">
      <div className="mx-auto flex max-w-2xl flex-col pb-24 md:gap-4 md:px-6 md:py-6">
        <section className={section}>
          <h2 className="font-semibold">Account</h2>
          <p className="mt-1 text-sm text-muted">
            {me.email}
            {me.demo && " · demo inbox, nothing reaches Gmail"}
          </p>
          <p className="mt-1 text-sm text-muted">
            {me.lastSyncAt ? `Last synced ${relative(me.lastSyncAt)}` : "Not synced yet"}
            {me.lastSyncError && <span className="block text-later">Sync problem: {me.lastSyncError}</span>}
          </p>
          <div className="mt-3 flex flex-wrap gap-2">
            <button className="rounded-lg border border-line px-3 py-1.5 text-sm" onClick={onSync}>
              Sync now
            </button>
            {!me.demo && (!me.gmailConnected || me.lastSyncError) && (
              <a className="rounded-lg border border-line px-3 py-1.5 text-sm" href="/auth/login">
                Reconnect Gmail
              </a>
            )}
            <button className="rounded-lg px-3 py-1.5 text-sm text-muted" onClick={onSignOut}>
              Sign out
            </button>
          </div>
        </section>

        <section className={section}>
          <h2 className="font-semibold">Connect an agent</h2>
          <p className="mt-1 text-sm text-muted">
            Agents use Tern through MCP. They can read, sort, snooze and draft. Only you can send, from the review queue.
          </p>
          <div className="mt-3 text-sm">
            <div className="text-faint">Endpoint</div>
            <code className="mt-1 block break-all rounded bg-paper px-2 py-1.5">{endpoint}</code>
          </div>
          {token ? (
            <div className="mt-3 text-sm">
              <div className="text-faint">Token. Copy it now; Tern only keeps a hash of it.</div>
              <code className="mt-1 block break-all rounded bg-paper px-2 py-1.5">{token}</code>
              <div className="mt-3 text-faint">Add it to Claude Code</div>
              <code className="mt-1 block break-all rounded bg-paper px-2 py-1.5">{claudeCode}</code>
              <div className="mt-2 flex gap-2">
                <button className="rounded-lg border border-line px-3 py-1.5" onClick={() => copy(token, "token")}>
                  {copied === "token" ? "Copied" : "Copy token"}
                </button>
                <button className="rounded-lg border border-line px-3 py-1.5" onClick={() => copy(claudeCode, "cmd")}>
                  {copied === "cmd" ? "Copied" : "Copy command"}
                </button>
              </div>
            </div>
          ) : (
            <button
              className="mt-3 rounded-lg bg-accent px-3 py-1.5 text-sm font-medium text-white"
              onClick={async () => {
                if (me.mcpTokenSet && !window.confirm("Making a new token stops the old one from working. Go ahead?")) return;
                setToken((await api.rotateMcpToken()).token);
              }}
            >
              {me.mcpTokenSet ? "Replace the agent token" : "Make an agent token"}
            </button>
          )}
        </section>

        <section className={section}>
          <h2 className="font-semibold">On your phone</h2>
          <p className="mt-1 text-sm text-muted">
            Open this page in Safari, tap Share, then Add to Home Screen. Swipe the bar at the bottom to move between sections. Swipe a thread right
            to mark it done, further to star it. Swipe left to snooze, further to label.
          </p>
        </section>
      </div>
    </div>
  );
}

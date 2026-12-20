import { useEffect, useState } from "react";
import type { AccountStatus, SorterStatus } from "../../shared/types";
import { api } from "../api";
import { relative } from "../format";

export function Settings({ me, onSync, onSignOut }: { me: AccountStatus; onSync: () => void; onSignOut: () => void }) {
  const [token, setToken] = useState<string | null>(null);
  const [copied, setCopied] = useState<string | null>(null);
  const [sorter, setSorter] = useState<SorterStatus | null>(null);
  const [savingSorter, setSavingSorter] = useState(false);
  useEffect(() => {
    api.sorter().then(setSorter, () => undefined);
  }, []);
  const changeSorter = async (patch: { enabled?: boolean; archiveNoise?: boolean }) => {
    setSavingSorter(true);
    try {
      setSorter(await api.setSorter(patch));
      onSync();
    } finally {
      setSavingSorter(false);
    }
  };
  const endpoint = `${window.location.origin}/mcp`;
  const claudeCode = `claude mcp add --transport http tern ${endpoint} --header "Authorization: Bearer ${token ?? "YOUR_TOKEN"}"`;

  const copy = async (text: string, what: string) => {
    await navigator.clipboard.writeText(text);
    setCopied(what);
    window.setTimeout(() => setCopied(null), 1500);
  };

  const section = "mx-2 rounded-[26px] bg-panel px-5 py-5 shadow-[0_1px_2px_rgba(20,28,38,0.06)] md:mx-0 md:px-6";
  return (
    <div className="scroll-area flex-1 overflow-y-auto">
      <div className="mx-auto flex max-w-2xl flex-col gap-2 md:gap-4 md:px-6">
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
            <button className="glass glass-press rounded-full px-4 py-1.5 text-sm" onClick={onSync}>
              Sync now
            </button>
            {!me.demo && (!me.gmailConnected || me.lastSyncError) && (
              <a className="glass glass-press rounded-full px-4 py-1.5 text-sm" href="/auth/login">
                Reconnect Gmail
              </a>
            )}
            <button className="rounded-full px-3 py-1.5 text-sm text-muted" onClick={onSignOut}>
              Sign out
            </button>
          </div>
        </section>

        <section className={section}>
          <h2 className="font-semibold">Sorting</h2>
          <p className="mt-1 text-sm text-muted">
            Tern labels new mail as it arrives: Needs reply, Travel, Receipts, Newsletters, Notifications and Promos. Mail Gmail already put in a
            tab is filed by that tab. Every change shows in Review, and you can undo it.
          </p>
          {sorter && (
            <>
              <label className="mt-3 flex items-center justify-between gap-3 text-sm">
                <span>Sort new mail</span>
                <input
                  type="checkbox"
                  role="switch"
                  className="h-5 w-5 accent-[var(--color-accent)]"
                  checked={sorter.enabled}
                  disabled={savingSorter}
                  onChange={(e) => changeSorter({ enabled: e.target.checked })}
                />
              </label>
              <label className="mt-2 flex items-center justify-between gap-3 text-sm">
                <span>
                  Archive the noise
                  <span className="block text-faint">Newsletters, notifications and promos leave the inbox. Starred mail stays.</span>
                </span>
                <input
                  type="checkbox"
                  role="switch"
                  className="h-5 w-5 accent-[var(--color-accent)]"
                  checked={sorter.archiveNoise}
                  disabled={savingSorter}
                  onChange={(e) => changeSorter({ archiveNoise: e.target.checked })}
                />
              </label>
              <p className="mt-3 text-sm text-faint">
                {sorter.claude === "demo" && "In the demo, simple word rules stand in for Claude."}
                {sorter.claude === "connected" && "Claude sorts the mail Gmail's tabs don't settle."}
                {sorter.claude === "missing" &&
                  "Only Gmail's tabs are used for now. Add an ANTHROPIC_API_KEY secret to the Worker to have Claude sort the rest."}
                {sorter.lastError && <span className="block text-later">{sorter.lastError}</span>}
              </p>
            </>
          )}
        </section>

        <section className={section}>
          <h2 className="font-semibold">Connect an agent</h2>
          <p className="mt-1 text-sm text-muted">
            Agents use Tern through MCP. They can read, sort, snooze and draft. Only you can send, from the review queue.
          </p>
          <div className="mt-3 text-sm">
            <div className="text-faint">Endpoint</div>
            <code className="mt-1 block break-all rounded-xl bg-paper px-3 py-2">{endpoint}</code>
          </div>
          {token ? (
            <div className="mt-3 text-sm">
              <div className="text-faint">Token. Copy it now; Tern only keeps a hash of it.</div>
              <code className="mt-1 block break-all rounded-xl bg-paper px-3 py-2">{token}</code>
              <div className="mt-3 text-faint">Add it to Claude Code</div>
              <code className="mt-1 block break-all rounded-xl bg-paper px-3 py-2">{claudeCode}</code>
              <div className="mt-2 flex gap-2">
                <button className="glass glass-press rounded-full px-4 py-1.5" onClick={() => copy(token, "token")}>
                  {copied === "token" ? "Copied" : "Copy token"}
                </button>
                <button className="glass glass-press rounded-full px-4 py-1.5" onClick={() => copy(claudeCode, "cmd")}>
                  {copied === "cmd" ? "Copied" : "Copy command"}
                </button>
              </div>
            </div>
          ) : (
            <button
              className="glass-press mt-3 rounded-full bg-accent px-4 py-1.5 text-sm font-medium text-white"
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

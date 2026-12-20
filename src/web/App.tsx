import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import type { AccountStatus, ActionRecord, BaseMailbox, Draft, Label, Mailbox, Section, ThreadDetail, ThreadSummary } from "../shared/types";
import { api, ApiError, type ThreadAction } from "./api";
import { Composer, type ComposerValue } from "./components/Composer";
import { Icon, Mark } from "./components/icons";
import { CommandPalette, HelpSheet, LabelPicker, SnoozePicker, Toast, type Command } from "./components/Overlays";
import { Review } from "./components/Review";
import { Settings } from "./components/Settings";
import { SectionBar } from "./components/SectionBar";
import type { SwipeActions } from "./components/SwipeRow";
import { ThreadList } from "./components/ThreadList";
import { ThreadView } from "./components/ThreadView";

// ---------- routing ----------

type Route =
  | { name: "list"; mailbox: Mailbox; q?: string }
  | { name: "thread"; id: string }
  | { name: "review" }
  | { name: "settings" };

const MAILBOXES: { id: BaseMailbox; label: string; key: string; empty: string }[] = [
  { id: "inbox", label: "Inbox", key: "i", empty: "Inbox clear. Nothing needs you right now." },
  { id: "starred", label: "Starred", key: "s", empty: "No starred threads." },
  { id: "snoozed", label: "Snoozed", key: "z", empty: "Nothing snoozed." },
  { id: "sent", label: "Sent", key: "t", empty: "Nothing sent yet." },
  { id: "all", label: "All mail", key: "a", empty: "No mail." },
];

function parseHash(hash: string): Route {
  const parts = hash.replace(/^#\/?/, "").split("/").map(decodeURIComponent);
  const [head, arg] = parts;
  if (head === "thread" && arg) return { name: "thread", id: arg };
  if (head === "review") return { name: "review" };
  if (head === "settings") return { name: "settings" };
  if (head === "search") return { name: "list", mailbox: "all", q: arg ?? "" };
  if (head === "label" && arg) return { name: "list", mailbox: `label:${arg}` };
  const box = MAILBOXES.find((m) => m.id === head);
  return { name: "list", mailbox: box?.id ?? "inbox" };
}

function routeHash(r: Route): string {
  if (r.name === "thread") return `#/thread/${encodeURIComponent(r.id)}`;
  if (r.name === "review") return "#/review";
  if (r.name === "settings") return "#/settings";
  if (r.q !== undefined) return `#/search/${encodeURIComponent(r.q)}`;
  if (r.mailbox.startsWith("label:")) return `#/label/${encodeURIComponent(r.mailbox.slice(6))}`;
  return `#/${r.mailbox}`;
}

function useRoute(): [Route, (r: Route, replace?: boolean) => void] {
  const [route, setRoute] = useState(() => parseHash(window.location.hash));
  useEffect(() => {
    const on = () => setRoute(parseHash(window.location.hash));
    window.addEventListener("hashchange", on);
    return () => window.removeEventListener("hashchange", on);
  }, []);
  const go = useCallback((r: Route, replace = false) => {
    const hash = routeHash(r);
    if (replace) window.history.replaceState(null, "", hash);
    else window.location.hash = hash;
    setRoute(r);
  }, []);
  return [route, go];
}

function belongs(t: ThreadSummary, r: Route): boolean {
  if (r.name !== "list" || r.q !== undefined) return true;
  if (r.mailbox.startsWith("label:")) return t.labels.includes(r.mailbox.slice(6));
  switch (r.mailbox) {
    case "inbox":
      return t.inInbox;
    case "starred":
      return t.starred;
    case "snoozed":
      return t.snoozedUntil != null;
    case "sent":
      return t.labels.includes("SENT");
    default:
      return true;
  }
}

const isTyping = (e: KeyboardEvent) => {
  const el = e.target as HTMLElement | null;
  return Boolean(el && (el.tagName === "INPUT" || el.tagName === "TEXTAREA" || el.isContentEditable));
};

// ---------- sign-in ----------

function SignIn({ demo }: { demo: boolean }) {
  return (
    <div className="flex h-full flex-col items-center justify-center gap-6 p-8 text-center">
      <Mark size={56} />
      <div>
        <h1 className="text-2xl font-semibold">Tern</h1>
        <p className="mt-2 max-w-sm text-muted">Your agent works the inbox first. You review what it did, fix what it got wrong and send.</p>
      </div>
      <a href="/auth/login" className="glass-press rounded-full bg-accent px-6 py-3 font-medium text-white shadow-[inset_0_1px_0_rgba(255,255,255,0.35),0_10px_30px_-10px_rgba(18,122,114,0.6)]">
        {demo ? "Open the demo inbox" : "Sign in with Google"}
      </a>
    </div>
  );
}

// ---------- app ----------

type Overlay = null | "snooze" | "label" | "palette" | "help";
interface ComposerState {
  title: string;
  threadId: string | null;
  replyAll: boolean;
  initial: ComposerValue;
}

export default function App() {
  const [me, setMe] = useState<AccountStatus | null>(null);
  const [auth, setAuth] = useState<"loading" | "out" | "in">("loading");
  const [demo, setDemo] = useState(false);
  const [route, go] = useRoute();
  const lastList = useRef<Route>(route.name === "list" ? route : { name: "list", mailbox: "inbox" });
  if (route.name === "list") lastList.current = route;
  const listRoute = lastList.current as Extract<Route, { name: "list" }>;

  const [threads, setThreads] = useState<ThreadSummary[]>([]);
  const [loading, setLoading] = useState(true);
  const [selected, setSelected] = useState(0);
  const [thread, setThread] = useState<ThreadDetail | null>(null);
  const [labels, setLabels] = useState<Label[]>([]);
  const [sections, setSections] = useState<Section[]>([]);
  const [slide, setSlide] = useState<"" | "slide-from-right" | "slide-from-left">("");
  const [drafts, setDrafts] = useState<Draft[]>([]);
  const [agentActions, setAgentActions] = useState<ActionRecord[]>([]);
  const [reviewIndex, setReviewIndex] = useState(0);
  const [overlay, setOverlay] = useState<Overlay>(null);
  const [composer, setComposer] = useState<ComposerState | null>(null);
  const [sending, setSending] = useState(false);
  const [toast, setToast] = useState<{ text: string; actionId?: number } | null>(null);
  const [searchText, setSearchText] = useState(listRoute.q ?? "");
  const searchRef = useRef<HTMLInputElement>(null);
  // The phone tab bar shrinks while you scroll down and grows back when you scroll up.
  const [compact, setCompact] = useState(false);
  const lastScroll = useRef(0);
  const onScrollCapture = (e: React.UIEvent) => {
    const el = e.target as HTMLElement;
    const y = el.scrollTop;
    if (y > lastScroll.current + 8 && y > 60) setCompact(true);
    else if (y < lastScroll.current - 8 || y < 20) setCompact(false);
    lastScroll.current = y;
  };
  useEffect(() => {
    setCompact(false);
    lastScroll.current = 0;
  }, [route.name, listRoute.mailbox]);
  const lastUndo = useRef<number | null>(null);
  const closeToast = useCallback(() => setToast(null), []);

  const fail = useCallback((err: unknown) => {
    if (err instanceof ApiError && err.status === 401) setAuth("out");
    setToast({ text: err instanceof Error ? err.message : "Something went wrong." });
  }, []);

  // ----- loading -----

  const loadMe = useCallback(async () => {
    try {
      setMe(await api.me());
      setAuth("in");
    } catch (err) {
      if (err instanceof ApiError && err.status === 401) {
        setAuth("out");
        setDemo((await api.info().catch(() => ({ demo: false }))).demo);
      } else fail(err);
    }
  }, [fail]);

  const loadList = useCallback(
    async (keepId?: string) => {
      try {
        const [list, secs] = await Promise.all([api.threads(listRoute.mailbox, listRoute.q), api.sections()]);
        setThreads(list);
        setSections(secs);
        if (keepId) {
          const i = list.findIndex((t) => t.id === keepId);
          if (i >= 0) setSelected(i);
        }
      } catch (err) {
        fail(err);
      } finally {
        setLoading(false);
      }
    },
    [listRoute.mailbox, listRoute.q, fail],
  );

  const loadReview = useCallback(async () => {
    try {
      const [d, a] = await Promise.all([api.drafts(), api.actions("agent")]);
      setDrafts(d);
      setAgentActions(a);
    } catch (err) {
      fail(err);
    }
  }, [fail]);

  const sync = useCallback(async () => {
    try {
      await api.sync();
    } catch (err) {
      fail(err);
    }
    await Promise.all([loadMe(), loadList(threads[selected]?.id)]);
  }, [fail, loadMe, loadList, threads, selected]);

  useEffect(() => {
    void loadMe();
  }, [loadMe]);

  useEffect(() => {
    if (auth !== "in") return;
    api.labels().then(setLabels).catch(fail);
    api.sync().then(() => loadList()).catch(() => undefined);
  }, [auth]); // eslint-disable-line react-hooks/exhaustive-deps

  useEffect(() => {
    if (auth !== "in") return;
    setLoading(true);
    setSelected(0);
    void loadList();
  }, [auth, listRoute.mailbox, listRoute.q]); // eslint-disable-line react-hooks/exhaustive-deps

  useEffect(() => {
    if (auth === "in" && route.name === "review") void loadReview();
  }, [auth, route.name, loadReview]);

  useEffect(() => {
    if (auth !== "in" || route.name !== "thread") return;
    let cancelled = false;
    api
      .thread(route.id)
      .then(async (t) => {
        if (cancelled) return;
        setThread(t);
        if (t.unread) {
          await api.act(t.id, { action: "read" });
          setThreads((list) => list.map((x) => (x.id === t.id ? { ...x, unread: false } : x)));
        }
      })
      .catch(fail);
    return () => {
      cancelled = true;
    };
  }, [auth, route, fail]);

  // Refresh while the app is open and visible.
  useEffect(() => {
    if (auth !== "in") return;
    const tick = () => {
      if (document.visibilityState === "visible") void loadList(threadsRef.current[selectedRef.current]?.id);
    };
    const t = window.setInterval(tick, 30_000);
    const s = window.setInterval(() => document.visibilityState === "visible" && void api.sync().catch(() => undefined), 120_000);
    document.addEventListener("visibilitychange", tick);
    return () => {
      window.clearInterval(t);
      window.clearInterval(s);
      document.removeEventListener("visibilitychange", tick);
    };
  }, [auth, loadList]);

  const threadsRef = useRef(threads);
  threadsRef.current = threads;
  const selectedRef = useRef(selected);
  selectedRef.current = selected;

  const labelName = useCallback(
    (id: string) => {
      const l = labels.find((x) => x.id === id);
      return l && l.type === "user" && !l.name.startsWith("Tern/") ? l.name : null;
    },
    [labels],
  );

  // ----- actions -----

  const current: ThreadSummary | null = route.name === "thread" ? (thread ?? null) : (threads[selected] ?? null);

  const openThread = useCallback((t: { id: string }) => go({ name: "thread", id: t.id }), [go]);

  const backToList = useCallback(() => {
    setThread(null);
    go(listRoute);
  }, [go, listRoute]);

  /** After a thread leaves the list, open the next one, or go back if none is left. */
  const advance = useCallback(
    (removedId: string) => {
      const list = threadsRef.current;
      const i = list.findIndex((t) => t.id === removedId);
      const rest = list.filter((t) => t.id !== removedId);
      setThreads(rest);
      const nextIndex = Math.min(Math.max(i, 0), rest.length - 1);
      setSelected(Math.max(nextIndex, 0));
      if (route.name === "thread") {
        const next = rest[nextIndex];
        if (next && i >= 0) go({ name: "thread", id: next.id }, true);
        else backToList();
      }
    },
    [route.name, go, backToList],
  );

  const act = useCallback(
    async (t: ThreadSummary | null, action: ThreadAction, text: string) => {
      if (!t) return;
      try {
        const res = await api.act(t.id, action);
        if (res.actionId) {
          lastUndo.current = res.actionId;
          setToast({ text, actionId: res.actionId });
        }
        api.sections().then(setSections).catch(() => undefined);
        const updated = res.thread;
        if (updated && route.name === "thread" && thread?.id === t.id) setThread({ ...thread, ...updated });
        if (updated && !belongs(updated, listRoute)) advance(t.id);
        else if (updated) setThreads((list) => list.map((x) => (x.id === t.id ? updated : x)));
      } catch (err) {
        fail(err);
      }
    },
    [route.name, thread, listRoute, advance, fail],
  );

  const undo = useCallback(
    async (actionId?: number | null) => {
      const id = actionId ?? lastUndo.current;
      if (!id) return;
      try {
        await api.undo(id);
        lastUndo.current = null;
        setToast({ text: "Undone" });
        await loadList(current?.id);
        if (route.name === "review") await loadReview();
        if (route.name === "thread") setThread(await api.thread(route.id));
      } catch (err) {
        fail(err);
      }
    },
    [loadList, loadReview, current, route, fail],
  );

  const archiveOrInbox = useCallback(
    (t: ThreadSummary | null) => {
      if (!t) return;
      if (t.inInbox) void act(t, { action: "archive" }, "Done");
      else if (t.snoozedUntil) void act(t, { action: "unsnooze" }, "Back in the inbox");
      else void act(t, { action: "unarchive" }, "Moved to the inbox");
    },
    [act],
  );

  const toggleStar = useCallback((t: ThreadSummary | null) => t && void act(t, { action: t.starred ? "unstar" : "star" }, t.starred ? "Unstarred" : "Starred"), [act]);

  const startReply = useCallback(
    async (all: boolean) => {
      const t = route.name === "thread" ? thread : null;
      if (!t) return;
      try {
        const r = await api.replyTo(t.id, all);
        setComposer({ title: all ? "Reply all" : "Reply", threadId: t.id, replyAll: all, initial: { to: r.to, cc: r.cc, subject: r.subject, body: "" } });
      } catch (err) {
        fail(err);
      }
    },
    [route.name, thread, fail],
  );

  const compose = useCallback(() => setComposer({ title: "New email", threadId: null, replyAll: false, initial: { to: "", cc: "", subject: "", body: "" } }), []);

  const submitComposer = useCallback(
    async (v: ComposerValue, send: boolean) => {
      if (!composer) return;
      setSending(true);
      try {
        const draft = await api.createDraft({ threadId: composer.threadId, ...v });
        if (send) {
          await api.sendDraft(draft.id);
          setToast({ text: "Sent" });
        } else setToast({ text: "Saved to review" });
        setComposer(null);
        if (composer.threadId && route.name === "thread") setThread(await api.thread(composer.threadId));
        void loadMe();
      } catch (err) {
        fail(err);
      } finally {
        setSending(false);
      }
    },
    [composer, route.name, loadMe, fail],
  );

  const sendDraft = useCallback(
    async (d: Draft, body: string) => {
      try {
        if (body !== d.body) await api.updateDraft(d.id, { body });
        await api.sendDraft(d.id);
        setToast({ text: `Sent to ${d.to.split(",")[0]}` });
        await Promise.all([loadReview(), loadMe()]);
      } catch (err) {
        fail(err);
      }
    },
    [loadReview, loadMe, fail],
  );

  const discardDraft = useCallback(
    async (d: Draft) => {
      try {
        await api.discardDraft(d.id);
        setToast({ text: "Draft discarded" });
        await Promise.all([loadReview(), loadMe()]);
      } catch (err) {
        fail(err);
      }
    },
    [loadReview, loadMe, fail],
  );

  const swipeActionsFor = useCallback(
    (t: ThreadSummary): SwipeActions => ({
      rightShort: {
        label: t.inInbox ? "Done" : "Inbox",
        color: "var(--done)",
        icon: t.inInbox ? <Icon.Check /> : <Icon.Inbox />,
        run: () => archiveOrInbox(t),
      },
      rightLong: { label: t.starred ? "Unstar" : "Star", color: "var(--mark)", icon: <Icon.Star filled />, run: () => toggleStar(t) },
      leftShort: {
        label: "Snooze",
        color: "var(--later)",
        icon: <Icon.Clock />,
        stays: true,
        run: () => {
          setSelected(threadsRef.current.findIndex((x) => x.id === t.id));
          setOverlay("snooze");
        },
      },
      leftLong: {
        label: "Label",
        color: "var(--sort)",
        icon: <Icon.Tag />,
        stays: true,
        run: () => {
          setSelected(threadsRef.current.findIndex((x) => x.id === t.id));
          setOverlay("label");
        },
      },
    }),
    [archiveOrInbox, toggleStar],
  );

  const commands: Command[] = useMemo(() => {
    const list: Command[] = [
      ...MAILBOXES.map((m) => ({ id: `go-${m.id}`, label: `Go to ${m.label}`, keys: `g ${m.key}`, run: () => go({ name: "list", mailbox: m.id }) })),
      { id: "go-review", label: "Go to review queue", keys: "g r", run: () => go({ name: "review" }) },
      { id: "compose", label: "Compose a new email", keys: "c", run: compose },
      { id: "search", label: "Search", keys: "/", run: () => searchRef.current?.focus() },
      { id: "sync", label: "Sync now", run: () => void sync() },
      { id: "settings", label: "Settings and agent token", run: () => go({ name: "settings" }) },
      { id: "help", label: "Keyboard shortcuts", keys: "?", run: () => setOverlay("help") },
    ];
    if (current) {
      list.unshift(
        { id: "done", label: current.inInbox ? "Mark done (archive)" : "Move to inbox", keys: "e", run: () => archiveOrInbox(current) },
        { id: "snooze", label: "Snooze", keys: "h", run: () => setOverlay("snooze") },
        { id: "label", label: "Label", keys: "l", run: () => setOverlay("label") },
        { id: "star", label: current.starred ? "Unstar" : "Star", keys: "s", run: () => toggleStar(current) },
        {
          id: "unread",
          label: current.unread ? "Mark read" : "Mark unread",
          keys: current.unread ? "⇧I" : "⇧U",
          run: () => void act(current, { action: current.unread ? "read" : "unread" }, current.unread ? "Marked read" : "Marked unread"),
        },
      );
    }
    return list;
  }, [current, go, compose, sync, archiveOrInbox, toggleStar, act]);

  /** Moves to the next or previous section, sliding the list in from that side. */
  const goSection = useCallback(
    (id: Mailbox, dir: 1 | -1) => {
      setSlide(dir > 0 ? "slide-from-right" : "slide-from-left");
      go({ name: "list", mailbox: id }, true);
    },
    [go],
  );
  const switchSection = (dir: 1 | -1) => {
    const i = sections.findIndex((x) => x.id === listRoute.mailbox);
    const next = sections[(i < 0 ? 0 : i) + dir];
    if (next) goSection(next.id, dir);
  };

  // ----- keyboard -----

  const gPending = useRef(false);
  const keyHandler = useRef<(e: KeyboardEvent) => void>(() => undefined);
  keyHandler.current = (e: KeyboardEvent) => {
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "k") {
      e.preventDefault();
      setOverlay((o) => (o === "palette" ? null : "palette"));
      return;
    }
    if (composer) return;
    if (e.key === "Escape") {
      if (overlay) setOverlay(null);
      else if (document.activeElement === searchRef.current) searchRef.current?.blur();
      else if (route.name === "thread") backToList();
      return;
    }
    if (overlay || isTyping(e) || e.metaKey || e.ctrlKey || e.altKey) return;

    if (gPending.current) {
      gPending.current = false;
      const box = MAILBOXES.find((m) => m.key === e.key);
      if (box) go({ name: "list", mailbox: box.id });
      else if (e.key === "r") go({ name: "review" });
      e.preventDefault();
      return;
    }

    const inList = route.name === "list";
    const inThread = route.name === "thread";
    const move = (delta: number) => {
      if (inList) setSelected((s) => Math.min(Math.max(s + delta, 0), threads.length - 1));
      else if (inThread) {
        const i = threads.findIndex((t) => t.id === route.id);
        const next = threads[i + delta];
        if (next) go({ name: "thread", id: next.id }, true);
      } else if (route.name === "review") setReviewIndex((s) => Math.min(Math.max(s + delta, 0), drafts.length - 1));
    };

    switch (e.key) {
      case "j":
      case "ArrowDown":
        move(1);
        break;
      case "k":
      case "ArrowUp":
        move(-1);
        break;
      case "Enter":
      case "o":
        if (inList && threads[selected]) openThread(threads[selected]);
        break;
      case "u":
        if (inThread) backToList();
        break;
      case "e":
      case "y":
        archiveOrInbox(current);
        break;
      case "s":
        toggleStar(current);
        break;
      case "h":
        if (current) setOverlay("snooze");
        break;
      case "l":
        if (current) setOverlay("label");
        break;
      case "r":
        if (inThread) void startReply(false);
        break;
      case "a":
        if (inThread) void startReply(true);
        break;
      case "c":
        compose();
        break;
      case "U":
        if (current) void act(current, { action: "unread" }, "Marked unread");
        break;
      case "I":
        if (current) void act(current, { action: "read" }, "Marked read");
        break;
      case "z":
        void undo();
        break;
      case "/":
        searchRef.current?.focus();
        break;
      case "?":
        setOverlay("help");
        break;
      case "Tab":
        if (!inList || listRoute.q !== undefined) return;
        switchSection(e.shiftKey ? -1 : 1);
        break;
      case "g":
        gPending.current = true;
        window.setTimeout(() => (gPending.current = false), 1200);
        break;
      default:
        return;
    }
    e.preventDefault();
  };
  useEffect(() => {
    const on = (e: KeyboardEvent) => keyHandler.current(e);
    window.addEventListener("keydown", on);
    return () => window.removeEventListener("keydown", on);
  }, []);

  // ----- render -----

  if (auth === "loading") return <div className="flex h-full items-center justify-center text-muted">Loading…</div>;
  if (auth === "out") return <SignIn demo={demo} />;

  const title =
    route.name === "review"
      ? "Review"
      : route.name === "settings"
        ? "Settings"
        : listRoute.q !== undefined
          ? `Search: ${listRoute.q}`
          : (MAILBOXES.find((m) => m.id === listRoute.mailbox)?.label ?? sections.find((x) => x.id === listRoute.mailbox)?.name ?? "Inbox");
  const pending = me?.pendingDrafts ?? 0;

  const navItem = (active: boolean) =>
    `flex w-full items-center gap-3 rounded-full px-3 py-1.5 text-sm ${active ? "glass-lens font-medium text-accent" : "text-muted hover:text-ink"}`;

  return (
    <div className="flex h-full">
      {/* Desktop sidebar */}
      <aside className="glass m-2 mr-0 hidden w-60 shrink-0 flex-col gap-1 rounded-[28px] px-3 py-4 md:flex">
        <div className="mb-4 flex items-center gap-2 px-2">
          <Mark /> <span className="font-semibold">Tern</span>
          {me?.demo && <span className="ml-auto rounded bg-accent-soft px-1.5 text-[11px] text-accent">demo</span>}
        </div>
        <button className="glass-press mb-3 flex items-center gap-2 rounded-full bg-accent px-4 py-2 text-sm font-medium text-white shadow-[inset_0_1px_0_rgba(255,255,255,0.35)]" onClick={compose}>
          <Icon.Pen /> Compose <kbd className="ml-auto border-white/30 bg-transparent text-white/80">c</kbd>
        </button>
        <button className={navItem(route.name === "review")} onClick={() => go({ name: "review" })}>
          <Icon.Review /> Review
          {pending > 0 && <span className="ml-auto rounded-full bg-accent px-1.5 text-[11px] text-white">{pending}</span>}
        </button>
        {MAILBOXES.map((m) => (
          <button
            key={m.id}
            className={navItem(route.name !== "review" && route.name !== "settings" && listRoute.q === undefined && listRoute.mailbox === m.id)}
            onClick={() => go({ name: "list", mailbox: m.id })}
          >
            {m.id === "inbox" ? <Icon.Inbox /> : m.id === "starred" ? <Icon.Star /> : m.id === "snoozed" ? <Icon.Clock /> : m.id === "sent" ? <Icon.Send /> : <Icon.Mail />}
            {m.label}
          </button>
        ))}
        {sections.some((x) => x.id.startsWith("label:")) && <div className="mt-3 px-3 text-[11px] font-semibold tracking-wide text-faint uppercase">Labels</div>}
        {sections
          .filter((x) => x.id.startsWith("label:"))
          .map((x) => (
            <button
              key={x.id}
              className={navItem(route.name === "list" && listRoute.q === undefined && listRoute.mailbox === x.id)}
              onClick={() => go({ name: "list", mailbox: x.id })}
            >
              <Icon.Tag /> {x.name}
              <span className="ml-auto text-[11px] text-faint">{x.count}</span>
            </button>
          ))}
        <div className="flex-1" />
        <button className={navItem(route.name === "settings")} onClick={() => go({ name: "settings" })}>
          <Icon.Gear /> Settings
        </button>
        <button className="px-3 py-1 text-left text-xs text-faint" onClick={() => setOverlay("help")}>
          Press <kbd>?</kbd> for shortcuts, <kbd>⌘K</kbd> for commands
        </button>
      </aside>

      <main
        className="relative flex min-w-0 flex-1 flex-col overflow-hidden"
        data-chrome={route.name === "thread" ? "none" : route.name === "list" && listRoute.q === undefined && sections.length > 1 ? "list" : "tabs"}
        onScrollCapture={onScrollCapture}
      >
        {route.name !== "thread" && (
          <>
            <div className="scroll-edge-top pointer-events-none absolute inset-x-0 top-0 z-10 h-[calc(env(safe-area-inset-top)+76px)]" />
          <header className="pt-safe absolute inset-x-0 top-0 z-20 flex items-center gap-2.5 px-4 py-2.5 md:px-5">
            <span className="md:hidden">
              <Mark size={26} />
            </span>
            <h1 className="truncate text-[22px] font-bold tracking-tight md:text-lg">{title}</h1>
            <div className="flex-1" />
            {route.name === "list" && (
              <form
                className="glass flex h-10 items-center gap-2 rounded-full px-3.5 text-sm text-muted focus-within:ring-2 focus-within:ring-accent/40"
                onSubmit={(e) => {
                  e.preventDefault();
                  const q = searchText.trim();
                  go(q ? { name: "list", mailbox: "all", q } : { name: "list", mailbox: "inbox" });
                  searchRef.current?.blur();
                }}
              >
                <Icon.Search />
                <input
                  ref={searchRef}
                  value={searchText}
                  onChange={(e) => setSearchText(e.target.value)}
                  placeholder="Search"
                  className="w-24 bg-transparent text-ink outline-none placeholder:text-faint focus:w-48 md:w-48"
                />
                <kbd className="hidden md:inline">/</kbd>
              </form>
            )}
            <button className="glass glass-press flex h-10 w-10 items-center justify-center rounded-full text-ink md:hidden" onClick={compose} aria-label="Compose">
              <Icon.Pen />
            </button>
          </header>
          </>
        )}

        {route.name === "list" && (
          <div key={listRoute.mailbox + (listRoute.q ?? "")} className={`flex min-h-0 flex-1 flex-col ${slide}`} onAnimationEnd={() => setSlide("")}>
          <ThreadList
            threads={threads}
            selected={selected}
            loading={loading}
            emptyText={listRoute.q !== undefined ? "No threads match." : (MAILBOXES.find((m) => m.id === listRoute.mailbox)?.empty ?? "Nothing here.")}
            onOpen={openThread}
            onSelect={(i) => window.matchMedia("(pointer: fine)").matches && setSelected(i)}
            swipeActionsFor={swipeActionsFor}
            labelName={labelName}
          />
          </div>
        )}
        {route.name === "thread" &&
          (thread && thread.id === route.id ? (
            <ThreadView
              thread={thread}
              onBack={backToList}
              onArchive={() => archiveOrInbox(thread)}
              onReply={(all) => void startReply(all)}
              onSnooze={() => setOverlay("snooze")}
              onStar={() => toggleStar(thread)}
              onLabel={() => setOverlay("label")}
              labelName={labelName}
            />
          ) : (
            <div className="flex flex-1 items-center justify-center text-muted">Loading…</div>
          ))}
        {route.name === "review" && (
          <Review
            drafts={drafts}
            actions={agentActions}
            activeIndex={reviewIndex}
            onSend={(d, body) => void sendDraft(d, body)}
            onDiscard={(d) => void discardDraft(d)}
            onSave={async (d, body) => {
              await api.updateDraft(d.id, { body }).catch(fail);
              await loadReview();
              setToast({ text: "Saved" });
            }}
            onUndo={(a) => void undo(a.id)}
            onOpenThread={(id) => go({ name: "thread", id })}
          />
        )}
        {route.name === "settings" && me && (
          <Settings
            me={me}
            onSync={() => void sync().then(() => setToast({ text: "Synced" }))}
            onSignOut={async () => {
              await api.logout().catch(() => undefined);
              setAuth("out");
            }}
          />
        )}

        {/* Phone: the section bar you swipe and the tab bar, floating over the list */}
        {route.name !== "thread" && (
          <div className="bottom-chrome pointer-events-none absolute inset-x-0 bottom-0 z-20 flex flex-col gap-2 md:hidden" data-compact={compact ? "true" : "false"}>
            {route.name === "list" && listRoute.q === undefined && sections.length > 1 && (
              <div className="pointer-events-auto">
                <SectionBar sections={sections} active={listRoute.mailbox} onPick={goSection} />
              </div>
            )}
            <TabBar
              tabs={[
                { label: "Mail", icon: <Icon.Inbox />, active: route.name === "list" && listRoute.q === undefined, to: { name: "list", mailbox: listRoute.q === undefined ? listRoute.mailbox : "inbox" } as Route },
                { label: "Review", icon: <Icon.Review />, active: route.name === "review", to: { name: "review" } as Route, badge: pending },
                { label: "Search", icon: <Icon.Search />, active: route.name === "list" && listRoute.q !== undefined, to: null },
                { label: "Settings", icon: <Icon.Gear />, active: route.name === "settings", to: { name: "settings" } as Route },
              ]}
              onTab={(to) => {
                if (to) return go(to);
                if (route.name !== "list") go(listRoute);
                window.setTimeout(() => searchRef.current?.focus(), 0);
              }}
            />
          </div>
        )}
      </main>

      {overlay === "snooze" && current && (
        <SnoozePicker
          onClose={() => setOverlay(null)}
          onPick={(at) => {
            setOverlay(null);
            void act(current, { action: "snooze", until: at }, `Snoozed until ${new Date(at).toLocaleString([], { weekday: "short", hour: "numeric", minute: "2-digit" })}`);
          }}
        />
      )}
      {overlay === "label" && current && (
        <LabelPicker
          labels={labels}
          current={current.labels}
          onClose={() => setOverlay(null)}
          onToggle={async (name, on) => {
            setOverlay(null);
            await act(current, on ? { action: "label", add: [name] } : { action: "label", remove: [name] }, on ? `Labeled ${name}` : `Removed ${name}`);
            api.labels().then(setLabels).catch(() => undefined);
          }}
        />
      )}
      {overlay === "palette" && <CommandPalette commands={commands} onClose={() => setOverlay(null)} />}
      {overlay === "help" && <HelpSheet onClose={() => setOverlay(null)} />}
      {composer && (
        <Composer
          title={composer.title}
          initial={composer.initial}
          busy={sending}
          showSubject={!composer.threadId}
          onClose={() => setComposer(null)}
          onSend={(v) => void submitComposer(v, true)}
          onSave={(v) => void submitComposer(v, false)}
        />
      )}
      {toast && (
        <Toast
          text={toast.text}
          onUndo={toast.actionId ? () => void undo(toast.actionId) : undefined}
          onClose={closeToast}
        />
      )}
    </div>
  );
}


/**
 * The phone tab bar: one floating glass capsule. A lens sits behind the chosen tab and
 * glides to the next one, and the labels fold away while you scroll down.
 */
function TabBar({
  tabs,
  onTab,
}: {
  tabs: { label: string; icon: React.ReactNode; active: boolean; to: Route | null; badge?: number }[];
  onTab: (to: Route | null) => void;
}) {
  const active = Math.max(
    tabs.findIndex((t) => t.active),
    0,
  );
  return (
    <nav className="tab-bar glass pointer-events-auto relative mx-4 flex rounded-full p-1" aria-label="Tabs">
      <span
        aria-hidden
        className="glass-lens absolute top-1 bottom-1 left-1 rounded-full"
        style={{ width: `calc((100% - 0.5rem) / ${tabs.length})`, transform: `translateX(${active * 100}%)` }}
      />
      {tabs.map((tab) => (
        <button
          key={tab.label}
          className={`glass-press relative z-10 flex flex-1 flex-col items-center justify-center gap-0.5 rounded-full py-2 text-[11px] font-medium ${tab.active ? "text-accent" : "text-ink/70"}`}
          onClick={() => onTab(tab.to)}
        >
          {tab.icon}
          <span className="tab-label">{tab.label}</span>
          {tab.badge ? <span className="absolute top-1 right-[24%] rounded-full bg-accent px-1.5 text-[10px] leading-4 text-white">{tab.badge}</span> : null}
        </button>
      ))}
    </nav>
  );
}

import { useRef, type ReactNode } from "react";

export interface SwipeAction {
  label: string;
  color: string;
  icon: ReactNode;
  run: () => void;
  /** True when the action opens a picker, so the row springs back instead of flying off. */
  stays?: boolean;
}

export interface SwipeActions {
  rightShort: SwipeAction;
  rightLong: SwipeAction;
  leftShort: SwipeAction;
  leftLong: SwipeAction;
}

const SHORT_RATIO = 0.28; // share of the row width that arms the short action
const SHORT_MIN = 72; // but never less than this many pixels
const LONG_RATIO = 0.62; // share of the row width that arms the long action
const LOCK = 10; // px of movement before deciding between a swipe and a scroll
const FLING = 0.55; // px per ms: a quick flick fires the short action early
const EDGE = 18; // px from the left edge, where Safari's own back gesture lives

type Armed = "none" | "short" | "long";

/**
 * A list row you drag sideways. The row follows your finger directly, with no re-render
 * per frame. The colored strip behind it shows which action letting go will fire, and a
 * quick flick counts as a short swipe.
 */
export function SwipeRow({ actions, children, onTap }: { actions: SwipeActions; children: ReactNode; onTap: () => void }) {
  const wrap = useRef<HTMLDivElement>(null);
  const row = useRef<HTMLDivElement>(null);
  const strip = useRef<HTMLDivElement>(null);
  const iconBox = useRef<HTMLSpanElement>(null);
  const labelBox = useRef<HTMLSpanElement>(null);
  const g = useRef({
    id: -1,
    x0: 0,
    y0: 0,
    dx: 0,
    width: 360,
    mode: "idle" as "idle" | "undecided" | "swipe" | "scroll",
    armed: "none" as Armed,
    lastX: 0,
    lastT: 0,
    v: 0,
  });

  const actionFor = (side: number, armed: Armed): SwipeAction =>
    side > 0 ? (armed === "long" ? actions.rightLong : actions.rightShort) : armed === "long" ? actions.leftLong : actions.leftShort;

  function paint() {
    const s = g.current;
    const side = Math.sign(s.dx);
    const abs = Math.abs(s.dx);
    const short = Math.max(s.width * SHORT_RATIO, SHORT_MIN);
    const armed: Armed = abs >= s.width * LONG_RATIO ? "long" : abs >= short ? "short" : "none";
    if (armed !== s.armed && armed !== "none") navigator.vibrate?.(8);
    s.armed = armed;
    // Past most of the width the row moves slower, so it feels held back rather than loose.
    const limit = s.width * 0.85;
    const shown = abs > limit ? side * (limit + (abs - limit) * 0.3) : s.dx;
    if (row.current) row.current.style.transform = `translate3d(${shown}px,0,0)`;
    const a = actionFor(side || 1, armed === "long" ? "long" : "short");
    if (strip.current) {
      strip.current.style.background = a.color;
      strip.current.style.justifyContent = side >= 0 ? "flex-start" : "flex-end";
      strip.current.style.opacity = side === 0 ? "0" : "1";
    }
    const progress = Math.min(abs / short, 1);
    if (iconBox.current) {
      iconBox.current.style.transform = `scale(${0.6 + 0.4 * progress})`;
      iconBox.current.style.opacity = String(0.35 + 0.65 * progress);
    }
    if (labelBox.current) {
      labelBox.current.textContent = a.label;
      labelBox.current.style.opacity = armed === "none" ? "0" : "1";
    }
    if (wrap.current) wrap.current.dataset.action = `${side >= 0 ? "right" : "left"}-${armed === "long" ? "long" : "short"}`;
  }

  function animateTo(x: number, done?: () => void) {
    const el = row.current;
    if (!el) return done?.();
    el.style.transition = "transform 200ms cubic-bezier(.2,.8,.2,1)";
    el.style.transform = `translate3d(${x}px,0,0)`;
    window.setTimeout(() => {
      el.style.transition = "";
      done?.();
    }, 210);
  }

  function reset() {
    g.current.dx = 0;
    g.current.armed = "none";
    animateTo(0, () => {
      if (strip.current) strip.current.style.opacity = "0";
    });
  }

  function onPointerDown(e: React.PointerEvent) {
    if (e.pointerType === "mouse" && e.button !== 0) return;
    if (e.pointerType === "touch" && e.clientX < EDGE) return;
    const s = g.current;
    s.id = e.pointerId;
    s.x0 = s.lastX = e.clientX;
    s.y0 = e.clientY;
    s.lastT = e.timeStamp;
    s.dx = 0;
    s.v = 0;
    s.width = wrap.current?.offsetWidth || 360;
    s.mode = "undecided";
    if (row.current) row.current.style.transition = "";
  }

  function onPointerMove(e: React.PointerEvent) {
    const s = g.current;
    if (s.id !== e.pointerId || s.mode === "idle" || s.mode === "scroll") return;
    const mx = e.clientX - s.x0;
    const my = e.clientY - s.y0;
    if (s.mode === "undecided") {
      if (Math.abs(mx) < LOCK && Math.abs(my) < LOCK) return;
      // Mostly vertical means the person is scrolling the list.
      s.mode = Math.abs(mx) > Math.abs(my) * 1.3 ? "swipe" : "scroll";
      if (s.mode !== "swipe") return;
      // Capture on the element that has the handlers, so later moves and the release reach it.
      try { (e.currentTarget as Element).setPointerCapture?.(e.pointerId); } catch { /* pointer already gone */ }
    }
    const dt = Math.max(e.timeStamp - s.lastT, 1);
    s.v = (e.clientX - s.lastX) / dt;
    s.lastX = e.clientX;
    s.lastT = e.timeStamp;
    s.dx = mx;
    paint();
  }

  function onPointerUp(e: React.PointerEvent) {
    const s = g.current;
    if (s.id !== e.pointerId) return;
    const mode = s.mode;
    s.mode = "idle";
    s.id = -1;
    if (mode === "undecided" && e.type === "pointerup") return onTap();
    if (mode !== "swipe") return;
    let armed = s.armed;
    if (armed === "none" && Math.abs(s.dx) > 36 && Math.sign(s.v) === Math.sign(s.dx) && Math.abs(s.v) > FLING) armed = "short";
    if (armed === "none" || e.type === "pointercancel") return reset();
    const action = actionFor(Math.sign(s.dx), armed);
    if (action.stays) {
      reset();
      action.run();
    } else {
      animateTo(Math.sign(s.dx) * s.width * 1.05, action.run);
    }
  }

  return (
    <div ref={wrap} className="swipe-wrap relative overflow-hidden" data-action="right-short">
      <div ref={strip} className="absolute inset-0 flex items-center gap-2 px-6 text-sm font-semibold text-white" style={{ opacity: 0 }} aria-hidden>
        <span ref={iconBox} className="flex items-center">
          <span className="swipe-icon" data-for="right-short">{actions.rightShort.icon}</span>
          <span className="swipe-icon" data-for="right-long">{actions.rightLong.icon}</span>
          <span className="swipe-icon" data-for="left-short">{actions.leftShort.icon}</span>
          <span className="swipe-icon" data-for="left-long">{actions.leftLong.icon}</span>
        </span>
        <span ref={labelBox} className="transition-opacity" />
      </div>
      <div
        ref={row}
        className="swipe-row relative bg-panel"
        onPointerDown={onPointerDown}
        onPointerMove={onPointerMove}
        onPointerUp={onPointerUp}
        onPointerCancel={onPointerUp}
      >
        {children}
      </div>
    </div>
  );
}

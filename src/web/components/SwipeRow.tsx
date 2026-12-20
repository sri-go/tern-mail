import { useRef, useState, type ReactNode } from "react";

export interface SwipeAction {
  label: string;
  color: string;
  icon: ReactNode;
  run: () => void;
}

export interface SwipeActions {
  rightShort: SwipeAction;
  rightLong: SwipeAction;
  leftShort: SwipeAction;
  leftLong: SwipeAction;
}

const SHORT = 72; // px to arm the short action
const LONG_RATIO = 0.55; // share of the row width to arm the long action
const SLOP = 8; // px of movement before deciding between a swipe and a scroll

/**
 * A list row you can drag sideways. A short drag arms one action and a long drag arms
 * another, with the color and label showing which one will fire when you let go.
 */
export function SwipeRow({ actions, children, onTap }: { actions: SwipeActions; children: ReactNode; onTap: () => void }) {
  const ref = useRef<HTMLDivElement>(null);
  const start = useRef<{ x: number; y: number; id: number; width: number } | null>(null);
  const mode = useRef<"undecided" | "swipe" | "scroll">("undecided");
  const [dx, setDx] = useState(0);
  const [leaving, setLeaving] = useState<"left" | "right" | null>(null);
  const [animating, setAnimating] = useState(false);

  const width = start.current?.width ?? ref.current?.offsetWidth ?? 360;
  const armed: SwipeAction | null =
    dx > 0
      ? dx > width * LONG_RATIO
        ? actions.rightLong
        : dx > SHORT
          ? actions.rightShort
          : null
      : dx < 0
        ? -dx > width * LONG_RATIO
          ? actions.leftLong
          : -dx > SHORT
            ? actions.leftShort
            : null
        : null;
  const hint = dx > 0 ? (armed ?? actions.rightShort) : dx < 0 ? (armed ?? actions.leftShort) : null;

  function onPointerDown(e: React.PointerEvent) {
    if (e.pointerType === "mouse" && e.button !== 0) return;
    start.current = { x: e.clientX, y: e.clientY, id: e.pointerId, width: ref.current?.offsetWidth ?? 360 };
    mode.current = "undecided";
    setAnimating(false);
  }

  function onPointerMove(e: React.PointerEvent) {
    const s = start.current;
    if (!s || s.id !== e.pointerId) return;
    const mx = e.clientX - s.x;
    const my = e.clientY - s.y;
    if (mode.current === "undecided") {
      if (Math.abs(mx) < SLOP && Math.abs(my) < SLOP) return;
      // Mostly vertical means the person is scrolling the list.
      mode.current = Math.abs(mx) > Math.abs(my) * 1.2 ? "swipe" : "scroll";
      if (mode.current === "swipe") ref.current?.setPointerCapture(e.pointerId);
    }
    if (mode.current === "swipe") setDx(mx);
  }

  function finish(e: React.PointerEvent) {
    const s = start.current;
    if (!s || s.id !== e.pointerId) return;
    start.current = null;
    if (mode.current !== "swipe") {
      if (mode.current === "undecided" && e.type !== "pointercancel") onTap();
      return;
    }
    setAnimating(true);
    if (armed) {
      const side = dx > 0 ? "right" : "left";
      setLeaving(side);
      setDx(side === "right" ? s.width : -s.width);
      window.setTimeout(() => {
        armed.run();
        setLeaving(null);
        setDx(0);
      }, 180);
    } else {
      setDx(0);
    }
  }

  return (
    <div className="relative overflow-hidden" ref={ref}>
      {hint && (
        <div
          className="absolute inset-0 flex items-center px-6 text-sm font-semibold text-white transition-colors"
          style={{ background: armed ? hint.color : "var(--line)", justifyContent: dx > 0 ? "flex-start" : "flex-end" }}
        >
          <span className="flex items-center gap-2" style={{ opacity: armed ? 1 : 0.7, color: armed ? "white" : "var(--muted)" }}>
            {hint.icon}
            {hint.label}
          </span>
        </div>
      )}
      <div
        className="swipe-row relative bg-panel"
        style={{
          transform: `translateX(${dx}px)`,
          transition: animating ? "transform 180ms ease-out" : "none",
          opacity: leaving ? 0.6 : 1,
        }}
        onPointerDown={onPointerDown}
        onPointerMove={onPointerMove}
        onPointerUp={finish}
        onPointerCancel={finish}
      >
        {children}
      </div>
    </div>
  );
}

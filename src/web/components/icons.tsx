// Small line icons drawn for Tern.
const base = { width: 18, height: 18, viewBox: "0 0 24 24", fill: "none", stroke: "currentColor", strokeWidth: 1.8, strokeLinecap: "round" as const, strokeLinejoin: "round" as const };

export const Icon = {
  Inbox: () => (
    <svg {...base}><path d="M3 13h5l1.5 3h5L16 13h5" /><path d="M5 5h14l2 8v6H3v-6z" /></svg>
  ),
  Check: () => (
    <svg {...base}><path d="M5 12.5l4.5 4.5L19 7.5" /></svg>
  ),
  Clock: () => (
    <svg {...base}><circle cx="12" cy="12" r="8.5" /><path d="M12 7.5V12l3 2" /></svg>
  ),
  Star: ({ filled = false }: { filled?: boolean }) => (
    <svg {...base} fill={filled ? "currentColor" : "none"}><path d="M12 4l2.4 5 5.4.6-4 3.7 1.1 5.4L12 16l-4.9 2.7 1.1-5.4-4-3.7 5.4-.6z" /></svg>
  ),
  Tag: () => (
    <svg {...base}><path d="M3.5 12.5V4.5h8l9 9-8 8z" /><circle cx="8" cy="9" r="1.3" /></svg>
  ),
  Review: () => (
    <svg {...base}><path d="M4 5h16v11H9l-5 4z" /><path d="M8 10h8M8 13h5" /></svg>
  ),
  Send: () => (
    <svg {...base}><path d="M4 12l16-8-6 16-2.5-6.5z" /></svg>
  ),
  Search: () => (
    <svg {...base}><circle cx="11" cy="11" r="6.5" /><path d="M16 16l4 4" /></svg>
  ),
  Gear: () => (
    <svg {...base}><circle cx="12" cy="12" r="3" /><path d="M12 3v2.5M12 18.5V21M3 12h2.5M18.5 12H21M5.6 5.6l1.8 1.8M16.6 16.6l1.8 1.8M5.6 18.4l1.8-1.8M16.6 7.4l1.8-1.8" /></svg>
  ),
  Archive: () => (
    <svg {...base}><path d="M4 7h16v3H4z" /><path d="M6 10v9h12v-9M10 14h4" /></svg>
  ),
  Back: () => (
    <svg {...base}><path d="M14.5 6l-6 6 6 6" /></svg>
  ),
  Reply: () => (
    <svg {...base}><path d="M10 7L5 12l5 5" /><path d="M5 12h9a5 5 0 015 5v1" /></svg>
  ),
  Pen: () => (
    <svg {...base}><path d="M4 20l4-1 11-11-3-3L5 16z" /></svg>
  ),
  Bolt: () => (
    <svg {...base}><path d="M13 3L5 13h6l-1 8 8-10h-6z" /></svg>
  ),
  Mail: () => (
    <svg {...base}><rect x="3.5" y="5.5" width="17" height="13" rx="1.5" /><path d="M4 7l8 6 8-6" /></svg>
  ),
  More: () => (
    <svg {...base}><circle cx="6" cy="12" r="1.2" /><circle cx="12" cy="12" r="1.2" /><circle cx="18" cy="12" r="1.2" /></svg>
  ),
};

/** Tern's mark: a tern's forked silhouette in one stroke. */
export function Mark({ size = 22 }: { size?: number }) {
  return (
    <svg width={size} height={size} viewBox="0 0 32 32" fill="none" aria-hidden>
      <rect width="32" height="32" rx="8" fill="var(--accent)" />
      <path d="M5 13c4.5-.5 8 1 11 4.5 2.5-3.5 6.5-5.5 11-5.5-3 1.5-5.5 4-7 8l-4-1.5-4 4 1-5.5C10.5 15.5 8 14 5 13z" fill="white" />
    </svg>
  );
}

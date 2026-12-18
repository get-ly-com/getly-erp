// Table bills and kitchen rules for steps 3-4 of the POS plan (migration 7102). Pure functions, no I/O.

export const RECALL_WINDOW_MS = 10 * 60 * 1000;
export const MAX_COURSE = 9;
export const MAX_SEAT = 20;

type Table = { id: string; name: string; status: string; area_id?: string; active?: boolean };
type Area = { id: string; name: string; tables: Table[] };
type OtherTab = { id: string; label: string; status: string };
type BillItem = { id: string; kitchen_status: string; course?: number; order_id?: string | null };

// Tables with nothing open on them: the only places a table bill can move to
export function moveTargets(areas: Area[]): { id: string; name: string }[] {
  return areas.flatMap((a) => a.tables)
    .filter((t) => t.status === 'free' && t.active !== false)
    .map((t) => ({ id: t.id, name: t.name }));
}

// Other open bills that this one can merge into or be merged from (takeaway, delivery and table bills)
export function mergeTargets(areas: Area[], otherTabs: OtherTab[], currentTabId: string): { id: string; label: string }[] {
  const onTables = areas.flatMap((a) => a.tables)
    .filter((t: Table & { tab_id?: string | null }) => t.tab_id && t.tab_id !== currentTabId && (t.status === 'open' || t.status === 'bill'))
    .map((t: Table & { tab_id?: string | null }) => ({ id: t.tab_id as string, label: t.name }));
  const others = otherTabs
    .filter((t) => t.id !== currentTabId && (t.status === 'open' || t.status === 'bill'))
    .map((t) => ({ id: t.id, label: t.label }));
  return [...onTables, ...others];
}

// Courses after the first that still wait in the kitchen queue, lowest first, for the "Fire course" buttons
export function heldCourses(items: BillItem[]): number[] {
  const held = items
    .filter((i) => i.kitchen_status === 'pending' && !i.order_id && (i.course ?? 1) > 1)
    .map((i) => i.course ?? 1);
  return [...new Set(held)].sort((a, b) => a - b);
}

// Dishes that will go to the kitchen on "Send to kitchen": course 1 only
export function sendableNow(items: BillItem[]): number {
  return items.filter((i) => i.kitchen_status === 'pending' && !i.order_id && (i.course ?? 1) <= 1).length;
}

export function courseOptions(): number[] {
  return Array.from({ length: MAX_COURSE }, (_, n) => n + 1);
}

export function seatOptions(): number[] {
  return Array.from({ length: MAX_SEAT }, (_, n) => n + 1);
}

// Ids of tickets that are new since the last look. Used to play the sound once per new order.
export function newItemIds(previous: Set<string>, tickets: { items?: { id: string; status: string }[] }[]): string[] {
  return tickets.flatMap((t) => (t.items || []))
    .filter((i) => i.status === 'new' && !previous.has(i.id))
    .map((i) => i.id);
}

// A kitchen step can be undone for 10 minutes after it was made
export function canRecall(statusAt: string | null | undefined, nowMs: number): boolean {
  if (!statusAt) return false;
  const at = new Date(statusAt).getTime();
  return Number.isFinite(at) && nowMs - at >= 0 && nowMs - at < RECALL_WINDOW_MS;
}

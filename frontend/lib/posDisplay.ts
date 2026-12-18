// Customer display (migration 7101): the till sends a snapshot of the sale to a paired screen.
// Pure helpers only. The live link lives in posDisplayLink.ts.

export type DisplayPhase = 'idle' | 'sale' | 'done';
export type DisplayLine = { name: string; quantity: number; total: number };
export type DisplaySnapshot = {
  seq: number;
  phase: DisplayPhase;
  currency: string;
  lines: DisplayLine[];
  subtotal: number;
  tax: number;
  total: number;
  change: number;
};
export type DisplayDraft = Omit<DisplaySnapshot, 'seq'>;

export const DISPLAY_CODE_PATTERN = /^[0-9]{6}$/;
export const DISPLAY_EVENT_SNAPSHOT = 'snapshot';
export const DISPLAY_EVENT_HELLO = 'hello';

export const isDisplayCode = (text: string): boolean => DISPLAY_CODE_PATTERN.test(text.trim());

export const displayChannelName = (channelKey: string): string => `pos-display:${channelKey}`;

// Snapshots can arrive twice (live channel and same-browser channel) or out of order.
// Keep whichever has the higher sequence number.
export function newerSnapshot(current: DisplaySnapshot | null, incoming: DisplaySnapshot): DisplaySnapshot {
  if (!current || incoming.seq > current.seq) return incoming;
  return current;
}

export function emptySnapshot(currency: string): DisplaySnapshot {
  return { seq: 0, phase: 'idle', currency, lines: [], subtotal: 0, tax: 0, total: 0, change: 0 };
}

export function buildDisplaySnapshot(draft: DisplayDraft, seq: number): DisplaySnapshot {
  return { ...draft, seq };
}

export function formatDisplayAmount(value: number, currency: string): string {
  const amount = Number.isFinite(value) ? value : 0;
  try {
    return new Intl.NumberFormat(undefined, { style: 'currency', currency }).format(amount);
  } catch {
    return `${amount.toFixed(2)} ${currency}`.trim();
  }
}

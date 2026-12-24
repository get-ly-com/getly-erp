import type { Check, ReplyKind } from '@/lib/discoveryFinder';

export type Segment = {
  id: string | null; name: string; who: string; why: string | null; fit: number | null; active: boolean;
  found: number; with_email: number; emailed: number; replied: number; hot: number; spent: number;
};
export type Answer = { answer: 'yes' | 'no' | 'unknown'; note: string | null; url: string | null };
// The same shape the prospect list uses, for companies of the last search that are too far down to be in it
export type FoundProspect = {
  id: string; company: string; website: string | null; signal: string | null; link: string | null; status: 'new' | 'scored' | 'added';
  score: number | null; reason: string | null; lead_id: string | null; created_at: string; source: string | null;
};
export type Finder = {
  segments: Segment[]; checks: Check[]; answers: Record<string, Record<string, Answer>>; unchecked: number;
  prospect_segments: Record<string, string>;
  last_search: { mode: 'ask' | 'similar'; ask: string | null; at: string; prospects: string[]; rows: FoundProspect[] } | null;
};
export type Reply = {
  email: string; contact: string; person: string; address: string; company: string | null; our_subject: string; subject: string | null;
  text: string | null; source: string | null; at: string; kind: ReplyKind | null; by_person: boolean; handled: boolean; segment: string | null; opted_out: boolean;
};
export type Replies = { booking_link: string | null; booking_path: string | null; replies: Reply[] };

export const message = (err: unknown) => (err instanceof Error ? err.message : 'Please try again.');
export const money = (v: number) => `$${Number(v || 0).toFixed(2)}`;

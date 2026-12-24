// Discovery finder: reading what a person typed, and checking what the model sent back. No network calls,
// so the browser and the server can both use it (tests/discovery-finder.test.mts).

export const SITE_RE = /^(https?:\/\/)?(www\.)?([a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)*\.[a-z]{2,})(\/\S*)?$/i;
const SOCIAL = /(^|\.)(linkedin\.com|facebook\.com|fb\.com|instagram\.com)$/;

export const siteOf = (text: string): string => {
  const domain = SITE_RE.exec(String(text || '').trim())?.[3]?.toLowerCase() || '';
  return SOCIAL.test(domain) ? '' : domain;
};

export type Wanted = { kind: 'ask' | 'similar'; ask: string };

// One to three websites and nothing else means "find companies like these"; anything else is a request in plain words
export function wanted(text: string): Wanted {
  const said = String(text || '').replace(/\s+/g, ' ').trim().slice(0, 500);
  const parts = said.split(/[\s,;]+/).filter(Boolean);
  const sites = Array.from(new Set(parts.map(siteOf)));
  if (parts.length && sites.length <= 3 && sites.every(Boolean)) return { kind: 'similar', ask: sites.join(', ') };
  return { kind: 'ask', ask: said };
}

// The JSON object in a model's answer, with or without a code fence around it
export function jsonIn(text: string): Record<string, unknown> | null {
  const body = (text.match(/```(?:json)?\s*([\s\S]*?)```/)?.[1] || text).trim();
  const start = body.indexOf('{'), end = body.lastIndexOf('}');
  if (start < 0 || end <= start) return null;
  try { return JSON.parse(body.slice(start, end + 1)); } catch { return null; }
}

const line = (v: unknown, max: number) => (typeof v === 'string' ? v : '').replace(/\s+/g, ' ').trim().slice(0, max);
const list = (v: unknown): Record<string, unknown>[] => (Array.isArray(v) ? v.filter((x) => x && typeof x === 'object') : []);

export type SegmentIdea = { name: string; who: string; why: string; fit: number | null };
export type SetupIdea = { offer: string; ideal_customer: string; segments: SegmentIdea[] };

export function setupIdea(raw: Record<string, unknown> | null): SetupIdea | null {
  const offer = line(raw?.offer, 1000), ideal = line(raw?.ideal_customer, 2000);
  if (!offer || !ideal) return null;
  const names = new Set<string>();
  const segments = list(raw?.segments).map((s) => ({
    name: line(s.name, 80), who: line(s.who, 600), why: line(s.why, 400),
    fit: Number.isInteger(s.fit) ? Math.max(0, Math.min(100, s.fit as number)) : null
  })).filter((s) => {
    const key = s.name.toLowerCase();
    if (!s.name || !s.who || names.has(key)) return false;
    names.add(key);
    return true;
  }).slice(0, 5).sort((a, b) => (b.fit ?? -1) - (a.fit ?? -1));
  return { offer, ideal_customer: ideal, segments };
}

export type Check = { id: string; question: string };
export type CheckAnswer = { prospect: string; check: string; answer: 'yes' | 'no' | 'unknown'; note: string; url: string };

// One answer per question. A yes or no needs a page that was really read on the company's own website; the rest are unknown.
export function checkAnswers(raw: Record<string, unknown> | null, company: { id: string; domain: string }, checks: Check[], readUrls: string[]): CheckAnswer[] {
  const own = (url: string) => {
    try { const h = new URL(url).hostname.toLowerCase().replace(/^www\./, ''); return h === company.domain || h.endsWith(`.${company.domain}`); } catch { return false; }
  };
  const same = (url: string) => url.replace(/#.*$/, '').replace(/\/$/, '').replace(/^https?:\/\/(www\.)?/i, '').toLowerCase();
  const read = new Set(readUrls.filter(own).map(same));
  const given = list(raw?.answers);
  return checks.map((c, i) => {
    const a = given.find((x) => x.n === i + 1);
    const url = line(a?.url, 1000);
    const said = a?.answer === 'yes' || a?.answer === 'no' ? a.answer : 'unknown';
    const sourced = own(url) && read.has(same(url));
    return { prospect: company.id, check: c.id, answer: sourced ? said : 'unknown', note: line(a?.note, 300), url: sourced ? url : '' };
  });
}

export type ReplyKind = 'interested' | 'question' | 'later' | 'not_interested' | 'wrong_person' | 'out_of_office' | 'unsubscribe' | 'other';
export const REPLY_KINDS: { id: ReplyKind; label: string; badge: string }[] = [
  { id: 'interested', label: 'Interested', badge: 'approved' },
  { id: 'question', label: 'Has a question', badge: 'approved' },
  { id: 'later', label: 'Not now', badge: 'pending' },
  { id: 'wrong_person', label: 'Wrong person', badge: 'pending' },
  { id: 'out_of_office', label: 'Out of office', badge: 'inactive' },
  { id: 'not_interested', label: 'Not interested', badge: 'inactive' },
  { id: 'unsubscribe', label: 'Asked to stop', badge: 'failed' },
  { id: 'other', label: 'Read and decide', badge: '' }
];

// A first draft for a person to edit and send. Empty where no answer should go out.
export function replyDraft(kind: ReplyKind | null, person: string, company: string, booking: string): string {
  // A contact made from a company's general address carries the company's name, which is no way to greet someone
  const first = person && person.trim().toLowerCase() !== (company || '').trim().toLowerCase() ? person.trim().split(/\s+/)[0] : '';
  const hello = first && !first.includes('@') ? `Hi ${first},` : 'Hello,';
  const pick = booking ? `You can pick a time that suits you here: ${booking}` : 'Which day and time would suit you for a short call?';
  const text: Partial<Record<ReplyKind, string>> = {
    interested: `Thanks for getting back to me. ${pick}`,
    question: `Thanks for your question.\n\n[Write your answer here]\n\n${booking ? `If it is easier to talk it through, you can pick a time here: ${booking}` : 'If it is easier to talk it through, tell me a day and time that suits you.'}`,
    later: 'Thanks for letting me know. When would be a good time for me to get back in touch?',
    wrong_person: 'Thanks for letting me know. Who would be the right person to speak to about this?'
  };
  return kind && text[kind] ? `${hello}\n\n${text[kind]}` : '';
}

export const perHot = (spent: number, hot: number): number | null => (hot > 0 ? spent / hot : null);

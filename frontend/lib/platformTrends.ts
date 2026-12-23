import { rpc } from './db';

// Trends (migration 9450): which country to sell in next. The database scores; here are the types, the wording and thin calls.

export type Signal = 'go' | 'prepare' | 'watch' | 'lawyer' | 'unknown';
export type Choice = 'go' | 'prepare' | 'no';
export type PartKey = 'law' | 'growth' | 'firms' | 'size' | 'own';
type Part = { points: number | null; max: number };
export type Market = {
  country: string; name: string; region: string | null; checked: boolean; score: number | null; known: number; signal: Signal;
  before: number | null; before_on: string | null; choice: Choice | null; note: string | null; choice_at: string | null;
  parts: {
    law: Part & { mandate?: string; last?: string | null; dates: { date: string; who: string | null }[] };
    growth: Part & { value: number | null; year: number | null; forecast: boolean | null };
    firms: Part & { value: number | null; year: number | null; before: number | null };
    size: Part & { value: number | null; year: number | null };
    own: Part & { value: number };
  };
};
export type Fetch = { metric: string; ok_at: string | null; error: string | null; waiting: boolean };
export type Trends = { markets: Market[]; fetches: Fetch[]; signups_without_country: number };

export const trendsApi = {
  load: () => rpc<Trends>('public', 'platform_trends', {}, false),
  // start asks for new figures; without it the call only reads what has come. Returns how many are still on their way.
  refresh: (start: boolean) => rpc<number>('public', 'platform_trends_refresh', { p_start: start }, false),
  choose: (country: string, choice: Choice | '', note: string) => rpc('public', 'platform_market_choose', { p_country: country, p_choice: choice, p_note: note || null }, false)
};

export const SIGNAL: Record<Signal, { text: string; badge: string; means: string }> = {
  go: { text: 'Go', badge: 'approved', means: 'A good market, and companies there have a reason to buy now.' },
  prepare: { text: 'Prepare', badge: 'pending', means: 'A promising market, but not strong enough yet, or companies there have no reason to buy now.' },
  watch: { text: 'Watch', badge: '', means: 'No strong reason to enter yet, or too few facts to be sure.' },
  lawyer: { text: 'Ask a lawyer', badge: 'rejected', means: 'Sanctions or war. Do not sell here before a lawyer says it is allowed.' },
  unknown: { text: 'Not enough facts', badge: '', means: 'Too few figures to give a score.' }
};
export const CHOICE: Record<Choice, string> = { go: 'We are entering', prepare: 'We are preparing', no: 'Not now' };
export const PART: Record<PartKey, string> = {
  law: 'E-invoicing law', growth: 'Economic growth', firms: 'New companies', size: 'Size of the economy', own: 'Our own sign-ups'
};
export const PART_KEYS = Object.keys(PART) as PartKey[];

export const day = (iso: string) => new Date(iso.length === 10 ? `${iso}T00:00:00Z` : iso).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC' });

export function money(value: number): string {
  if (value >= 1e12) return `$${(value / 1e12).toFixed(1)} trillion`;
  return value >= 1e9 ? `$${Math.round(value / 1e9).toLocaleString('en')} billion` : `$${Math.round(value / 1e6).toLocaleString('en')} million`;
}

// One plain sentence per part, always with its year or date, so nobody mistakes an old figure for a new one
export function partText(m: Market, key: PartKey): string {
  const { law, growth, firms, size, own } = m.parts;
  if (key === 'law') {
    if (law.points == null) return m.checked ? 'Our country setup doesn’t say' : 'Our country setup isn’t checked yet';
    if (law.dates.length) return `Next step on ${day(law.dates[0].date)}${law.dates[0].who ? `: ${law.dates[0].who}` : ''}`;
    if (law.last) return `Already required since ${day(law.last)}`;
    return law.mandate === 'none' ? 'No law planned' : 'No date on file';
  }
  if (key === 'growth') return growth.value == null ? 'No figure' : `${growth.value.toFixed(1)}% ${growth.forecast ? 'forecast for' : 'in'} ${growth.year}`;
  if (key === 'size') return size.value == null ? 'No recent figure' : `${money(size.value)} in ${size.year}`;
  if (key === 'own') return own.value === 0 ? 'None in the last 90 days' : `${own.value} live ${own.value === 1 ? 'company' : 'companies'} in the last 90 days`;
  if (firms.value == null) return 'No recent figure';
  const change = firms.before ? Math.round((firms.value / firms.before - 1) * 100) : null;
  const trend = change == null ? '' : change === 0 ? ', same as the year before' : `, ${change > 0 ? 'up' : 'down'} ${Math.abs(change)}% on the year before`;
  return `${firms.value.toLocaleString('en')} registered in ${firms.year}${trend}`;
}

// The parts that earn the most of their own maximum, strongest first
export const topReasons = (m: Market, count = 2): PartKey[] => PART_KEYS
  .filter((k) => (m.parts[k].points || 0) >= m.parts[k].max * 0.4)
  .sort((a, b) => (m.parts[b].points || 0) - (m.parts[a].points || 0)).slice(0, count);

export function change(m: Pick<Market, 'score' | 'before' | 'before_on'>): string {
  if (m.score == null || m.before == null || !m.before_on) return '—';
  const n = m.score - m.before;
  return n === 0 ? 'No change' : `${n > 0 ? 'Up' : 'Down'} ${Math.abs(n)}`;
}

export type Filter = { signal: Signal | 'all'; region: string; search: string };
export function pick(markets: Market[], f: Filter): Market[] {
  const words = f.search.trim().toLowerCase();
  return markets.filter((m) => (f.signal === 'all' || m.signal === f.signal) && (!f.region || m.region === f.region) && (!words || m.name.toLowerCase().includes(words) || m.country.toLowerCase() === words));
}

// Markets still to decide on: "go", and no decision yet
export const goMarkets = (markets: Market[]) => markets.filter((m) => m.signal === 'go' && !m.choice);

export function headline(markets: Market[]): string {
  const go = goMarkets(markets);
  if (!go.length) return markets.some((m) => m.signal === 'go') ? 'You have decided on every market with a strong signal.' : 'No market has a strong enough signal right now.';
  const names = go.slice(0, 3).map((m) => m.name);
  const list = names.length > 1 ? `${names.slice(0, -1).join(', ')} and ${names[names.length - 1]}` : names[0];
  return go.length === 1 ? `One market is ready to enter: ${list}.` : `${go.length} markets are ready to enter. ${go.length > 3 ? 'The strongest are ' : 'They are '}${list}.`;
}

const FIGURES: Record<string, string> = { gdp: 'size of the economy', firms: 'new companies', growth: 'past growth', forecast: 'growth forecast' };
export function freshness(fetches: Fetch[]): { text: string; problem: string } {
  const dates = fetches.map((f) => f.ok_at).filter(Boolean).sort() as string[];
  const failed = fetches.filter((f) => f.error);
  return {
    text: dates.length ? `World Bank figures from ${day(dates[0])}. New ones are fetched every Monday.` : '',
    problem: failed.length ? `We couldn’t update: ${failed.map((f) => `${FIGURES[f.metric] || f.metric} (${f.error})`).join(', ')}.${dates.length ? ' Older figures are used where we have them.' : ' Try again in a minute.'}` : ''
  };
}

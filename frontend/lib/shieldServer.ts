// Visitor blocking (migration 8800), server only: loads each scope's rules, keeps them for a minute, and records
// blocked visits. Every failure lets the visitor in: a database problem must never take the app down.
import { serviceKey } from '@/lib/serverKeys';
import type { ScopeKind } from '@/lib/shieldScope';
import { compile, readAgent, referrerHost, toSpans } from '@/lib/shield';
import type { Block, Compiled, ShieldConfig, Span, Visit } from '@/lib/shield';

const FRESH_MS = 60_000;
const USABLE_MS = 5 * 60_000;
// A visitor waits this long at most. The load itself goes on in the background, so a slow one still counts.
const VISITOR_WAIT_MS = 1500;
const LOAD_TIMEOUT_MS = 10_000;
const RETRY_MS = 5000;
// Made-up addresses must not pile up requests on a slow database. The platform's rules and rules already in use don't count.
const MAX_FIRST_LOADS = 50;
const MAX_SCOPES = 2000;
const NETWORK_MAX_AGE_MS = 7 * 86_400_000;
export const MAX_RANGES = 30_000;

type Defer = (work: Promise<unknown>) => void;

async function guardRpc<T>(name: string, args: Record<string, unknown>, timeout: number): Promise<T> {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anon = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  const key = serviceKey('guard');
  if (!url || !anon || !key) throw new Error('Visitor blocking has no server key here');
  const res = await fetch(`${url}/rest/v1/rpc/${name}`, {
    method: 'POST',
    headers: { apikey: anon, Authorization: `Bearer ${anon}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_key: key, ...args }),
    signal: AbortSignal.timeout(timeout)
  });
  if (!res.ok) throw new Error(`${name} answered ${res.status}`);
  const text = await res.text();
  return (text ? JSON.parse(text) : null) as T;
}

// SHIELD_OFF=1 switches all blocking off, for the day a rule locks out the people who could remove it
export const shieldReady = () => process.env.SHIELD_OFF !== '1' && !!serviceKey('guard');

// ---------------------------------------------------------------- provider ranges, shared by every scope

// Long lists, so each is loaded once per server and again only when it was refreshed. The oldest go when there are too many.
// Room for the most one company can block (20 providers of MAX_RANGES), or its lists would push each other out.
const MAX_KEPT_RANGES = 600_000;
const ranges = new Map<string, { stamp: string; spans: Span[] }>();
const rangesLoading = new Map<string, Promise<void>>();

function loadRanges(value: string, stamp: string): Promise<void> {
  const going = rangesLoading.get(value);
  if (going) return going;
  const work = guardRpc<string[] | null>('guard_shield_ranges', { p_asn: Number(value.slice(2)) }, 10_000)
    .then((list) => {
      ranges.delete(value);
      ranges.set(value, { stamp, spans: toSpans(list || []) });
      let kept = [...ranges.values()].reduce((sum, r) => sum + r.spans.length, 0);
      for (const [old, r] of ranges) {
        if (kept <= MAX_KEPT_RANGES || old === value) break;
        ranges.delete(old);
        kept -= r.spans.length;
      }
    })
    .catch((err) => { console.error(`Ranges of ${value} did not load:`, err?.message || err); })
    .finally(() => { rangesLoading.delete(value); });
  rangesLoading.set(value, work);
  return work;
}

const missingRanges = (config: ShieldConfig) => Object.entries(config.networks || {}).filter(([value, n]) => ranges.get(value)?.stamp !== n.refreshed_at);

const withRanges = (config: ShieldConfig): Compiled => compile(config, new Map(Object.keys(config.networks || {})
  .flatMap((value) => { const r = ranges.get(value); return r ? [[value, r.spans] as [string, Span[]]] : []; })));

// ---------------------------------------------------------------- rules, kept for a minute

// at: when the rules last loaded; tried: when the last load began, or ended if it failed
type Entry = { value: Compiled | null; at: number; tried: number; loading: Promise<void> | null };
// Scopes with rules, and addresses known to have none, are kept apart so made-up addresses can't push real rules out
const scopes = new Map<string, Entry>();
const absent = new Map<string, Entry>();
const PLATFORM = 'platform:';
let firstLoads = 0;

function keep(id: string, entry: Entry) {
  scopes.delete(id);
  absent.delete(id);
  const home = entry.value || id === PLATFORM ? scopes : absent;
  home.set(id, entry);
  if (home.size <= MAX_SCOPES) return;
  for (const old of home.keys()) if (old !== PLATFORM) { home.delete(old); return; }
}

export async function rulesFor(kind: ScopeKind, ref: string | null, defer: Defer): Promise<Compiled | null> {
  if (!shieldReady()) return null;
  const id = `${kind}:${ref || ''}`;
  const known = scopes.get(id) || absent.get(id);
  if (known) keep(id, known);
  if (known && Date.now() - known.at < FRESH_MS) return known.value;
  const entry: Entry = known || { value: null, at: 0, tried: 0, loading: null };
  // After a failed load the database gets a short pause; the last rules that did load keep working
  if (!entry.loading && Date.now() - entry.tried < RETRY_MS) return entry.value;
  if (!entry.loading) {
    const counted = !entry.value && id !== PLATFORM;
    if (counted && firstLoads >= MAX_FIRST_LOADS) return null;
    if (counted) firstLoads++;
    entry.tried = Date.now();
    const work = loadInto(entry, kind, ref);
    entry.loading = work.then(() => {
      entry.loading = null;
      if (counted) firstLoads--;
      // Pushed out while it was loading, and loaded again since: the newer one stays
      const current = scopes.get(id) || absent.get(id);
      if (!current || current === entry) keep(id, entry);
    });
    keep(id, entry);
    defer(entry.loading);
    defer(work.then(refreshNetworks));
  }
  // Recent rules keep working while the new ones load; after a quiet spell the visitor waits a moment for the current
  // ones, provider lists included
  const wait = entry.tried + VISITOR_WAIT_MS - Date.now();
  if (Date.now() - entry.at >= USABLE_MS && wait > 0) await Promise.race([entry.loading, new Promise((done) => setTimeout(done, wait))]);
  return entry.value;
}

// Never fails, and answers with the rules it read. A load that didn't finish is not marked as loaded, so it is tried again soon instead of counting as "no rules".
async function loadInto(entry: Entry, kind: ScopeKind, ref: string | null): Promise<ShieldConfig | null> {
  try {
    const config = await guardRpc<ShieldConfig | null>('guard_shield_load', { p_kind: kind, p_ref: ref }, LOAD_TIMEOUT_MS);
    entry.value = config && withRanges(config);
    const missing = config ? missingRanges(config) : [];
    if (config && missing.length) {
      // The other rules work already; the long provider lists join them when they arrive
      await Promise.all(missing.map(([value, n]) => loadRanges(value, n.refreshed_at)));
      entry.value = withRanges(config);
    }
    // A provider list that still didn't load is tried again soon, without making visitors wait for it
    const complete = !config || !missingRanges(config).length;
    if (!complete) entry.tried = Date.now();
    entry.at = Date.now() - (complete ? 0 : FRESH_MS);
    return config;
  } catch (err: any) {
    entry.tried = Date.now();
    console.error('Visitor blocking rules did not load:', err?.message || err);
    return null;
  }
}

// ---------------------------------------------------------------- internet providers

const RIPE = 'https://stat.ripe.net/data';
async function ripe<T>(call: string, resource: string): Promise<T> {
  const res = await fetch(`${RIPE}/${call}/data.json?resource=${encodeURIComponent(resource)}&sourceapp=erp-visitor-blocking`, { signal: AbortSignal.timeout(15_000) });
  if (!res.ok) throw new Error(`Network directory answered ${res.status}`);
  return (await res.json()).data as T;
}

// Who runs the network an address belongs to
export async function networkOf(ip: string): Promise<{ asn: number; holder: string } | null> {
  const data = await ripe<{ asns?: { asn: number; holder: string }[] }>('prefix-overview', ip);
  return data.asns?.[0] || null;
}

// Downloads a provider's address ranges and stores them for every scope that blocks it
export async function saveNetwork(asn: number): Promise<{ holder: string; ranges: string[] }> {
  const [overview, announced] = await Promise.all([
    ripe<{ holder?: string }>('as-overview', `AS${asn}`),
    ripe<{ prefixes?: { prefix: string }[] }>('announced-prefixes', `AS${asn}`)
  ]);
  const list = (announced.prefixes || []).map((p) => p.prefix);
  const holder = overview.holder || `AS${asn}`;
  if (list.length && list.length <= MAX_RANGES) await guardRpc('guard_shield_network', { p_asn: asn, p_holder: holder, p_ranges: list }, 15_000);
  return { holder, ranges: list };
}

const refreshed = new Map<string, number>();
async function refreshNetworks(config: ShieldConfig | null): Promise<void> {
  const due = Object.entries(config?.networks || {}).filter(([value, network]) =>
    Date.now() - Date.parse(network.refreshed_at) > NETWORK_MAX_AGE_MS && Date.now() - (refreshed.get(value) || 0) >= 3_600_000);
  await Promise.all(due.map(([value]) => {
    refreshed.set(value, Date.now());
    return saveNetwork(Number(value.slice(2))).catch((err) => console.error('Provider ranges did not refresh:', err?.message || err));
  }));
}

// ---------------------------------------------------------------- who is visiting

type HeaderReader = (name: string) => string;

export function visitOf(header: HeaderReader, referrer?: string): Visit {
  // The proxy's own headers, never the first x-forwarded-for entry, which the caller can write
  const forwarded = header('x-forwarded-for').split(',').map((s) => s.trim()).filter(Boolean);
  const country = header('x-vercel-ip-country').toUpperCase();
  return {
    ip: header('x-real-ip').trim() || header('x-vercel-forwarded-for').split(',')[0].trim() || forwarded[forwarded.length - 1] || '',
    country: /^[A-Z]{2}$/.test(country) ? country : '',
    ...readAgent(header('user-agent')),
    referrer: referrerHost(referrer ?? header('referer'))
  };
}

// ---------------------------------------------------------------- blocked visits, counted in batches

type Hit = Visit & { kind: string; value: string; path: string; hits: number };
const pending = new Map<string, { tenant: string | null; hits: Map<string, Hit> }>();
let flushing = false;
const FLUSH_AFTER_MS = 1500;
const MAX_PENDING = 500;

export function recordBlock(tenant: string | null, visit: Visit, block: Block, path: string, defer: Defer) {
  if (!visit.ip) return;
  const scope = pending.get(tenant || '') || { tenant, hits: new Map<string, Hit>() };
  pending.set(tenant || '', scope);
  // Control characters and halves of characters would make the database refuse the whole batch
  const plain = (s: string) => s.replace(/[\u0000-\u001f\u007f\ud800-\udfff]/g, '');
  const id = `${visit.ip}|${block.kind}|${block.value}`;
  const seen = scope.hits.get(id);
  if (!seen && scope.hits.size >= MAX_PENDING) return;
  scope.hits.set(id, { ...visit, referrer: plain(visit.referrer), kind: block.kind, value: block.value, path: plain(path).slice(0, 200), hits: (seen?.hits || 0) + 1 });
  if (flushing) return;
  flushing = true;
  defer(new Promise((done) => setTimeout(done, FLUSH_AFTER_MS)).then(flush));
}

async function flush() {
  const batches = [...pending.values()];
  pending.clear();
  flushing = false;
  await Promise.all(batches.map((b) => guardRpc('guard_shield_log', { p_tenant: b.tenant, p_hits: [...b.hits.values()] }, 5000)
    .catch((err) => console.error('Blocked visits were not recorded:', err?.message || err))));
}

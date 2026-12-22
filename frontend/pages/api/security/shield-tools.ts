import type { NextApiRequest, NextApiResponse } from 'next';
import { lookup as dnsLookup } from 'dns/promises';
import { parseIp, parseSpan, mergeSpans, spansContain } from '@/lib/shield';
import { MAX_RANGES, networkOf, saveNetwork, shieldReady, visitOf } from '@/lib/shieldServer';
import { RouteError, limitShared, sendError, subOf, tokenOf, userClient } from '@/lib/serverDb';

// POST /api/security/shield-tools { tenant: uuid | null, action, ... }   for the visitor blocking screens (migration 8800)
//   action 'me'                  -> the caller's own visit, so the screen can refuse a rule that would lock them out
//   action 'lookup',  ip         -> who runs the address, where it is registered, and which public blocklists name it
//   action 'network', network    -> downloads a provider's address ranges (AS number, or any address on it)
// tenant null is the platform. The database checks the person's rights on every call.

export const config = { maxDuration: 40 };

const LISTS = [
  { zone: 'dnsbl.dronebl.org', name: 'DroneBL (open proxies and infected machines)' },
  { zone: 'bl.spamcop.net', name: 'SpamCop (reported for spam)' },
  { zone: 'tor.dan.me.uk', name: 'Tor network' }
];
const PRIVATE = mergeSpans(['0.0.0.0/8', '10.0.0.0/8', '100.64.0.0/10', '127.0.0.0/8', '169.254.0.0/16', '172.16.0.0/12', '192.168.0.0/16',
  '224.0.0.0/3', '::/127', 'fc00::/7', 'fe80::/10', 'ff00::/8'].map((s) => parseSpan(s)!));

function publicIp(raw: unknown) {
  const text = String(raw || '').trim();
  const ip = parseIp(text);
  if (!ip) throw new RouteError('Type a full address, like 203.0.113.7');
  if (spansContain(PRIVATE, ip)) throw new RouteError('That is a private address, so there is nothing to look up');
  return { text, ip };
}

const dnsName = (ip: { v: 4 | 6; n: bigint }) => (ip.v === 4
  ? [0, 8, 16, 24].map((s) => String((ip.n >> BigInt(s)) & BigInt(255)))
  : ip.n.toString(16).padStart(32, '0').split('').reverse()).join('.');

// true = listed, false = clean, null = the list didn't answer
async function onList(ip: { v: 4 | 6; n: bigint }, zone: string): Promise<boolean | null> {
  const late = new Promise<null>((done) => setTimeout(() => done(null), 4000));
  // 127.255.x.x means the list refused the question, not that the address is listed
  const ask = dnsLookup(`${dnsName(ip)}.${zone}`, { family: 4, all: true })
    .then((found) => (found.some((a) => a.address.startsWith('127.') && !a.address.startsWith('127.255.')) ? true : null))
    .catch((err) => (err?.code === 'ENOTFOUND' || err?.code === 'ENODATA' ? false : null));
  return Promise.race([ask, late]);
}

// IANA's public directory says which registry (ARIN, RIPE, APNIC, LACNIC, AFRINIC) looks after an address
type Registry = { spans: ReturnType<typeof mergeSpans>; base: string };
const directory = new Map<4 | 6, { at: number; list: Registry[] }>();
async function registryFor(ip: { v: 4 | 6; n: bigint }): Promise<string> {
  let known = directory.get(ip.v);
  if (!known || Date.now() - known.at > 86_400_000) {
    const res = await fetch(`https://data.iana.org/rdap/ipv${ip.v}.json`, { signal: AbortSignal.timeout(8000) });
    if (!res.ok) throw new Error(`IANA answered ${res.status}`);
    const services: [string[], string[]][] = (await res.json()).services;
    known = { at: Date.now(), list: services.map(([ranges, urls]) => ({
      spans: mergeSpans(ranges.flatMap((r) => { const s = parseSpan(r); return s ? [s] : []; })), base: urls.find((u) => u.startsWith('https://')) || '' })) };
    directory.set(ip.v, known);
  }
  const base = known.list.find((r) => r.base && spansContain(r.spans, ip))?.base;
  if (!base) throw new Error('No registry looks after this address');
  return base;
}

async function registration(address: string, ip: { v: 4 | 6; n: bigint }) {
  const res = await fetch(`${await registryFor(ip)}ip/${encodeURIComponent(address)}`, { headers: { Accept: 'application/rdap+json' }, signal: AbortSignal.timeout(10_000) });
  if (!res.ok) throw new Error(`Registry answered ${res.status}`);
  const d = await res.json();
  const card = (e: any, field: string) => e?.vcardArray?.[1]?.find((row: any[]) => row[0] === field)?.[3];
  const people: any[] = (d.entities || []).flatMap((e: any) => [e, ...(e.entities || [])]);
  const role = (r: string) => people.find((e) => e.roles?.includes(r));
  const text = (v: unknown) => (typeof v === 'string' && v ? v.slice(0, 200) : null);
  return {
    name: text(d.name), owner: text(card(role('registrant'), 'fn')), country: text(d.country), abuse_email: text(card(role('abuse'), 'email')),
    range: d.startAddress && d.endAddress ? `${text(d.startAddress)} to ${text(d.endAddress)}` : null,
    registered: text(d.events?.find((e: any) => e.eventAction === 'registration')?.eventDate)
  };
}

const orNull = <T>(work: Promise<T>) => work.catch(() => null);

async function lookup(raw: unknown) {
  const { text, ip } = publicIp(raw);
  const [network, whois, ...lists] = await Promise.all([orNull(networkOf(text).then((found) => found || { asn: 0, holder: '' })), orNull(registration(text, ip)), ...LISTS.map((l) => onList(ip, l.zone))]);
  return { ip: text, network, whois, lists: LISTS.map((l, i) => ({ name: l.name, listed: lists[i] })) };
}

async function network(raw: unknown, callerIp: string) {
  if (!shieldReady()) throw new RouteError('Provider blocking isn’t switched on for this server yet', 503);
  const text = String(raw || '').trim();
  const number = /^(?:AS)?(\d{1,10})$/i.exec(text);
  const asn = number ? Number(number[1]) : (await orNull(networkOf(publicIp(text).text)))?.asn;
  if (!asn || asn > 4294967295) throw new RouteError('We couldn’t find a provider for that. Try an address on their network.');
  const found = await saveNetwork(asn).catch(() => { throw new RouteError('The provider’s address list didn’t download. Try again in a minute.', 502); });
  if (!found.ranges.length) throw new RouteError(`AS${asn} has no public address ranges right now, so there is nothing to block`);
  if (found.ranges.length > MAX_RANGES) throw new RouteError('That provider is too large to block as a whole. Block the address ranges you need instead.');
  const me = parseIp(callerIp);
  const spans = mergeSpans(found.ranges.map(parseSpan).flatMap((s) => (s ? [s] : [])));
  return { value: `AS${asn}`, holder: found.holder, ranges: found.ranges.length, covers_you: !!me && spansContain(spans, me) };
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  try {
    const token = tokenOf(req);
    if (!token) throw new RouteError('Sign in first', 401);
    await limitShared(`shieldtools:${subOf(token)}`, 30, 60);
    const { tenant = null, action } = req.body || {};
    const { error } = await userClient(token).schema('grc').rpc('shield_access', { p_tenant: tenant });
    if (error) throw new RouteError(error.code === 'PGRST202' ? 'Visitor blocking isn’t switched on yet' : 'You don’t have access to that', error.code === 'PGRST202' ? 501 : 403);
    const visit = visitOf((name) => { const h = req.headers[name]; return String(Array.isArray(h) ? h[0] : h || ''); }, '');
    if (action === 'me') return res.status(200).json(visit);
    if (action === 'lookup') return res.status(200).json(await lookup(req.body.ip));
    if (action === 'network') return res.status(200).json(await network(req.body.network, visit.ip));
    throw new RouteError('Unknown request');
  } catch (err) { return sendError(res, err); }
}

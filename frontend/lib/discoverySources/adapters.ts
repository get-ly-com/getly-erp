// Server only. One adapter per Discovery data source. Each returns prospects with evidence rows
// (every row carries the source URL it came from) or, for enrichment, contacts.
// Rules: official APIs only, no HTML scraping, never LinkedIn or Facebook. Every outbound call has a
// timeout and is logged through `log` (host, status, time, never the URL, so keys never reach logs).
import { RouteError } from '../serverDb';
import { fetchPublic, parseRss } from '../discoveryServer';
import type { SourceCode } from './catalogue';

export type Evidence = { kind: 'registry' | 'place' | 'news' | 'hiring' | 'contact' | 'vat' | 'other'; summary: string; url?: string; data?: Record<string, unknown> };
export type Prospect = { external_id: string; company: string; website?: string; signal?: string; link?: string; evidence: Evidence[] };
export type Contact = { email: string; name?: string | null; title?: string | null; confidence?: number | null; verify_status?: string | null };
export type Result = { prospects: Prospect[]; contacts?: { domain: string; company?: string | null; rows: Contact[] } };

export type Ctx = {
  secret: string | null;
  contactEmail: string | null;
  companyName: string | null;
  limit: number;
  log: (host: string, ok: boolean, status: number | null, ms: number, error?: string) => Promise<void>;
};
type Input = Record<string, string>;

const TIMEOUT = 15000;
const UA = 'Get-ly Discovery (+https://get-ly.com)';

// fetch with a timeout, logged. Only fixed provider hosts reach this helper.
async function call(ctx: Ctx, provider: string, url: string, init: RequestInit = {}, timeout = TIMEOUT): Promise<any> {
  const host = new URL(url).hostname;
  const started = Date.now();
  let response: Response;
  try {
    response = await fetch(url, { ...init, headers: { 'User-Agent': UA, Accept: 'application/json', ...(init.headers || {}) }, signal: AbortSignal.timeout(timeout) });
  } catch (err: any) {
    const message = err?.name === 'TimeoutError' ? `${provider} took too long to answer` : `We couldn’t reach ${provider}`;
    await ctx.log(host, false, null, Date.now() - started, message);
    throw new RouteError(message, 502);
  }
  const text = await response.text();
  let json: any = null;
  try { json = text ? JSON.parse(text) : null; } catch { /* not JSON */ }
  if (!response.ok) {
    const message = response.status === 401 || response.status === 403 ? `${provider} didn’t accept the key, or your plan doesn’t allow this`
      : response.status === 429 ? `${provider} says too many requests. Wait a little, or check your plan.`
        : `${provider} answered ${response.status}`;
    await ctx.log(host, false, response.status, Date.now() - started, message);
    throw new RouteError(message, response.status === 401 || response.status === 403 ? 400 : 502);
  }
  await ctx.log(host, true, response.status, Date.now() - started);
  if (json === null) throw new RouteError(`${provider} didn’t send data we could read`, 502);
  return json;
}

const need = (v: string | undefined, label: string) => {
  const s = String(v || '').trim();
  if (!s) throw new RouteError(`Enter ${label}`);
  if (s.length > 200) throw new RouteError(`${label[0].toUpperCase()}${label.slice(1)} is too long`);
  return s;
};
const keyOf = (ctx: Ctx, provider: string) => {
  if (!ctx.secret) throw new RouteError(`Add your ${provider} key first`);
  return ctx.secret;
};
export const cleanDomain = (raw: string) => String(raw || '').trim().toLowerCase()
  .replace(/^[a-z]+:\/\//, '').replace(/[/?#:].*$/, '').replace(/^www\./, '');
const domainOf = (raw: string) => {
  const d = cleanDomain(raw);
  if (!/^[a-z0-9.-]+\.[a-z]{2,}$/.test(d) || d.length > 253) throw new RouteError('Enter a company website, like acme.com');
  return d;
};
const s = (v: unknown, n = 300) => (v == null ? '' : String(v)).slice(0, n);
const title = (v: string) => v.toLowerCase().replace(/\b[a-z]/g, (c) => c.toUpperCase());

// ---------- Registries ----------

// With a name: the name search. Without one: the advanced search for active companies incorporated
// in the last N months (default 7), optionally narrowed by SIC codes and a place.
async function companiesHouse(ctx: Ctx, input: Input): Promise<Result> {
  const key = keyOf(ctx, 'Companies House');
  const auth = { headers: { Authorization: `Basic ${Buffer.from(`${key}:`).toString('base64')}` } };
  const q = String(input.query || '').trim().slice(0, 200);
  let items: any[];
  if (q) {
    const url = `https://api.company-information.service.gov.uk/search/companies?${new URLSearchParams({ q, items_per_page: String(ctx.limit) })}`;
    const data = await call(ctx, 'Companies House', url, auth);
    items = Array.isArray(data?.items) ? data.items : [];
  } else {
    const months = Math.min(36, Math.max(1, parseInt(String(input.months || '7'), 10) || 7));
    const from = new Date(); from.setMonth(from.getMonth() - months);
    const params = new URLSearchParams({ incorporated_from: from.toISOString().slice(0, 10), company_status: 'active', size: String(ctx.limit) });
    const sic = String(input.sic_codes || '').split(/[\s,]+/).filter((c) => /^\d{4,5}$/.test(c)).slice(0, 20);
    if (sic.length) params.set('sic_codes', sic.join(','));
    const place = String(input.location || '').trim().slice(0, 80);
    if (place) params.set('location', place);
    // A random start spreads repeated runs across the many companies that match
    const start = Math.floor(Math.random() * 20) * ctx.limit;
    if (start) params.set('start_index', String(start));
    const data = await call(ctx, 'Companies House', `https://api.company-information.service.gov.uk/advanced-search/companies?${params}`, auth);
    items = (Array.isArray(data?.items) ? data.items : []).map((c: any) => ({
      ...c, title: c.company_name, address_snippet: [c.registered_office_address?.address_line_1, c.registered_office_address?.locality, c.registered_office_address?.postal_code].filter(Boolean).join(', ')
    }));
  }
  return {
    prospects: items.slice(0, ctx.limit).map((c) => {
      const number = s(c.company_number, 20);
      const link = `https://find-and-update.company-information.service.gov.uk/company/${encodeURIComponent(number)}`;
      return {
        external_id: `ch:${number}`, company: s(c.title, 200), link,
        signal: `Companies House: ${s(c.company_status, 40) || 'unknown status'}, incorporated ${s(c.date_of_creation, 20) || 'unknown'}. ${s(c.address_snippet)}`,
        evidence: [{ kind: 'registry', summary: `UK company ${number}, ${s(c.company_status, 40) || 'status unknown'}${c.date_of_creation ? `, incorporated ${s(c.date_of_creation, 20)}` : ''}`, url: link,
          data: { number, status: c.company_status, type: c.company_type, created: c.date_of_creation, address: c.address_snippet } }]
      } as Prospect;
    }).filter((p) => p.company && p.external_id !== 'ch:')
  };
}

async function openCorporates(ctx: Ctx, input: Input): Promise<Result> {
  const key = keyOf(ctx, 'OpenCorporates');
  const q = need(input.query, 'a company name');
  const params = new URLSearchParams({ q, per_page: String(ctx.limit), api_token: key }); // OpenCorporates only takes the token as a parameter
  const j = String(input.jurisdiction || '').trim().toLowerCase();
  if (j) { if (!/^[a-z]{2}(_[a-z]{2})?$/.test(j)) throw new RouteError('Jurisdiction codes look like gb or us_de'); params.set('jurisdiction_code', j); }
  const data = await call(ctx, 'OpenCorporates', `https://api.opencorporates.com/v0.4/companies/search?${params}`);
  const list: any[] = Array.isArray(data?.results?.companies) ? data.results.companies : [];
  return {
    prospects: list.slice(0, ctx.limit).map(({ company: c }) => {
      const link = s(c?.opencorporates_url, 500);
      return {
        external_id: `oc:${s(c?.jurisdiction_code, 20)}/${s(c?.company_number, 40)}`, company: s(c?.name, 200), link,
        signal: `OpenCorporates: ${s(c?.jurisdiction_code, 20)} company ${s(c?.company_number, 40)}, ${s(c?.current_status, 40) || 'status unknown'}. ${s(c?.registered_address_in_full)}`,
        evidence: [{ kind: 'registry', summary: `Registered in ${s(c?.jurisdiction_code, 20)} as ${s(c?.company_number, 40)}${c?.incorporation_date ? `, since ${s(c.incorporation_date, 20)}` : ''}`, url: link,
          data: { jurisdiction: c?.jurisdiction_code, number: c?.company_number, status: c?.current_status, created: c?.incorporation_date } }]
      } as Prospect;
    }).filter((p) => p.company)
  };
}

async function secEdgar(ctx: Ctx, input: Input): Promise<Result> {
  const q = need(input.query, 'a company name');
  const email = ctx.contactEmail && /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(ctx.contactEmail) ? ctx.contactEmail : null;
  if (!email) throw new RouteError('Add a contact email in this source’s settings. SEC asks every caller for one.');
  // SEC fair-access policy: a declared User-Agent with a contact, and no more than 10 requests a second
  const headers = { 'User-Agent': `${(ctx.companyName || 'Get-ly customer').replace(/[^\w .&-]/g, '').slice(0, 60)} via Get-ly ${email}` };
  const data = await call(ctx, 'SEC EDGAR', `https://efts.sec.gov/LATEST/search-index?${new URLSearchParams({ keysTyped: q })}`, { headers });
  const hits: any[] = Array.isArray(data?.hits?.hits) ? data.hits.hits : [];
  return {
    prospects: hits.slice(0, ctx.limit).map((h) => {
      const cik = s(h?._id, 12).replace(/\D/g, '');
      const entity = s(h?._source?.entity, 200);
      const name = entity.replace(/\s*\([^)]*\)\s*$/, '').trim();
      const link = `https://www.sec.gov/cgi-bin/browse-edgar?action=getcompany&CIK=${cik}`;
      return {
        external_id: `cik:${cik}`, company: title(name), link,
        signal: `SEC EDGAR filer ${entity}${h?._source?.tickers ? `, ticker ${s(h._source.tickers, 40)}` : ''}`,
        evidence: [{ kind: 'registry', summary: `Files with the SEC as CIK ${cik}${h?._source?.tickers ? ` (${s(h._source.tickers, 40)})` : ''}`, url: link,
          data: { cik, entity, tickers: h?._source?.tickers || null } }]
      } as Prospect;
    }).filter((p) => p.company && p.external_id !== 'cik:')
  };
}

async function vies(ctx: Ctx, input: Input): Promise<Result & { check: Evidence }> {
  const raw = need(input.vat, 'a VAT number').toUpperCase().replace(/[\s.-]/g, '');
  const m = raw.match(/^([A-Z]{2})([0-9A-Z+*]{2,14})$/);
  if (!m) throw new RouteError('Start the VAT number with its two-letter country, like IE6388047V');
  const countryCode = m[1] === 'GR' ? 'EL' : m[1];
  const data = await call(ctx, 'VIES', 'https://ec.europa.eu/taxation_customs/vies/rest-api/check-vat-number', {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ countryCode, vatNumber: m[2] })
  });
  const valid = data?.valid === true;
  const name = s(data?.name, 200).replace(/^-+$/, '');
  const address = s(data?.address, 300).replace(/^-+$/, '').replace(/\s+/g, ' ');
  const vat = `${countryCode}${m[2]}`;
  const evidence: Evidence = { kind: 'vat', summary: `VAT ${vat} is ${valid ? 'valid' : 'not valid'} (checked ${s(data?.requestDate, 10)})${name ? `: ${name}` : ''}`,
    url: 'https://ec.europa.eu/taxation_customs/vies/', data: { vat, valid, name: name || null, address: address || null, checked: data?.requestDate || null } };
  // A valid number with a name becomes a prospect; otherwise we just report the check
  return {
    prospects: valid && name ? [{ external_id: `vat:${vat}`, company: title(name), signal: `EU VAT ${vat} valid. ${address}`, link: evidence.url, evidence: [evidence] }] : [],
    check: evidence
  };
}

// ---------- Maps ----------

async function googlePlaces(ctx: Ctx, input: Input): Promise<Result> {
  const key = keyOf(ctx, 'Google');
  const textQuery = need(input.query, 'what and where to search');
  const data = await call(ctx, 'Google Places', 'https://places.googleapis.com/v1/places:searchText', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'X-Goog-Api-Key': key,
      'X-Goog-FieldMask': 'places.id,places.displayName,places.formattedAddress,places.websiteUri,places.googleMapsUri,places.nationalPhoneNumber,places.primaryTypeDisplayName,places.businessStatus' },
    body: JSON.stringify({ textQuery, pageSize: ctx.limit })
  });
  const places: any[] = Array.isArray(data?.places) ? data.places : [];
  return {
    prospects: places.slice(0, ctx.limit).map((p) => ({
      external_id: `gp:${s(p.id, 200)}`, company: s(p.displayName?.text, 200), website: s(p.websiteUri, 500) || undefined, link: s(p.googleMapsUri, 500) || undefined,
      signal: `Google Places: ${s(p.primaryTypeDisplayName?.text, 60) || 'business'} at ${s(p.formattedAddress)}`,
      evidence: [{ kind: 'place', summary: `${s(p.primaryTypeDisplayName?.text, 60) || 'Business'} at ${s(p.formattedAddress)}${p.businessStatus && p.businessStatus !== 'OPERATIONAL' ? ` (${s(p.businessStatus, 30).toLowerCase()})` : ''}`,
        url: s(p.googleMapsUri, 500) || undefined, data: { phone: p.nationalPhoneNumber || null, website: p.websiteUri || null, address: p.formattedAddress || null } }]
    } as Prospect)).filter((p) => p.company)
  };
}

let lastNominatim = 0;
async function overpass(ctx: Ctx, input: Input): Promise<Result> {
  const tag = need(input.tag, 'a business type like amenity=cafe').toLowerCase();
  const tm = tag.match(/^([a-z_:]{2,30})=([a-z0-9_;-]{2,40})$/);
  if (!tm) throw new RouteError('Write the type as key=value, like amenity=dentist');
  const city = need(input.city, 'a town or city');
  const radius = Math.min(10, Math.max(0.5, Number(input.radius_km) || 3));
  // Nominatim usage policy: at most one request a second, with an identifying User-Agent
  const wait = 1100 - (Date.now() - lastNominatim);
  if (wait > 0) await new Promise((r) => setTimeout(r, wait));
  lastNominatim = Date.now();
  const places = await call(ctx, 'OpenStreetMap place search', `https://nominatim.openstreetmap.org/search?${new URLSearchParams({ q: city, format: 'jsonv2', limit: '1' })}`,
    { headers: { 'User-Agent': `${UA} ${ctx.contactEmail || ''}`.trim() } });
  const place = Array.isArray(places) ? places[0] : null;
  if (!place?.lat) throw new RouteError(`OpenStreetMap doesn’t know a place called ${city}`);
  const lat = Number(place.lat).toFixed(5); const lon = Number(place.lon).toFixed(5);
  const query = `[out:json][timeout:20];nwr["${tm[1]}"="${tm[2]}"]["name"](around:${Math.round(radius * 1000)},${lat},${lon});out center tags ${ctx.limit};`;
  const data = await call(ctx, 'OpenStreetMap', 'https://overpass-api.de/api/interpreter', {
    method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body: `data=${encodeURIComponent(query)}`
  }, 30000);
  const elements: any[] = Array.isArray(data?.elements) ? data.elements : [];
  return {
    prospects: elements.slice(0, ctx.limit).map((e) => {
      const t = e.tags || {};
      const link = `https://www.openstreetmap.org/${e.type}/${e.id}`;
      const address = [t['addr:housenumber'], t['addr:street'], t['addr:city'], t['addr:postcode']].filter(Boolean).join(' ');
      const website = s(t.website || t['contact:website'], 500);
      return {
        external_id: `osm:${e.type}/${e.id}`, company: s(t.name, 200), website: website || undefined, link,
        signal: `OpenStreetMap: ${tm[2].replace(/_/g, ' ')} in ${city}${address ? `, ${address}` : ''}`,
        evidence: [{ kind: 'place', summary: `${title(tm[2].replace(/_/g, ' '))} mapped in ${city}${address ? ` at ${address}` : ''}`, url: link,
          data: { phone: t.phone || t['contact:phone'] || null, website: website || null, address: address || null, licence: 'ODbL, © OpenStreetMap contributors' } }]
      } as Prospect;
    }).filter((p) => p.company)
  };
}

// ---------- Signals ----------

async function newsRss(ctx: Ctx, input: Input): Promise<Result> {
  const feed = String(input.feed_url || '').trim();
  const region = (String(input.region || 'GB').trim().toUpperCase().match(/^[A-Z]{2}$/) || ['GB'])[0];
  let url: string;
  if (feed) url = feed;
  else {
    const q = need(input.query, 'a news search');
    url = `https://news.google.com/rss/search?${new URLSearchParams({ q, hl: `en-${region}`, gl: region, ceid: `${region}:en` })}`;
  }
  const started = Date.now();
  let text: string;
  try { ({ text } = await fetchPublic(url)); } // checks https, public hosts only, size and redirects
  catch (err: any) { await ctx.log(safeHost(url), false, null, Date.now() - started, s(err?.message, 200)); throw err; }
  await ctx.log(safeHost(url), true, 200, Date.now() - started);
  const items = parseRss(text, 'News').slice(0, ctx.limit);
  return {
    prospects: items.map((i) => {
      // Google News titles end with " - Publisher"; the headline is the signal, the publisher is not the prospect
      const headline = i.signal.replace(/^News: /, '');
      return {
        external_id: `news:${i.external_id}`.slice(0, 500), company: i.company.replace(/\s+-\s+[^-]+$/, '').slice(0, 200), link: i.link || undefined,
        signal: i.signal,
        evidence: [{ kind: 'news', summary: headline.slice(0, 500), url: /^https?:\/\//.test(i.link) ? i.link : undefined }]
      } as Prospect;
    }).filter((p) => p.company)
  };
}
const safeHost = (u: string) => { try { return new URL(u).hostname; } catch { return 'unknown'; } };

type Board = { provider: 'greenhouse' | 'lever' | 'ashby'; token: string; domain: string | null };
export function parseBoards(raw: string): Board[] {
  return String(raw || '').split(/\n+/).map((line) => line.trim()).filter(Boolean).slice(0, 25).map((line) => {
    const m = line.match(/^(greenhouse|lever|ashby):([A-Za-z0-9_.-]{1,80})(?:\s+(\S+))?$/i);
    if (!m) throw new RouteError(`“${line.slice(0, 60)}” should look like greenhouse:stripe stripe.com`);
    return { provider: m[1].toLowerCase() as Board['provider'], token: m[2], domain: m[3] ? cleanDomain(m[3]) : null };
  });
}

async function jobBoards(ctx: Ctx, input: Input, test: boolean): Promise<Result> {
  const boards = parseBoards(input.boards);
  if (!boards.length) throw new RouteError('Add at least one board, like greenhouse:stripe stripe.com');
  const out: Prospect[] = [];
  for (const b of test ? boards.slice(0, 1) : boards) {
    let jobs: { title: string; url: string; location: string; posted: string | null }[] = [];
    let company = b.token;
    let board = '';
    if (b.provider === 'greenhouse') {
      const data = await call(ctx, 'Greenhouse', `https://boards-api.greenhouse.io/v1/boards/${encodeURIComponent(b.token)}/jobs`);
      jobs = (Array.isArray(data?.jobs) ? data.jobs : []).map((j: any) => ({ title: s(j.title, 120), url: s(j.absolute_url, 500), location: s(j.location?.name, 80), posted: j.first_published || j.updated_at || null }));
      company = s(data?.jobs?.[0]?.company_name, 200) || company;
      board = `https://boards.greenhouse.io/${encodeURIComponent(b.token)}`;
    } else if (b.provider === 'lever') {
      const data = await call(ctx, 'Lever', `https://api.lever.co/v0/postings/${encodeURIComponent(b.token)}?mode=json`);
      jobs = (Array.isArray(data) ? data : []).map((j: any) => ({ title: s(j.text, 120), url: s(j.hostedUrl, 500), location: s(j.categories?.location, 80), posted: j.createdAt ? new Date(j.createdAt).toISOString() : null }));
      board = `https://jobs.lever.co/${encodeURIComponent(b.token)}`;
    } else {
      const data = await call(ctx, 'Ashby', `https://api.ashbyhq.com/posting-api/job-board/${encodeURIComponent(b.token)}`);
      jobs = (Array.isArray(data?.jobs) ? data.jobs : []).filter((j: any) => j.isListed !== false)
        .map((j: any) => ({ title: s(j.title, 120), url: s(j.jobUrl, 500), location: s(j.location, 80), posted: j.publishedAt || null }));
      board = `https://jobs.ashbyhq.com/${encodeURIComponent(b.token)}`;
    }
    if (company === b.token) company = title(b.token.replace(/[-_]+/g, ' '));
    const recent = jobs.filter((j) => j.posted && Date.now() - Date.parse(j.posted) < 30 * 864e5).length;
    const sample = Array.from(new Set(jobs.map((j) => j.title).filter(Boolean))).slice(0, 5).join(', ');
    const today = new Date().toISOString().slice(0, 10);
    out.push({
      external_id: `jobs:${b.provider}:${b.token.toLowerCase()}`, company, website: b.domain || undefined, link: board,
      signal: `Hiring: ${jobs.length} open roles${recent ? `, ${recent} posted in the last 30 days` : ''}${sample ? `. ${sample}` : ''}`.slice(0, 1000),
      evidence: [{ kind: 'hiring', summary: `${today}: ${jobs.length} open roles on ${b.provider}${recent ? ` (${recent} new this month)` : ''}${sample ? `, such as ${sample}` : ''}`.slice(0, 1000),
        url: board, data: { open: jobs.length, recent, jobs: jobs.slice(0, 15) } }]
    });
  }
  return { prospects: out };
}

// ---------- Enrichment ----------

async function apollo(ctx: Ctx, input: Input): Promise<Result> {
  // UNVERIFIED: endpoint and fields from Apollo's public docs, not checked against a live account
  const key = keyOf(ctx, 'Apollo');
  const domain = domainOf(input.domain);
  const data = await call(ctx, 'Apollo', 'https://api.apollo.io/api/v1/mixed_people/search', {
    method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Api-Key': key, 'Cache-Control': 'no-cache' },
    body: JSON.stringify({ q_organization_domains_list: [domain], page: 1, per_page: ctx.limit })
  });
  const people: any[] = Array.isArray(data?.people) ? data.people : [];
  const rows: Contact[] = people.map((p) => ({
    email: s(p.email, 254), name: s(p.name || [p.first_name, p.last_name].filter(Boolean).join(' '), 200) || null, title: s(p.title, 200) || null,
    verify_status: p.email_status === 'verified' ? 'valid' : null
  })).filter((r) => r.email && !/email_not_unlocked/i.test(r.email));
  return { prospects: [], contacts: { domain, company: s(people[0]?.organization?.name, 200) || null, rows } };
}

async function snov(ctx: Ctx, input: Input): Promise<Result> {
  // UNVERIFIED: Snov.io v1 OAuth + v2 domain emails, from their public docs
  const secret = keyOf(ctx, 'Snov.io');
  const [clientId, clientSecret] = secret.split(':');
  if (!clientId || !clientSecret) throw new RouteError('Save the Snov.io key as client-id:client-secret');
  const domain = domainOf(input.domain);
  const token = await call(ctx, 'Snov.io', 'https://api.snov.io/v1/oauth/access_token', {
    method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'client_credentials', client_id: clientId, client_secret: clientSecret }).toString()
  });
  if (!token?.access_token) throw new RouteError('Snov.io didn’t accept the client ID and secret');
  const data = await call(ctx, 'Snov.io', 'https://api.snov.io/v2/domain-emails-with-info', {
    method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token.access_token}` },
    body: JSON.stringify({ domain, type: 'personal', limit: ctx.limit })
  });
  const emails: any[] = Array.isArray(data?.emails) ? data.emails : [];
  const rows: Contact[] = emails.map((e) => ({
    email: s(e.email, 254), name: [e.firstName, e.lastName].filter(Boolean).join(' ') || null, title: s(e.position, 200) || null,
    verify_status: e.status === 'verified' || e.emailStatus === 'valid' ? 'valid' : null
  })).filter((r) => r.email);
  return { prospects: [], contacts: { domain, company: s(data?.companyName, 200) || null, rows } };
}

async function dropcontact(ctx: Ctx, input: Input): Promise<Result> {
  // UNVERIFIED: Dropcontact batch API (submit, then poll), from their public docs
  const key = keyOf(ctx, 'Dropcontact');
  const first = need(input.first_name, 'a first name');
  const last = need(input.last_name, 'a last name');
  const domain = domainOf(input.domain);
  const submit = await call(ctx, 'Dropcontact', 'https://api.dropcontact.io/batch', {
    method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Access-Token': key },
    body: JSON.stringify({ data: [{ first_name: first, last_name: last, website: domain }], siren: false, language: 'en' })
  });
  const id = s(submit?.request_id, 100);
  if (!id) throw new RouteError(s(submit?.reason, 200) || 'Dropcontact didn’t accept the request');
  let result: any = null;
  for (let i = 0; i < 4 && !result; i++) {
    await new Promise((r) => setTimeout(r, 3000));
    const poll = await call(ctx, 'Dropcontact', `https://api.dropcontact.io/batch/${encodeURIComponent(id)}`, { headers: { 'X-Access-Token': key } });
    if (poll?.success && Array.isArray(poll.data)) result = poll.data[0] || {};
  }
  if (!result) throw new RouteError('Dropcontact is still working on it. Try again in a minute.', 409);
  const emails: any[] = Array.isArray(result.email) ? result.email : [];
  const rows: Contact[] = emails.map((e) => ({
    email: s(e.email, 254), name: `${first} ${last}`, title: s(result.job, 200) || null,
    verify_status: /nominative@pro/i.test(String(e.qualification || '')) ? 'valid' : null
  })).filter((r) => r.email);
  return { prospects: [], contacts: { domain, company: s(result.company, 200) || null, rows } };
}

export async function runAdapter(code: SourceCode, ctx: Ctx, input: Input, test: boolean): Promise<Result & { check?: Evidence }> {
  switch (code) {
    case 'companies_house': return companiesHouse(ctx, input);
    case 'opencorporates': return openCorporates(ctx, input);
    case 'sec_edgar': return secEdgar(ctx, input);
    case 'eu_vies': return vies(ctx, input);
    case 'google_places': return googlePlaces(ctx, input);
    case 'osm_overpass': return overpass(ctx, input);
    case 'news_rss': return newsRss(ctx, input);
    case 'job_boards': return jobBoards(ctx, input, test);
    case 'apollo': return apollo(ctx, input);
    case 'snov': return snov(ctx, input);
    case 'dropcontact': return dropcontact(ctx, input);
    default: throw new RouteError('Unknown source');
  }
}

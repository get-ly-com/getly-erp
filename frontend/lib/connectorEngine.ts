// Server only. Runs a ConnectorSpec: signs in, walks the pages, maps each record to an import row.
// Nothing is written here; the rows go to the same dry run as a file import.
import { createHash, randomBytes } from 'crypto';
import type { SupabaseClient } from '@supabase/supabase-js';
import type { ImportKind } from './connectors';
import { ConnectorSpec, KindSpec, fill, get, pick } from './connectorSpec';
import { SPECS } from './connectorSpecs';
import { RouteError, call } from './serverDb';

const MAX_PAGES = 50;
const MAX_ROWS = 10000;

export const specFor = (code: string) => {
  const spec = SPECS.find((s) => s.code === code);
  if (!spec) throw new RouteError('Connector not found');
  return spec;
};

const vars = (settings: Record<string, any>, account?: string | null) => {
  const out: Record<string, string> = {};
  for (const [k, v] of Object.entries(settings || {})) if (v != null && typeof v !== 'object') out[k] = String(v);
  if (account) out.account = account;
  return out;
};

const deep = (value: any, v: Record<string, string>): any => {
  if (typeof value === 'string') return fill(value, v);
  if (Array.isArray(value)) return value.map((x) => deep(x, v));
  if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).map(([k, x]) => [k, deep(x, v)]));
  return value;
};

async function readJson(response: Response, who: string) {
  const text = await response.text();
  let body: any = null;
  try { body = text ? JSON.parse(text) : null; } catch { body = null; }
  if (!response.ok) {
    const reason = body?.error_description || body?.error?.message || body?.message || body?.Message || body?.error || body?.detail || text.slice(0, 160) || response.statusText;
    throw new RouteError(`${who} said no (${response.status}${reason ? `: ${String(typeof reason === 'string' ? reason : JSON.stringify(reason)).slice(0, 180)}` : ''})`, 502);
  }
  return body;
}

// ---------------------------------------------------------------- OAuth

export const pkcePair = () => {
  const verifier = randomBytes(32).toString('base64url');
  return { verifier, challenge: createHash('sha256').update(verifier).digest('base64url') };
};

export function specAuthorizeUrl(spec: ConnectorSpec, settings: Record<string, any>, state: string, redirect: string, challenge?: string) {
  if (spec.auth.type !== 'oauth2') throw new RouteError(`${spec.name} connects with a key, not a sign-in`);
  const v = vars(settings);
  const url = new URL(fill(spec.auth.authorize, v));
  url.searchParams.set('response_type', 'code');
  url.searchParams.set('client_id', String(settings.client_id || ''));
  url.searchParams.set('redirect_uri', redirect);
  url.searchParams.set('state', state);
  if (spec.auth.scopes) url.searchParams.set('scope', fill(spec.auth.scopes, v));
  for (const [k, val] of Object.entries(spec.auth.extraAuthorize || {})) url.searchParams.set(k, fill(val, v));
  if (spec.auth.pkce && challenge) { url.searchParams.set('code_challenge', challenge); url.searchParams.set('code_challenge_method', 'S256'); }
  return url.toString();
}

async function tokenRequest(spec: ConnectorSpec, settings: Record<string, any>, secret: string, params: Record<string, string>) {
  if (spec.auth.type !== 'oauth2') throw new RouteError('Not a sign-in connector');
  const v = vars(settings);
  const body = new URLSearchParams(params);
  const headers: Record<string, string> = { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' };
  if ((spec.auth.tokenAuth || 'body') === 'basic') headers.Authorization = `Basic ${Buffer.from(`${settings.client_id}:${secret}`).toString('base64')}`;
  else { body.set('client_id', String(settings.client_id || '')); body.set('client_secret', secret); }
  return readJson(await fetch(fill(spec.auth.token, v), { method: 'POST', headers, body, signal: AbortSignal.timeout(20000) }), spec.name);
}

export async function specExchange(spec: ConnectorSpec, settings: Record<string, any>, secret: string, code: string, redirect: string, verifier?: string) {
  const params: Record<string, string> = { grant_type: 'authorization_code', code, redirect_uri: redirect };
  if (verifier) params.code_verifier = verifier;
  return tokenRequest(spec, settings, secret, params);
}

// Which account/organisation the sign-in reached, when the API needs it in every call
export async function specAccount(spec: ConnectorSpec, settings: Record<string, any>, token: string) {
  if (spec.auth.type !== 'oauth2' || !spec.auth.accountFrom) return { id: '', name: '' };
  const from = spec.auth.accountFrom;
  const v = vars(settings);
  const body = await readJson(await fetch(fill(from.url, v), {
    headers: { Authorization: `Bearer ${token}`, Accept: 'application/json', ...deep(from.headers || {}, v) }, signal: AbortSignal.timeout(20000)
  }), spec.name);
  const id = pick(body, from.path);
  if (!id) throw new RouteError(`${spec.name} didn’t say which organisation to use. Connect again.`, 502);
  return { id, name: from.namePath ? pick(body, from.namePath) : '' };
}

async function oauthToken(db: SupabaseClient, tenant: string, spec: ConnectorSpec, creds: any) {
  const tokens = creds.tokens || {};
  const expires = creds.expires_at ? new Date(creds.expires_at).getTime() : 0;
  if (tokens.access_token && (!expires || expires - Date.now() > 120000)) return tokens.access_token as string;
  if (!tokens.refresh_token) throw new RouteError(`${spec.name} sign-in has run out. Connect again.`, 502);
  const fresh = await tokenRequest(spec, creds.settings || {}, creds.client_secret, { grant_type: 'refresh_token', refresh_token: tokens.refresh_token });
  const merged = { ...tokens, ...fresh };
  await call(db, 'save_tokens', {
    p_tenant: tenant, p_provider: spec.code, p_tokens: merged,
    p_expires_at: new Date(Date.now() + Number(fresh.expires_in || 3600) * 1000).toISOString()
  });
  return merged.access_token as string;
}

// ---------------------------------------------------------------- calls

type Session = { headers: Record<string, string>; base: string; v: Record<string, string>; cookie?: string };

async function session(db: SupabaseClient, tenant: string, spec: ConnectorSpec, creds: any): Promise<Session> {
  const settings = creds.settings || {};
  const v = vars(settings, creds.external_id);
  const base = fill(spec.base, v).replace(/\/+$/, '');
  const headers: Record<string, string> = { Accept: 'application/json', ...deep(spec.headers || {}, v) };
  const secret = String(creds.client_secret || '');
  if (spec.auth.type === 'oauth2') headers.Authorization = `Bearer ${await oauthToken(db, tenant, spec, creds)}`;
  else if (spec.auth.type === 'apikey') headers[spec.auth.header] = fill(spec.auth.value, { ...v, secret });
  else if (spec.auth.type === 'basic') headers.Authorization = `Basic ${Buffer.from(`${settings[spec.auth.userField] || ''}:${secret}`).toString('base64')}`;
  else if (spec.auth.type === 'sapb1') {
    const response = await fetch(`${base}/Login`, {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ CompanyDB: settings.company_db, UserName: settings.username, Password: secret }), signal: AbortSignal.timeout(20000)
    });
    await readJson(response, spec.name);
    const cookies = (response.headers.get('set-cookie') || '').split(/,(?=\s*\w+=)/).map((c) => c.split(';')[0].trim()).filter(Boolean);
    return { headers, base, v, cookie: cookies.join('; ') };
  }
  return { headers, base, v };
}

const nextFromLinkHeader = (header: string | null) => {
  const m = (header || '').split(',').map((p) => p.trim()).find((p) => /rel="?next"?/.test(p));
  return m ? m.slice(m.indexOf('<') + 1, m.indexOf('>')) : '';
};

async function fetchList(spec: ConnectorSpec, s: Session, k: KindSpec) {
  const out: any[] = [];
  const paging = k.paging || { type: 'none' };
  let url = '';
  let pageNo = paging.type === 'page' ? (paging.start ?? 1) : 0;
  let offset = 0;
  let cursor = '';
  for (let n = 0; n < MAX_PAGES && out.length < MAX_ROWS; n += 1) {
    if (!url || paging.type === 'page' || paging.type === 'offset' || paging.type === 'cursor' || paging.type === 'odataSkip') {
      const u = new URL(`${s.base}${fill(k.path, s.v)}`);
      for (const [q, val] of Object.entries(k.query || {})) u.searchParams.set(q, fill(val, s.v));
      if (paging.type === 'page') { u.searchParams.set(paging.param, String(pageNo)); if (paging.sizeParam) u.searchParams.set(paging.sizeParam, String(paging.size)); }
      if (paging.type === 'offset') { u.searchParams.set(paging.param, String(offset)); u.searchParams.set(paging.sizeParam, String(paging.size)); }
      if (paging.type === 'cursor') { if (cursor) u.searchParams.set(paging.param, cursor); if (paging.sizeParam && paging.size) u.searchParams.set(paging.sizeParam, String(paging.size)); }
      if (paging.type === 'odataSkip') { u.searchParams.set('$top', String(paging.size)); u.searchParams.set('$skip', String(offset)); }
      if (!url || paging.type !== 'link') url = u.toString();
    }
    const init: RequestInit = { method: k.method || 'GET', headers: { ...s.headers, ...(s.cookie ? { Cookie: s.cookie } : {}) }, signal: AbortSignal.timeout(25000) };
    if (k.method === 'POST') {
      (init.headers as any)['Content-Type'] = 'application/json';
      let body = deep(k.body ?? {}, s.v);
      if (paging.type === 'offset' && body && typeof body === 'object') body = { ...body };
      init.body = JSON.stringify(body);
    }
    const response = await fetch(url, init);
    const body = await readJson(response, spec.name);
    const list = get(body, k.list);
    const items = Array.isArray(list) ? list : [];
    out.push(...items);
    if (!items.length) break;
    if (paging.type === 'none') break;
    if (paging.type === 'page') {
      if (paging.hasMorePath ? !get(body, paging.hasMorePath) : items.length < paging.size) break;
      pageNo += 1;
    } else if (paging.type === 'offset') {
      offset += items.length;
      const total = paging.totalPath ? Number(get(body, paging.totalPath)) : NaN;
      if ((Number.isFinite(total) && offset >= total) || items.length < paging.size) break;
    } else if (paging.type === 'odataSkip') {
      offset += items.length;
      if (items.length < paging.size) break;
    } else if (paging.type === 'cursor') {
      cursor = String(get(body, paging.nextPath) || '');
      if (!cursor) break;
    } else if (paging.type === 'link') {
      const next = String(get(body, paging.nextPath) || '');
      if (!next) break;
      url = next.startsWith('http') ? next : `${s.base}${next.startsWith('/') ? '' : '/'}${next}`;
    } else if (paging.type === 'linkHeader') {
      const next = nextFromLinkHeader(response.headers.get('link'));
      if (!next) break;
      url = next;
    }
  }
  return out.slice(0, MAX_ROWS);
}

// Odoo: JSON-RPC search_read through /jsonrpc with the API key as password
async function fetchOdoo(spec: ConnectorSpec, creds: any, k: KindSpec) {
  const settings = creds.settings || {};
  const base = fill(spec.base, vars(settings)).replace(/\/+$/, '');
  const rpc = async (service: string, method: string, args: any[]) => readJson(await fetch(`${base}/jsonrpc`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', method: 'call', params: { service, method, args }, id: Date.now() }), signal: AbortSignal.timeout(25000)
  }), spec.name);
  const login = await rpc('common', 'login', [settings.database, settings.username, creds.client_secret]);
  if (login?.error) throw new RouteError(`Odoo said no: ${login.error.data?.message || login.error.message}`, 502);
  const uid = login?.result;
  if (!uid) throw new RouteError('Odoo didn’t accept that login and API key', 502);
  const out: any[] = [];
  for (let offset = 0; offset < MAX_ROWS; offset += 500) {
    const r = await rpc('object', 'execute_kw', [settings.database, uid, creds.client_secret, k.model, 'search_read', [k.domain || []], { fields: k.fields, limit: 500, offset }]);
    if (r?.error) throw new RouteError(`Odoo said no: ${r.error.data?.message || r.error.message}`, 502);
    const items = r?.result || [];
    out.push(...items);
    if (items.length < 500) break;
  }
  return out;
}

const keep = (record: any, k: KindSpec) => (k.where || []).every((w) => {
  const val = get(record, w.path);
  if (w.op === 'eq') return String(val) === String(w.value);
  if (w.op === 'ne') return String(val) !== String(w.value);
  if (w.op === 'gt') return Number(val) > Number(w.value);
  if (w.op === 'in') return (w.value || []).map(String).includes(String(val));
  return Boolean(val) && val !== 'false';
});

const MONEY = new Set(['price', 'unit_cost', 'amount', 'debit', 'credit']);

// Records -> import rows (same shape as the file import)
export function toRows(spec: ConnectorSpec, kind: ImportKind, records: any[]) {
  const k = spec.kinds[kind];
  if (!k) return [];
  return records.filter((r) => keep(r, k)).map((r) => {
    const row: Record<string, string> = { external_ref: `${spec.code}-${pick(r, k.id)}` };
    for (const [field, how] of Object.entries(k.map)) {
      let value = pick(r, how);
      if (value && MONEY.has(field) && k.money?.divideBy) value = String(Number(value) / k.money.divideBy);
      if (value && field.endsWith('date')) value = value.slice(0, 10);
      if (value && field === 'quantity') value = String(Math.max(0, Math.round(Number(value) || 0)));
      row[field] = value;
    }
    return row;
  });
}

export async function specFetch(db: SupabaseClient, tenant: string, spec: ConnectorSpec, kind: ImportKind) {
  const k = spec.kinds[kind];
  if (!k) throw new RouteError(`${spec.name} can’t send that kind of record`);
  const creds = await call<any>(db, 'connector_credentials', { p_tenant: tenant, p_provider: spec.code });
  const records = spec.auth.type === 'odoo' ? await fetchOdoo(spec, creds, k) : await fetchList(spec, await session(db, tenant, spec, creds), k);
  return toRows(spec, kind, records);
}

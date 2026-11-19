// Server only: pushes behavioural segments to each company's own ad accounts.
// Every platform gets SHA-256 hashed identifiers; plain emails never reach this file (the database
// hashes them), and phones are hashed here because each platform normalises them differently.
// Keys come from Vault through marketing.ad_srv_* and are never sent to the browser.
import { createHash, createHmac, randomBytes } from 'node:crypto';
import { GRAPH_VERSION } from './waServer';

export type Platform = 'meta' | 'google' | 'tiktok' | 'snapchat' | 'x' | 'linkedin' | 'amazon';
export type Connection = { platform: Platform; account_id: string; config: Record<string, string>; secrets: Record<string, string> };
export type Person = { e: string | null; p: string | null };
export type SyncOut = { remoteId: string; uploaded: number };

export class PlatformError extends Error {
  constructor(message: string, public status = 0) { super(message); }
}

const sha = (v: string) => createHash('sha256').update(v, 'utf8').digest('hex');
const phoneHash = (digits: string, plus: boolean) => sha(plus ? `+${digits}` : digits);
const chunks = <T,>(list: T[], size: number) => Array.from({ length: Math.ceil(list.length / size) }, (_, i) => list.slice(i * size, i * size + size));
const need = (c: Connection, ...keys: string[]) => {
  const missing = keys.filter((k) => !(c.secrets[k] || c.config[k]));
  if (missing.length) throw new PlatformError(`Missing ${missing.join(', ')}. Add it under Connect.`);
};

// One request with a timeout and a readable error from whatever shape the platform answers with
async function call(url: string, init: RequestInit & { what: string }): Promise<{ body: any; headers: Headers }> {
  let res: Response;
  try {
    res = await fetch(url, { ...init, signal: AbortSignal.timeout(25000) });
  } catch (err: any) {
    throw new PlatformError(`Could not reach ${init.what}: ${err?.message || 'no answer'}`);
  }
  const text = await res.text();
  let body: any = null;
  try { body = text ? JSON.parse(text) : null; } catch { body = text; }
  // TikTok answers HTTP 200 with a code inside
  const tiktokFail = body && typeof body === 'object' && typeof body.code === 'number' && body.code !== 0 && 'request_id' in body;
  if (!res.ok || tiktokFail) {
    const msg = body?.error?.message || body?.error?.error_user_msg || body?.error_description || body?.message
      || body?.errors?.[0]?.message || body?.request_status_reason || body?.details || (typeof body === 'string' ? body.slice(0, 200) : '')
      || `HTTP ${res.status}`;
    throw new PlatformError(`${init.what}: ${String(msg).slice(0, 400)}`, res.status);
  }
  return { body, headers: res.headers };
}
const json = (method: string, headers: Record<string, string>, body?: unknown) =>
  ({ method, headers: { 'Content-Type': 'application/json', ...headers }, body: body === undefined ? undefined : JSON.stringify(body) });

// OAuth refresh-token exchange (Google, Snapchat, Amazon, LinkedIn)
async function refresh(url: string, c: Connection, what: string) {
  need(c, 'client_id', 'client_secret', 'refresh_token');
  const form = new URLSearchParams({ grant_type: 'refresh_token', refresh_token: c.secrets.refresh_token, client_id: c.secrets.client_id, client_secret: c.secrets.client_secret });
  const { body } = await call(url, { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body: form.toString(), what });
  if (!body?.access_token) throw new PlatformError(`${what}: no access token came back`);
  return String(body.access_token);
}

/* ---------------- Meta (Facebook and Instagram) Custom Audiences ---------------- */
const META = `https://graph.facebook.com/${GRAPH_VERSION}`;
const metaAct = (c: Connection) => `act_${c.account_id.replace(/^act_/, '')}`;
const meta = {
  async check(c: Connection) {
    need(c, 'access_token');
    const { body } = await call(`${META}/${metaAct(c)}?fields=name,account_status&access_token=${encodeURIComponent(c.secrets.access_token)}`, { what: 'Meta' });
    return String(body?.name || metaAct(c));
  },
  async sync(c: Connection, name: string, people: Person[], remoteId: string | null): Promise<SyncOut> {
    need(c, 'access_token');
    const token = encodeURIComponent(c.secrets.access_token);
    let id = remoteId;
    if (!id) {
      const { body } = await call(`${META}/${metaAct(c)}/customaudiences?access_token=${token}`, { ...json('POST', {}, {
        name, subtype: 'CUSTOM', customer_file_source: 'USER_PROVIDED_ONLY', description: 'Synced from Get-ly'
      }), what: 'Meta (new audience)' });
      id = String(body.id);
    }
    let uploaded = 0;
    for (const part of chunks(people, 10000)) {
      const data = part.map((x) => [x.e || '', x.p ? phoneHash(x.p, false) : '']);
      await call(`${META}/${id}/users?access_token=${token}`, { ...json('POST', {}, { payload: { schema: ['EMAIL_SHA256', 'PHONE_SHA256'], data } }), what: 'Meta (add people)' });
      uploaded += part.length;
    }
    return { remoteId: id, uploaded };
  }
};

/* ---------------- Google Ads Customer Match ---------------- */
const GOOGLE = 'https://googleads.googleapis.com/v23';
const googleHeaders = async (c: Connection) => {
  need(c, 'developer_token');
  const token = await refresh('https://oauth2.googleapis.com/token', c, 'Google sign-in');
  const h: Record<string, string> = { Authorization: `Bearer ${token}`, 'developer-token': c.secrets.developer_token };
  if (c.config.login_customer_id) h['login-customer-id'] = c.config.login_customer_id.replace(/-/g, '');
  return h;
};
const gcid = (c: Connection) => c.account_id.replace(/-/g, '');
const google = {
  async check(c: Connection) {
    const h = await googleHeaders(c);
    const { body } = await call(`${GOOGLE}/customers/${gcid(c)}/googleAds:search`, { ...json('POST', h, { query: 'SELECT customer.descriptive_name FROM customer LIMIT 1' }), what: 'Google Ads' });
    return String(body?.results?.[0]?.customer?.descriptiveName || gcid(c));
  },
  async sync(c: Connection, name: string, people: Person[], remoteId: string | null): Promise<SyncOut> {
    const h = await googleHeaders(c);
    let list = remoteId;
    if (!list) {
      const { body } = await call(`${GOOGLE}/customers/${gcid(c)}/userLists:mutate`, { ...json('POST', h, { operations: [{ create: {
        name, description: 'Synced from Get-ly', membershipLifeSpan: 540,
        crmBasedUserList: { uploadKeyType: 'CONTACT_INFO', dataSourceType: 'FIRST_PARTY' }
      } }] }), what: 'Google Ads (new customer list)' });
      list = String(body.results[0].resourceName);
    }
    const { body: job } = await call(`${GOOGLE}/customers/${gcid(c)}/offlineUserDataJobs:create`, { ...json('POST', h, { job: {
      type: 'CUSTOMER_MATCH_USER_LIST',
      customerMatchUserListMetadata: { userList: list, consent: { adUserData: 'GRANTED', adPersonalization: 'GRANTED' } }
    } }), what: 'Google Ads (upload job)' });
    const jobName = String(job.resourceName);
    let uploaded = 0;
    for (const part of chunks(people, 10000)) {
      const operations = part.map((x) => ({ create: { userIdentifiers: [
        ...(x.e ? [{ hashedEmail: x.e }] : []), ...(x.p ? [{ hashedPhoneNumber: phoneHash(x.p, true) }] : [])
      ] } }));
      await call(`${GOOGLE}/${jobName}:addOperations`, { ...json('POST', h, { operations, enablePartialFailure: true }), what: 'Google Ads (add people)' });
      uploaded += part.length;
    }
    await call(`${GOOGLE}/${jobName}:run`, { ...json('POST', h, {}), what: 'Google Ads (run upload)' });
    return { remoteId: list, uploaded };
  }
};

/* ---------------- TikTok Custom Audiences (customer file) ---------------- */
const TIKTOK = 'https://business-api.tiktok.com/open_api/v1.3';
const tiktok = {
  async check(c: Connection) {
    need(c, 'access_token');
    const { body } = await call(`${TIKTOK}/advertiser/info/?advertiser_ids=${encodeURIComponent(JSON.stringify([c.account_id]))}`, { headers: { 'Access-Token': c.secrets.access_token }, what: 'TikTok' });
    return String(body?.data?.list?.[0]?.name || c.account_id);
  },
  async upload(c: Connection, lines: string[], type: 'EMAIL_SHA256' | 'PHONE_SHA256') {
    const text = lines.join('\n');
    const form = new FormData();
    form.set('advertiser_id', c.account_id);
    form.set('calculate_type', type);
    form.set('file_signature', createHash('md5').update(text).digest('hex'));
    form.set('file', new Blob([text], { type: 'text/plain' }), 'audience.txt');
    const { body } = await call(`${TIKTOK}/dmp/custom_audience/file/upload/`, { method: 'POST', headers: { 'Access-Token': c.secrets.access_token }, body: form, what: 'TikTok (file upload)' });
    return String(body.data.file_path);
  },
  async sync(c: Connection, name: string, people: Person[], remoteId: string | null): Promise<SyncOut> {
    need(c, 'access_token');
    const h = { 'Access-Token': c.secrets.access_token };
    const emails = people.map((x) => x.e).filter(Boolean) as string[];
    const phones = people.filter((x) => x.p).map((x) => phoneHash(x.p as string, false));
    const files: { path: string; type: 'EMAIL_SHA256' | 'PHONE_SHA256' }[] = [];
    if (emails.length) files.push({ path: await tiktok.upload(c, emails, 'EMAIL_SHA256'), type: 'EMAIL_SHA256' });
    if (phones.length) files.push({ path: await tiktok.upload(c, phones, 'PHONE_SHA256'), type: 'PHONE_SHA256' });
    if (!files.length) return { remoteId: remoteId || '', uploaded: 0 };
    let id = remoteId;
    for (const f of files) {
      if (!id) {
        const { body } = await call(`${TIKTOK}/dmp/custom_audience/create/`, { ...json('POST', h, {
          advertiser_id: c.account_id, custom_audience_name: name, file_paths: [f.path], calculate_type: f.type
        }), what: 'TikTok (new audience)' });
        id = String(body.data.custom_audience_id);
      } else {
        await call(`${TIKTOK}/dmp/custom_audience/update/`, { ...json('POST', h, {
          advertiser_id: c.account_id, custom_audience_id: id, action: 'APPEND', file_paths: [f.path]
        }), what: 'TikTok (add to audience)' });
      }
    }
    return { remoteId: id as string, uploaded: people.length };
  }
};

/* ---------------- Snapchat Audience Match ---------------- */
const SNAP = 'https://adsapi.snapchat.com/v1';
const snapToken = (c: Connection) => refresh('https://accounts.snapchat.com/login/oauth2/access_token', c, 'Snapchat sign-in');
const snapchat = {
  async check(c: Connection) {
    const t = await snapToken(c);
    const { body } = await call(`${SNAP}/adaccounts/${c.account_id}`, { headers: { Authorization: `Bearer ${t}` }, what: 'Snapchat' });
    return String(body?.adaccounts?.[0]?.adaccount?.name || c.account_id);
  },
  async sync(c: Connection, name: string, people: Person[], remoteId: string | null): Promise<SyncOut> {
    const h = { Authorization: `Bearer ${await snapToken(c)}` };
    let id = remoteId;
    if (!id) {
      const { body } = await call(`${SNAP}/adaccounts/${c.account_id}/segments`, { ...json('POST', h, { segments: [{
        name, description: 'Synced from Get-ly', source_type: 'FIRST_PARTY', retention_in_days: 180, ad_account_id: c.account_id
      }] }), what: 'Snapchat (new audience)' });
      id = String(body.segments[0].segment.id);
    }
    const emails = people.map((x) => x.e).filter(Boolean) as string[];
    const phones = people.filter((x) => x.p).map((x) => phoneHash(x.p as string, false));
    for (const [schema, list] of [['EMAIL_SHA256', emails], ['PHONE_SHA256', phones]] as const) {
      for (const part of chunks(list, 100000)) {
        await call(`${SNAP}/segments/${id}/users`, { ...json('POST', h, { users: [{ schema: [schema], data: part.map((v) => [v]) }] }), what: 'Snapchat (add people)' });
      }
    }
    return { remoteId: id, uploaded: people.length };
  }
};

/* ---------------- X (Twitter) Ads Custom Audiences, OAuth 1.0a ---------------- */
const XADS = 'https://ads-api.x.com/12';
const pct = (s: string) => encodeURIComponent(s).replace(/[!'()*]/g, (ch) => `%${ch.charCodeAt(0).toString(16).toUpperCase()}`);
function oauth1(c: Connection, method: string, url: string, query: Record<string, string> = {}) {
  need(c, 'consumer_key', 'consumer_secret', 'access_token', 'access_secret');
  const o: Record<string, string> = {
    oauth_consumer_key: c.secrets.consumer_key, oauth_nonce: randomBytes(16).toString('hex'), oauth_signature_method: 'HMAC-SHA1',
    oauth_timestamp: String(Math.floor(Date.now() / 1000)), oauth_token: c.secrets.access_token, oauth_version: '1.0'
  };
  const all = { ...query, ...o };
  const params = Object.keys(all).sort().map((k) => `${pct(k)}=${pct(all[k])}`).join('&');
  const base = `${method.toUpperCase()}&${pct(url)}&${pct(params)}`;
  o.oauth_signature = createHmac('sha1', `${pct(c.secrets.consumer_secret)}&${pct(c.secrets.access_secret)}`).update(base).digest('base64');
  return 'OAuth ' + Object.keys(o).sort().map((k) => `${pct(k)}="${pct(o[k])}"`).join(', ');
}
const xcall = (c: Connection, method: string, path: string, query: Record<string, string> = {}, body?: unknown, what = 'X') => {
  const url = `${XADS}${path}`;
  const qs = Object.keys(query).length ? `?${new URLSearchParams(query)}` : '';
  return call(url + qs, { ...json(method, { Authorization: oauth1(c, method, url, query) }, body), what });
};
const x = {
  async check(c: Connection) {
    const { body } = await xcall(c, 'GET', `/accounts/${c.account_id}`);
    return String(body?.data?.name || c.account_id);
  },
  async sync(c: Connection, name: string, people: Person[], remoteId: string | null): Promise<SyncOut> {
    let id = remoteId;
    if (!id) {
      const { body } = await xcall(c, 'POST', `/accounts/${c.account_id}/custom_audiences`, { name }, undefined, 'X (new audience)');
      id = String(body.data.id);
    }
    for (const part of chunks(people, 2500)) {
      const users = part.map((p) => ({ ...(p.e ? { email: [p.e] } : {}), ...(p.p ? { phone_number: [phoneHash(p.p, false)] } : {}) }));
      await xcall(c, 'POST', `/accounts/${c.account_id}/custom_audiences/${id}/users`, {}, [{ operation_type: 'Update', params: { users } }], 'X (add people)');
    }
    return { remoteId: id, uploaded: people.length };
  }
};

/* ---------------- LinkedIn Matched Audiences (DMP segments) ---------------- */
const LI = 'https://api.linkedin.com/rest';
const liHeaders = async (c: Connection) => {
  const token = c.secrets.refresh_token && c.secrets.client_id
    ? await refresh('https://www.linkedin.com/oauth/v2/accessToken', c, 'LinkedIn sign-in')
    : (need(c, 'access_token'), c.secrets.access_token);
  return { Authorization: `Bearer ${token}`, 'LinkedIn-Version': '202505', 'X-Restli-Protocol-Version': '2.0.0' };
};
const linkedin = {
  async check(c: Connection) {
    const { body } = await call(`${LI}/adAccounts/${c.account_id}`, { headers: await liHeaders(c), what: 'LinkedIn' });
    return String(body?.name || c.account_id);
  },
  async sync(c: Connection, name: string, people: Person[], remoteId: string | null): Promise<SyncOut> {
    const h = await liHeaders(c);
    let id = remoteId;
    if (!id) {
      const { headers } = await call(`${LI}/dmpSegments`, { ...json('POST', h, {
        name, sourcePlatform: 'LIST_UPLOAD', account: `urn:li:sponsoredAccount:${c.account_id}`, type: 'USER',
        destinations: [{ destination: 'LINKEDIN' }]
      }), what: 'LinkedIn (new audience)' });
      id = String(headers.get('x-restli-id') || headers.get('x-linkedin-id') || '');
      if (!id) throw new PlatformError('LinkedIn made the audience but didn’t say its id');
    }
    const emails = people.map((p) => p.e).filter(Boolean) as string[];
    for (const part of chunks(emails, 5000)) {
      await call(`${LI}/dmpSegments/${encodeURIComponent(id)}/users`, { ...json('POST', { ...h, 'X-RestLi-Method': 'BATCH_CREATE' }, {
        elements: part.map((v) => ({ action: 'ADD', userIds: [{ idType: 'SHA256_EMAIL', idValue: v }] }))
      }), what: 'LinkedIn (add people)' });
    }
    return { remoteId: id, uploaded: emails.length };
  }
};

/* ---------------- Amazon Ads (DSP hashed records) ---------------- */
const AMAZON_HOST: Record<string, string> = { na: 'https://advertising-api.amazon.com', eu: 'https://advertising-api-eu.amazon.com', fe: 'https://advertising-api-fe.amazon.com' };
const amazonHeaders = async (c: Connection) => ({
  Authorization: `Bearer ${await refresh('https://api.amazon.com/auth/o2/token', c, 'Amazon sign-in')}`,
  'Amazon-Advertising-API-ClientId': c.secrets.client_id,
  'Amazon-Advertising-API-Scope': c.account_id
});
const amazonBase = (c: Connection) => AMAZON_HOST[c.config.region || 'na'] || AMAZON_HOST.na;
const amazon = {
  async check(c: Connection) {
    const { body } = await call(`${amazonBase(c)}/v2/profiles`, { headers: await amazonHeaders(c), what: 'Amazon Ads' });
    const mine = Array.isArray(body) ? body.find((p: any) => String(p.profileId) === c.account_id) : null;
    if (!mine) throw new PlatformError('Amazon Ads: these keys work, but the profile ID isn’t one of theirs');
    return String(mine.accountInfo?.name || c.account_id);
  },
  async sync(c: Connection, _name: string, people: Person[], remoteId: string | null): Promise<SyncOut> {
    // Amazon makes the audience itself from the records: one stable id per person, hashed
    need(c, 'audience_id');
    const h = await amazonHeaders(c);
    let uploaded = 0;
    for (const part of chunks(people, 10000)) {
      const records = part.map((p) => ({
        externalId: sha(`${p.e || ''}|${p.p || ''}`).slice(0, 32), countryCode: c.config.country || 'US', action: 'CREATE',
        hashedPII: [{ ...(p.e ? { email: p.e } : {}), ...(p.p ? { phone: phoneHash(p.p, false) } : {}) }]
      }));
      await call(`${amazonBase(c)}/dp/records/hashed/`, { ...json('POST', h, { records, audienceId: c.config.audience_id }), what: 'Amazon Ads (add people)' });
      uploaded += part.length;
    }
    return { remoteId: remoteId || c.config.audience_id, uploaded };
  }
};

export const PLATFORMS: Record<Platform, { check: (c: Connection) => Promise<string>; sync: (c: Connection, name: string, people: Person[], remoteId: string | null) => Promise<SyncOut> }> =
  { meta, google, tiktok, snapchat, x, linkedin, amazon };

// Connectors to UAE accredited e-invoicing service providers (ASPs), corner 2 and corner 3 of the five-corner model.
// Server only (pages/api/einvoice/uae.ts). Get-ly signs with an ASP once; the keys below are Get-ly's platform keys,
// set as server environment variables, never stored per company and never sent to the browser. Each company only
// stores its participant id at the ASP (einvoice.uae_profiles.asp_participant).
//
// Every adapter has the same shape (AspAdapter): send a PINT AE XML, read its status, list received invoices.
// Built against the providers' public sandbox documentation (checked 2026-11-22); both are on the MoF list of
// accredited service providers (mof.gov.ae, updated 21 Nov 2026). Nothing here works until there is a contract and
// sandbox keys: that is the only thing blocking live use.
//
//   Flick Network   docs.flick.network/global-einvoicing/uae-einvoicing
//                   sandbox https://sb-ae-api.flick.network, header X-Flick-Auth-Key
//                   POST /v3/{participant}/documents (raw UBL 2.1), GET /v3/{participant}/documents/{id}
//                   env FLICK_AE_AUTH_KEY, optional FLICK_AE_BASE_URL (production URL comes with the contract)
//   Avalara         E-Invoicing API v1 (github.com/avadev/Avalara-SDK-PHP, docs/EInvoicing/V1/DocumentsApi.md)
//                   sandbox https://api.sbx.avalara.com/einvoicing, OAuth 2.0 client credentials from
//                   https://ai-sbx.avlr.sh/connect/token, header avalara-version
//                   POST /documents (multipart: metadata + data), GET /documents/{id}/status, GET /documents?flow=in
//                   env AVALARA_EI_CLIENT_ID, AVALARA_EI_CLIENT_SECRET, optional AVALARA_EI_ENV=production,
//                   AVALARA_EI_MANDATE (UAE mandate id; read it from GET /mandates once the account is open)

export type AspId = 'flick' | 'avalara';
export type AspStatus = 'submitted' | 'accepted' | 'rejected' | 'failed';
export type AspResult = { provider_ref: string | null; status: AspStatus; message?: string; response?: unknown };
export type AspInbound = { provider_ref: string; supplier_name?: string | null; supplier_trn?: string | null; number?: string | null;
  issue_date?: string | null; currency?: string | null; total?: number | null; xml?: string | null };
export type AspContext = { participant?: string | null; environment: 'sandbox' | 'production' };

export interface AspAdapter {
  id: AspId; name: string; env: string[]; docs: string;
  configured(): boolean;
  send(xml: string, ctx: AspContext, idempotencyKey: string): Promise<AspResult>;
  status(ref: string, ctx: AspContext): Promise<AspResult>;
  inbound(since: string | null, ctx: AspContext): Promise<AspInbound[]>;
}

export class AspError extends Error {
  status: number; detail: unknown;
  constructor(message: string, status = 502, detail: unknown = null) { super(message); this.status = status; this.detail = detail; }
}

const envOf = (k: string) => (typeof process !== 'undefined' ? process.env[k] || '' : '');

async function call(url: string, init: RequestInit & { timeout?: number } = {}): Promise<any> {
  let res: Response;
  try {
    res = await fetch(url, { ...init, signal: AbortSignal.timeout(init.timeout || 30000) });
  } catch (err: any) {
    throw new AspError(`The service provider could not be reached (${err?.name === 'TimeoutError' ? 'timed out' : err?.message || 'network error'})`);
  }
  const text = await res.text();
  let data: any = null;
  try { data = text ? JSON.parse(text) : null; } catch { data = { body: text.slice(0, 2000) }; }
  if (!res.ok) {
    const msg = data?.message || data?.error_description || data?.error?.message || data?.title || data?.error || `HTTP ${res.status}`;
    throw new AspError(`The service provider said: ${String(typeof msg === 'string' ? msg : JSON.stringify(msg)).slice(0, 300)}`, res.status >= 500 ? 502 : 400, data);
  }
  return data;
}

// Maps a provider's own status words onto ours
export function mapStatus(...values: unknown[]): AspStatus {
  const s = values.filter(Boolean).map((v) => String(v).toLowerCase()).join(' ');
  if (/(reject|fail|error|invalid|declin)/.test(s)) return 'rejected';
  if (/(accept|deliver|clear|complete|success|reported|registered|approved|valid)/.test(s)) return 'accepted';
  return 'submitted';
}

// A small reader for received PINT AE / UBL invoices (no DOM in Node): the fields the inbox list shows
export function readUbl(xml: string): Omit<AspInbound, 'provider_ref'> {
  const pick = (re: RegExp) => { const m = re.exec(xml); return m ? m[1].trim() : null; };
  const supplier = /<cac:AccountingSupplierParty>([\s\S]*?)<\/cac:AccountingSupplierParty>/.exec(xml)?.[1] || '';
  const total = /<cac:LegalMonetaryTotal>[\s\S]*?<cbc:PayableAmount[^>]*>([^<]+)</.exec(xml)?.[1];
  return {
    number: pick(/<cbc:ID>([^<]+)<\/cbc:ID>/),
    issue_date: pick(/<cbc:IssueDate>([^<]+)</),
    currency: pick(/<cbc:DocumentCurrencyCode>([^<]+)</),
    total: total != null && !Number.isNaN(Number(total)) ? Number(total) : null,
    supplier_name: /<cbc:RegistrationName>([^<]+)</.exec(supplier)?.[1] || /<cbc:Name>([^<]+)</.exec(supplier)?.[1] || null,
    supplier_trn: /<cac:PartyTaxScheme>\s*<cbc:CompanyID>([^<]+)</.exec(supplier)?.[1] || null,
    xml
  };
}

const notConfigured = (a: { name: string; env: string[] }) =>
  new AspError(`${a.name} is not connected yet. Get-ly needs a contract with ${a.name} and its keys (${a.env.join(', ')}) on the server.`, 503);

// ---------- Flick Network ----------

const flick: AspAdapter = {
  id: 'flick', name: 'Flick Network', env: ['FLICK_AE_AUTH_KEY'], docs: 'https://docs.flick.network/global-einvoicing/uae-einvoicing',
  configured: () => Boolean(envOf('FLICK_AE_AUTH_KEY')),
  async send(xml, ctx, key) {
    const base = flickBase(ctx);
    const data = await call(`${base}/v3/${encodeURIComponent(participant(ctx))}/documents`, {
      method: 'POST', body: xml,
      headers: { ...flickHeaders(), 'Content-Type': 'application/xml', 'Idempotency-Key': key }
    });
    const d = data?.data || data;
    return { provider_ref: d?.id || d?.document_id || null, status: mapStatus(d?.status, d?.exchange_status, d?.reporting_status), response: data };
  },
  async status(ref, ctx) {
    const data = await call(`${flickBase(ctx)}/v3/${encodeURIComponent(participant(ctx))}/documents/${encodeURIComponent(ref)}`, { headers: flickHeaders() });
    const d = data?.data || data;
    return { provider_ref: ref, status: mapStatus(d?.status, d?.exchange_status, d?.reporting_status), response: data,
      message: [d?.exchange_status, d?.reporting_status].filter(Boolean).join(', ') || undefined };
  },
  async inbound(since, ctx) {
    // Flick returns received documents through the same documents resource with direction=incoming
    const q = new URLSearchParams({ direction: 'incoming' });
    if (since) q.set('from', since);
    const data = await call(`${flickBase(ctx)}/v3/${encodeURIComponent(participant(ctx))}/documents?${q}`, { headers: flickHeaders() });
    const list: any[] = data?.data || data?.items || data?.documents || [];
    const out: AspInbound[] = [];
    for (const d of list.slice(0, 200)) {
      if (!d?.id) continue;
      let xml: string | null = null;
      try {
        const r = await call(`${flickBase(ctx)}/v3/${encodeURIComponent(participant(ctx))}/documents/${encodeURIComponent(d.id)}/xml-base64`, { headers: flickHeaders() });
        const b64 = r?.data?.xml || r?.xml || r?.data;
        if (typeof b64 === 'string') xml = Buffer.from(b64, 'base64').toString('utf8');
      } catch { /* list entry still recorded without XML */ }
      out.push({ ...(xml ? readUbl(xml) : {}), provider_ref: String(d.id),
        number: (xml && readUbl(xml).number) || d.document_number || null, supplier_name: (xml && readUbl(xml).supplier_name) || d.supplier_name || null });
    }
    return out;
  }
};
const flickBase = (ctx: AspContext) => {
  const custom = envOf('FLICK_AE_BASE_URL');
  if (ctx.environment === 'production' && !custom) throw new AspError('The Flick production address comes with the contract. Set FLICK_AE_BASE_URL first.', 503);
  return (custom || 'https://sb-ae-api.flick.network').replace(/\/+$/, '');
};
const flickHeaders = () => {
  if (!flick.configured()) throw notConfigured(flick);
  return { 'X-Flick-Auth-Key': envOf('FLICK_AE_AUTH_KEY'), Accept: 'application/json' };
};
const participant = (ctx: AspContext) => {
  if (!ctx.participant) throw new AspError('Add the company’s participant id from the service provider first (UAE e-invoicing setup).', 400);
  return ctx.participant;
};

// ---------- Avalara ----------

const avalaraUrls = (ctx: AspContext) => (ctx.environment === 'production' || envOf('AVALARA_EI_ENV') === 'production'
  ? { api: 'https://api.avalara.com/einvoicing', token: 'https://identity.avalara.com/connect/token' }
  : { api: 'https://api.sbx.avalara.com/einvoicing', token: 'https://ai-sbx.avlr.sh/connect/token' });
let avalaraToken: { key: string; token: string; until: number } | null = null;
async function avalaraAuth(ctx: AspContext) {
  if (!avalara.configured()) throw notConfigured(avalara);
  const urls = avalaraUrls(ctx);
  const key = `${urls.token}|${envOf('AVALARA_EI_CLIENT_ID')}`;
  if (!avalaraToken || avalaraToken.key !== key || avalaraToken.until < Date.now()) {
    const body = new URLSearchParams({ grant_type: 'client_credentials' });
    const auth = Buffer.from(`${envOf('AVALARA_EI_CLIENT_ID')}:${envOf('AVALARA_EI_CLIENT_SECRET')}`).toString('base64');
    const data = await call(urls.token, { method: 'POST', body: body.toString(),
      headers: { 'Content-Type': 'application/x-www-form-urlencoded', Authorization: `Basic ${auth}` } });
    if (!data?.access_token) throw new AspError('Avalara did not return a sign-in token');
    avalaraToken = { key, token: data.access_token, until: Date.now() + Math.max(60, (data.expires_in || 3600) - 60) * 1000 };
  }
  return { Authorization: `Bearer ${avalaraToken.token}`, 'avalara-version': '1.6', 'X-Avalara-Client': 'Get-ly ERP; 1.0', Accept: 'application/json' };
}

const avalara: AspAdapter = {
  id: 'avalara', name: 'Avalara', env: ['AVALARA_EI_CLIENT_ID', 'AVALARA_EI_CLIENT_SECRET'],
  docs: 'https://github.com/avadev/Avalara-SDK-PHP/blob/main/docs/EInvoicing/V1/DocumentsApi.md',
  configured: () => Boolean(envOf('AVALARA_EI_CLIENT_ID') && envOf('AVALARA_EI_CLIENT_SECRET')),
  async send(xml, ctx) {
    const headers = await avalaraAuth(ctx);
    const mandate = envOf('AVALARA_EI_MANDATE');
    if (!mandate) throw new AspError('Set AVALARA_EI_MANDATE to the UAE mandate id Avalara lists under GET /mandates.', 503);
    const form = new FormData();
    form.append('metadata', JSON.stringify({ workflowId: 'partner-einvoicing', dataFormat: 'ubl-invoice', dataFormatVersion: '2.1',
      countryCode: 'AE', countryMandate: mandate }));
    form.append('data', new Blob([xml], { type: 'application/xml' }), 'invoice.xml');
    const data = await call(`${avalaraUrls(ctx).api}/documents`, { method: 'POST', body: form, headers });
    return { provider_ref: data?.id || null, status: mapStatus(data?.status), response: data };
  },
  async status(ref, ctx) {
    const data = await call(`${avalaraUrls(ctx).api}/documents/${encodeURIComponent(ref)}/status`, { headers: await avalaraAuth(ctx) });
    const last = Array.isArray(data?.events) && data.events.length ? data.events[data.events.length - 1] : null;
    return { provider_ref: ref, status: mapStatus(data?.status, data?.businessStatus), response: data, message: last?.message || data?.status };
  },
  async inbound(since, ctx) {
    const headers = await avalaraAuth(ctx);
    const q = new URLSearchParams({ flow: 'in', startDate: (since || new Date(Date.now() - 30 * 864e5).toISOString()).slice(0, 19), endDate: new Date().toISOString().slice(0, 19) });
    const data = await call(`${avalaraUrls(ctx).api}/documents?${q}`, { headers });
    const list: any[] = data?.value || data?.items || [];
    const out: AspInbound[] = [];
    for (const d of list.slice(0, 200)) {
      if (!d?.id) continue;
      let xml: string | null = null;
      try {
        const res = await fetch(`${avalaraUrls(ctx).api}/documents/${encodeURIComponent(d.id)}/$download`, { headers: { ...headers, Accept: 'application/xml' }, signal: AbortSignal.timeout(30000) });
        if (res.ok) xml = await res.text();
      } catch { /* keep the summary */ }
      out.push({ ...(xml ? readUbl(xml) : {}), provider_ref: String(d.id),
        supplier_name: (xml && readUbl(xml).supplier_name) || d.supplierName || null, number: (xml && readUbl(xml).number) || d.documentNumber || null });
    }
    return out;
  }
};

export const ASPS: Record<AspId, AspAdapter> = { flick, avalara };
export const aspList = () => Object.values(ASPS).map((a) => ({ id: a.id, name: a.name, configured: a.configured(), env: a.env, docs: a.docs }));

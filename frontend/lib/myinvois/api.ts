// The LHDN MyInvois API (https://sdk.myinvois.hasil.gov.my/api/). Server only.
//   Login as Taxpayer System   POST {identity}/connect/token  (client_credentials, scope InvoicingAPI)
//   Login as Intermediary      the same, with the header onbehalfof: <taxpayer TIN>
//   Submit Documents           POST /api/v1.0/documentsubmissions/
//   Get Submission             GET  /api/v1.0/documentsubmissions/{submissionUid}?pageNo=1&pageSize=100
//   Get Document Details       GET  /api/v1.0/documents/{uuid}/details
//   Cancel Document            PUT  /api/v1.0/documents/state/{uuid}/state  {status:"cancelled", reason}
//   Validate TIN               GET  /api/v1.0/taxpayer/validate/{tin}?idType=BRN&idValue=...
// The validation link printed as the QR code is {portal}/{uuid}/share/{longId}.

export type Env = 'sandbox' | 'production';

export const HOSTS: Record<Env, { api: string; portal: string }> = {
  sandbox: { api: 'https://preprod-api.myinvois.hasil.gov.my', portal: 'https://preprod.myinvois.hasil.gov.my' },
  production: { api: 'https://api.myinvois.hasil.gov.my', portal: 'https://myinvois.hasil.gov.my' }
};

export const validationLink = (env: Env, uuid: string, longId: string) => `${HOSTS[env].portal}/${encodeURIComponent(uuid)}/share/${encodeURIComponent(longId)}`;

export type Answer = { ok: boolean; status: number; body: any; network?: string };

async function call(url: string, init: RequestInit, timeoutMs = 25000): Promise<Answer> {
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), timeoutMs);
  try {
    const res = await fetch(url, { ...init, signal: ctl.signal });
    const text = await res.text();
    let body: any = text;
    try { body = text ? JSON.parse(text) : null; } catch { /* not JSON */ }
    return { ok: res.ok, status: res.status, body };
  } catch (err: any) {
    return { ok: false, status: 0, body: null, network: err?.name === 'AbortError' ? 'LHDN took too long to answer' : String(err?.message || err) };
  } finally {
    clearTimeout(timer);
  }
}

// Access tokens last an hour. Kept in memory per server instance, keyed by client and on-behalf-of TIN.
const tokens = new Map<string, { token: string; until: number }>();

export class LoginError extends Error {
  status: number;
  constructor(status: number, message: string) { super(message); this.status = status; this.name = 'LoginError'; }
}

export async function login(env: Env, clientId: string, clientSecret: string, onBehalfOf?: string | null): Promise<string> {
  const key = `${env}:${clientId}:${onBehalfOf || ''}`;
  const cached = tokens.get(key);
  if (cached && cached.until > Date.now() + 60_000) return cached.token;
  const form = new URLSearchParams({ client_id: clientId, client_secret: clientSecret, grant_type: 'client_credentials', scope: 'InvoicingAPI' });
  const headers: Record<string, string> = { 'Content-Type': 'application/x-www-form-urlencoded' };
  if (onBehalfOf) headers.onbehalfof = onBehalfOf;
  const a = await call(`${HOSTS[env].api}/connect/token`, { method: 'POST', headers, body: form.toString() });
  if (!a.ok || !a.body?.access_token) {
    if (a.status === 400 || a.status === 401) {
      throw new LoginError(a.status, a.body?.error === 'invalid_client'
        ? 'LHDN didn’t accept the client ID and secret. Check they are the ones for this environment (sandbox and production have different ones).'
        : `LHDN refused the login${a.body?.error ? ` (${a.body.error})` : ''}. Check the client ID and secret${onBehalfOf ? ', and that this intermediary is authorised for the company’s TIN in MyInvois' : ''}.`);
    }
    throw new LoginError(a.status || 503, a.network ? `Couldn’t reach LHDN: ${a.network}` : `LHDN’s login didn’t answer properly (HTTP ${a.status}). It will be tried again.`);
  }
  const ttl = Number(a.body.expires_in) > 0 ? Number(a.body.expires_in) : 3600;
  tokens.set(key, { token: a.body.access_token, until: Date.now() + ttl * 1000 });
  return a.body.access_token;
}

export const forgetToken = (env: Env, clientId: string, onBehalfOf?: string | null) => tokens.delete(`${env}:${clientId}:${onBehalfOf || ''}`);

const auth = (token: string, extra: Record<string, string> = {}) => ({ Authorization: `Bearer ${token}`, Accept: 'application/json', 'Accept-Language': 'en', ...extra });

export type SubmitDoc = { format: 'JSON' | 'XML'; document: string; documentHash: string; codeNumber: string };

export function submitDocuments(env: Env, token: string, documents: SubmitDoc[]): Promise<Answer> {
  return call(`${HOSTS[env].api}/api/v1.0/documentsubmissions/`, {
    method: 'POST', headers: auth(token, { 'Content-Type': 'application/json' }), body: JSON.stringify({ documents })
  }, 40000);
}

export function getSubmission(env: Env, token: string, submissionUid: string): Promise<Answer> {
  return call(`${HOSTS[env].api}/api/v1.0/documentsubmissions/${encodeURIComponent(submissionUid)}?pageNo=1&pageSize=100`, { headers: auth(token) });
}

export function getDocumentDetails(env: Env, token: string, uuid: string): Promise<Answer> {
  return call(`${HOSTS[env].api}/api/v1.0/documents/${encodeURIComponent(uuid)}/details`, { headers: auth(token) });
}

export function cancelDocument(env: Env, token: string, uuid: string, reason: string): Promise<Answer> {
  return call(`${HOSTS[env].api}/api/v1.0/documents/state/${encodeURIComponent(uuid)}/state`, {
    method: 'PUT', headers: auth(token, { 'Content-Type': 'application/json' }), body: JSON.stringify({ status: 'cancelled', reason })
  });
}

export function validateTin(env: Env, token: string, tin: string, idType: string, idValue: string): Promise<Answer> {
  return call(`${HOSTS[env].api}/api/v1.0/taxpayer/validate/${encodeURIComponent(tin)}?idType=${encodeURIComponent(idType)}&idValue=${encodeURIComponent(idValue)}`, { headers: auth(token) });
}

// Turns an LHDN error object (top level or per document) into plain messages
export type Problem = { code: string; plain: string; message?: string; target?: string };

export function problems(err: any, fallback: string): Problem[] {
  if (!err) return [{ code: 'UNKNOWN', plain: fallback }];
  const out: Problem[] = [];
  const walk = (e: any) => {
    if (!e || typeof e !== 'object') return;
    const msg = e.message || e.error || e.errorMs;
    const details = Array.isArray(e.details) ? e.details : Array.isArray(e.innerError) ? e.innerError : [];
    if (details.length === 0 && msg) out.push({ code: String(e.code || e.errorCode || 'ERROR'), plain: plainFor(String(e.code || e.errorCode || ''), String(msg), e.target || e.propertyPath), message: String(msg), target: e.target || e.propertyPath || undefined });
    details.forEach(walk);
  };
  walk(err.error && typeof err.error === 'object' ? err.error : err);
  return out.length ? out.slice(0, 20) : [{ code: 'UNKNOWN', plain: fallback }];
}

function plainFor(code: string, message: string, target?: string): string {
  const where = target ? ` (${target})` : '';
  if (/DuplicateSubmission|duplicate/i.test(code + message)) return 'LHDN already received this exact document in the last few minutes. Wait a moment, then check its status.';
  if (/MaximumSizeExceeded|size/i.test(code) && /exceed/i.test(message)) return 'The document is too big for LHDN (300 KB per document, 5 MB per submission). Split it into smaller invoices.';
  if (/IncorrectSubmitter|submitter/i.test(code + message)) return 'The TIN on the invoice doesn’t match the TIN this login belongs to. Check the TIN on the Setup tab.';
  if (/signature/i.test(message)) return `LHDN didn’t accept the digital signature${where}. Check the certificate and private key on the Setup tab are the pair LHDN issued for this TIN.`;
  if (/TIN/i.test(message) && /invalid|not found|match/i.test(message)) return `LHDN couldn’t match a TIN${where}. Check the supplier and buyer TIN and registration numbers.`;
  return `${message}${where}`;
}

// Is it worth trying again later?
export const retryable = (a: Answer) => a.status === 0 || a.status === 429 || a.status >= 500;

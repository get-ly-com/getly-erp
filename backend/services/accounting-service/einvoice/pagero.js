// Pagero (Thomson Reuters) e-invoicing network. Auth: OAuth 2.0 client credentials.
// Env: PAGERO_CLIENT_ID, PAGERO_CLIENT_SECRET, optional PAGERO_ENV (test|production), PAGERO_WEBHOOK_SECRET.
'use strict';
const { call, clientCredentials, notConfigured, hmacOk, mapStatus, morePages, cutShort } = require('./http');
const { validate, parseUbl } = require('./ubl');

// TODO confirm in provider docs on contract: base URLs, token URL and paths below are placeholders
const ENDPOINTS = {
  test: { token: 'https://auth.test.pagero.com/oauth2/token', api: 'https://api.test.pagero.com' },
  production: { token: 'https://auth.pagero.com/oauth2/token', api: 'https://api.pagero.com' }
};
const PATHS = { // TODO confirm in provider docs on contract
  submit: '/documents', status: (ref) => `/documents/${encodeURIComponent(ref)}`,
  cancel: (ref) => `/documents/${encodeURIComponent(ref)}/cancel`, inbound: '/documents/inbound'
};
const WEBHOOK_HEADER = 'x-pagero-signature'; // TODO confirm in provider docs on contract

const ENV = ['PAGERO_CLIENT_ID', 'PAGERO_CLIENT_SECRET'];
const base = () => ENDPOINTS[process.env.PAGERO_ENV === 'production' ? 'production' : 'test'];
const configured = () => ENV.every((k) => process.env[k]);
const auth = async () => {
  if (!configured()) throw notConfigured('Pagero', ENV);
  const token = await clientCredentials(base().token, process.env.PAGERO_CLIENT_ID, process.env.PAGERO_CLIENT_SECRET);
  return { Authorization: `Bearer ${token}` };
};

module.exports = {
  id: 'pagero', name: 'Pagero', auth: 'OAuth client credentials', env: ENV,
  optionalEnv: ['PAGERO_ENV', 'PAGERO_WEBHOOK_SECRET'],
  countries: 'Peppol + 60 countries incl. clearance (IT, PL, MX, SA, IN, ...)',
  configured,
  validate,
  async submit(doc, { xml }) {
    const data = await call(`${base().api}${PATHS.submit}`, {
      method: 'POST', raw: true, body: xml,
      headers: { ...(await auth()), 'Content-Type': 'application/xml', 'X-Document-Format': 'peppol-bis-3' }
    });
    return { provider_ref: data?.id || data?.documentId, status: mapStatus(data?.status || 'submitted'), response: data };
  },
  async status(ref) {
    const data = await call(`${base().api}${PATHS.status(ref)}`, { headers: await auth() });
    return { provider_ref: ref, status: mapStatus(data?.status), response: data };
  },
  async cancel(ref) {
    const data = await call(`${base().api}${PATHS.cancel(ref)}`, { method: 'POST', headers: await auth() });
    return { provider_ref: ref, status: 'cancelled', response: data };
  },
  async fetchInbound(since) {
    const q = since ? `?since=${encodeURIComponent(since)}` : '';
    const data = await call(`${base().api}${PATHS.inbound}${q}`, { headers: await auth() });
    const out = (data?.items || data?.documents || []).map((d) => ({
      ...(d.xml ? parseUbl(d.xml) : {}), provider_ref: String(d.id), xml: d.xml || null
    }));
    return cutShort(out, morePages(data));
  },
  webhook: {
    secretConfigured: () => Boolean(process.env.PAGERO_WEBHOOK_SECRET),
    verify: (raw, headers) => hmacOk(raw, headers[WEBHOOK_HEADER], process.env.PAGERO_WEBHOOK_SECRET),
    parse: (body) => ({ provider_ref: body?.documentId || body?.id, status: mapStatus(body?.status || body?.event) })
  }
};

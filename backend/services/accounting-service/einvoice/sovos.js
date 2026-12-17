// Sovos compliance cloud (e-invoicing / clearance). Auth: OAuth 2.0 client credentials.
// Env: SOVOS_CLIENT_ID, SOVOS_CLIENT_SECRET, optional SOVOS_ENV (sandbox|production), SOVOS_WEBHOOK_SECRET.
'use strict';
const { call, clientCredentials, notConfigured, hmacOk, mapStatus, morePages, cutShort } = require('./http');
const { validate, parseUbl } = require('./ubl');

// TODO confirm in provider docs on contract: hosts, token URL and paths are placeholders
const ENDPOINTS = {
  sandbox: { token: 'https://api-test.sovos.com/oauth/token', api: 'https://api-test.sovos.com/v1/einvoicing' },
  production: { token: 'https://api.sovos.com/oauth/token', api: 'https://api.sovos.com/v1/einvoicing' }
};
const PATHS = { // TODO confirm in provider docs on contract
  submit: '/documents', status: (ref) => `/documents/${encodeURIComponent(ref)}/status`,
  cancel: (ref) => `/documents/${encodeURIComponent(ref)}/cancellation`, inbound: '/documents/received'
};
const WEBHOOK_HEADER = 'x-sovos-signature'; // TODO confirm in provider docs on contract

const ENV = ['SOVOS_CLIENT_ID', 'SOVOS_CLIENT_SECRET'];
const base = () => ENDPOINTS[process.env.SOVOS_ENV === 'production' ? 'production' : 'sandbox'];
const configured = () => ENV.every((k) => process.env[k]);
const auth = async () => {
  if (!configured()) throw notConfigured('Sovos', ENV);
  return { Authorization: `Bearer ${await clientCredentials(base().token, process.env.SOVOS_CLIENT_ID, process.env.SOVOS_CLIENT_SECRET)}` };
};

module.exports = {
  id: 'sovos', name: 'Sovos', auth: 'OAuth client credentials', env: ENV,
  optionalEnv: ['SOVOS_ENV', 'SOVOS_WEBHOOK_SECRET'],
  countries: 'Clearance + Peppol in 60+ countries (LATAM, EU, MENA, APAC)',
  configured,
  validate,
  async submit(doc, { xml }) {
    const data = await call(`${base().api}${PATHS.submit}`, {
      method: 'POST', headers: await auth(),
      body: { country: doc?.buyer?.country, senderCountry: doc?.seller?.country, format: 'UBL21', document: Buffer.from(xml).toString('base64') }
    });
    return { provider_ref: data?.documentId || data?.id, status: mapStatus(data?.status || 'submitted'), response: data };
  },
  async status(ref) {
    const data = await call(`${base().api}${PATHS.status(ref)}`, { headers: await auth() });
    return { provider_ref: ref, status: mapStatus(data?.status), response: data };
  },
  async cancel(ref) {
    const data = await call(`${base().api}${PATHS.cancel(ref)}`, { method: 'POST', headers: await auth(), body: {} });
    return { provider_ref: ref, status: 'cancelled', response: data };
  },
  async fetchInbound(since) {
    const q = since ? `?from=${encodeURIComponent(since)}` : '';
    const data = await call(`${base().api}${PATHS.inbound}${q}`, { headers: await auth() });
    const out = (data?.documents || data?.items || []).map((d) => {
      const xml = d.document ? Buffer.from(d.document, 'base64').toString('utf8') : d.xml || null;
      return { ...(xml ? parseUbl(xml) : {}), provider_ref: String(d.documentId || d.id), xml };
    });
    return cutShort(out, morePages(data));
  },
  webhook: {
    secretConfigured: () => Boolean(process.env.SOVOS_WEBHOOK_SECRET),
    verify: (raw, headers) => hmacOk(raw, headers[WEBHOOK_HEADER], process.env.SOVOS_WEBHOOK_SECRET),
    parse: (body) => ({ provider_ref: body?.documentId || body?.id, status: mapStatus(body?.status) })
  }
};

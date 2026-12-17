// Avalara E-Invoicing and Live Reporting (ELR) API. Auth: OAuth 2.0 client credentials (Avalara Identity).
// Env: AVALARA_EINVOICE_CLIENT_ID, AVALARA_EINVOICE_CLIENT_SECRET, AVALARA_EINVOICE_ENV (sandbox|production),
// optional AVALARA_EINVOICE_WEBHOOK_SECRET.
'use strict';
const { call, clientCredentials, notConfigured, hmacOk, mapStatus, morePages, cutShort } = require('./http');
const { validate, parseUbl } = require('./ubl');

// TODO confirm in provider docs on contract: identity hosts, API base, version header and paths
const ENDPOINTS = {
  sandbox: { token: 'https://ai-sbx.avlr.sh/connect/token', api: 'https://api.sbx.avalara.com/einvoicing' },
  production: { token: 'https://identity.avalara.com/connect/token', api: 'https://api.avalara.com/einvoicing' }
};
const API_VERSION = '1.2'; // TODO confirm in provider docs on contract ('avalara-version' header)
const PATHS = { // TODO confirm in provider docs on contract
  submit: '/documents', status: (ref) => `/documents/${encodeURIComponent(ref)}/status`,
  download: (ref) => `/documents/${encodeURIComponent(ref)}/$download`, inbound: '/documents'
};
const WEBHOOK_HEADER = 'x-avalara-signature'; // TODO confirm in provider docs on contract

const ENV = ['AVALARA_EINVOICE_CLIENT_ID', 'AVALARA_EINVOICE_CLIENT_SECRET', 'AVALARA_EINVOICE_ENV'];
const base = () => ENDPOINTS[process.env.AVALARA_EINVOICE_ENV === 'production' ? 'production' : 'sandbox'];
const configured = () => ENV.every((k) => process.env[k]);
const auth = async () => {
  if (!configured()) throw notConfigured('Avalara E-Invoicing', ENV);
  const token = await clientCredentials(base().token, process.env.AVALARA_EINVOICE_CLIENT_ID, process.env.AVALARA_EINVOICE_CLIENT_SECRET);
  return { Authorization: `Bearer ${token}`, 'avalara-version': API_VERSION };
};

module.exports = {
  id: 'avalara', name: 'Avalara E-Invoicing', auth: 'OAuth client credentials', env: ENV,
  optionalEnv: ['AVALARA_EINVOICE_WEBHOOK_SECRET'],
  countries: 'Peppol, clearance and live reporting in 60+ countries',
  configured,
  validate,
  async submit(doc, { xml }) {
    // Documents go up as multipart: JSON metadata + the UBL file
    const form = new FormData();
    form.append('metadata', JSON.stringify({
      workflowId: 'partner-einvoicing', dataFormat: 'ubl-invoice', dataFormatVersion: '2.1',
      countryCode: doc?.buyer?.country, countryMandate: `${doc?.buyer?.country}-B2B-PEPPOL`, // TODO confirm mandate ids on contract
      outputDataFormat: 'ubl-invoice'
    }));
    form.append('data', new Blob([xml], { type: 'application/xml' }), `${doc?.number || 'invoice'}.xml`);
    const data = await call(`${base().api}${PATHS.submit}`, { method: 'POST', raw: true, body: form, headers: await auth() });
    return { provider_ref: data?.id, status: mapStatus(data?.status || 'submitted'), response: data };
  },
  async status(ref) {
    const data = await call(`${base().api}${PATHS.status(ref)}`, { headers: await auth() });
    return { provider_ref: ref, status: mapStatus(data?.status), response: data };
  },
  async cancel() {
    // Issued e-invoices are corrected with a credit note, not withdrawn
    const err = new Error('Avalara does not cancel issued e-invoices. Issue a credit note instead.');
    err.status = 400;
    throw err;
  },
  async fetchInbound(since) {
    const q = `?flow=in${since ? `&startDate=${encodeURIComponent(since)}` : ''}`;
    const data = await call(`${base().api}${PATHS.inbound}${q}`, { headers: await auth() });
    const all = data?.value || [];
    const out = [];
    for (const d of all.slice(0, 50)) {
      let xml = null;
      try { xml = (await call(`${base().api}${PATHS.download(d.id)}`, { headers: { ...(await auth()), Accept: 'application/xml' } }))?.body || null; } catch { xml = null; }
      out.push({ ...(xml ? parseUbl(xml) : {}), provider_ref: String(d.id), supplier_name: d.supplierName, number: d.documentNumber,
        issue_date: d.documentDate, xml });
    }
    return cutShort(out, all.length > 50 || morePages(data));
  },
  webhook: {
    secretConfigured: () => Boolean(process.env.AVALARA_EINVOICE_WEBHOOK_SECRET),
    verify: (raw, headers) => hmacOk(raw, headers[WEBHOOK_HEADER], process.env.AVALARA_EINVOICE_WEBHOOK_SECRET),
    parse: (body) => ({ provider_ref: body?.id || body?.documentId, status: mapStatus(body?.status) })
  }
};

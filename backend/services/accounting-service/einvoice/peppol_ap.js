// Any Peppol access point with a REST API (Storecove, Ecosio, Tickstar, B2BRouter, ...).
// Auth: bearer token. Env: PEPPOL_AP_URL, PEPPOL_AP_TOKEN, optional PEPPOL_AP_WEBHOOK_SECRET.
// Access points differ; the generic shape below is the common one. Adjust PATHS to yours.
'use strict';
const { call, notConfigured, hmacOk, mapStatus, morePages, cutShort } = require('./http');
const { validate, parseUbl } = require('./ubl');

const PATHS = { // TODO confirm in provider docs on contract (each access point names these differently)
  submit: '/documents', status: (ref) => `/documents/${encodeURIComponent(ref)}`,
  inbound: '/documents/received'
};
const WEBHOOK_HEADER = 'x-signature'; // TODO confirm in provider docs on contract

const ENV = ['PEPPOL_AP_URL', 'PEPPOL_AP_TOKEN'];
const configured = () => ENV.every((k) => process.env[k]);
const base = () => String(process.env.PEPPOL_AP_URL || '').replace(/\/+$/, '');
const auth = () => {
  if (!configured()) throw notConfigured('Your Peppol access point', ENV);
  return { Authorization: `Bearer ${process.env.PEPPOL_AP_TOKEN}` };
};

module.exports = {
  id: 'peppol_ap', name: 'Peppol access point', auth: 'Bearer token', env: ENV,
  optionalEnv: ['PEPPOL_AP_WEBHOOK_SECRET'],
  countries: 'Peppol network: EU, Norway, UK, Australia, NZ, Singapore, Japan, Malaysia, ...',
  configured,
  validate(country, doc) {
    const result = validate(country, doc);
    if (!doc?.buyer?.peppol_id && !doc?.buyer?.vat) result.errors.push('Peppol needs the customer’s participant id or VAT number to find them');
    if (!doc?.seller?.peppol_id) result.errors.push('Add your Peppol participant id in the gateway settings');
    result.ok = result.errors.length === 0;
    return result;
  },
  async submit(doc, { xml }) {
    const data = await call(`${base()}${PATHS.submit}`, {
      method: 'POST', headers: auth(),
      body: {
        sender: doc?.seller?.peppol_id, receiver: doc?.buyer?.peppol_id || null, receiverVat: doc?.buyer?.vat || null,
        documentType: 'urn:oasis:names:specification:ubl:schema:xsd:Invoice-2::Invoice##urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:poacc:billing:3.0::2.1',
        process: 'urn:fdc:peppol.eu:2017:poacc:billing:01:1.0',
        document: Buffer.from(xml).toString('base64')
      }
    });
    return { provider_ref: data?.id || data?.guid || data?.messageId, status: mapStatus(data?.status || 'submitted'), response: data };
  },
  async status(ref) {
    const data = await call(`${base()}${PATHS.status(ref)}`, { headers: auth() });
    return { provider_ref: ref, status: mapStatus(data?.status), response: data };
  },
  async cancel() {
    const err = new Error('Peppol messages can’t be recalled once delivered. Send a credit note instead.');
    err.status = 400;
    throw err;
  },
  async fetchInbound(since) {
    const q = since ? `?since=${encodeURIComponent(since)}` : '';
    const data = await call(`${base()}${PATHS.inbound}${q}`, { headers: auth() });
    const all = data?.items || data?.documents || (Array.isArray(data) ? data : []);
    const out = all.slice(0, 100).map((d) => {
      const xml = d.document ? Buffer.from(d.document, 'base64').toString('utf8') : d.xml || null;
      return { ...(xml ? parseUbl(xml) : {}), provider_ref: String(d.id || d.guid), sender_id: d.sender, xml };
    });
    return cutShort(out, all.length > 100 || morePages(data));
  },
  webhook: {
    secretConfigured: () => Boolean(process.env.PEPPOL_AP_WEBHOOK_SECRET),
    verify: (raw, h) => hmacOk(raw, h[WEBHOOK_HEADER], process.env.PEPPOL_AP_WEBHOOK_SECRET),
    parse: (body) => ({ provider_ref: body?.id || body?.guid || body?.messageId, status: mapStatus(body?.status || body?.event) })
  }
};

// ClearTax (Clear) e-invoicing for India (IRN), Saudi Arabia (ZATCA) and the UAE.
// Auth: API token in the 'x-cleartax-auth-token' header.
// Env: CLEARTAX_AUTH_TOKEN, CLEARTAX_ENV (sandbox|production), optional CLEARTAX_WEBHOOK_SECRET.
'use strict';
const { call, notConfigured, hmacOk, mapStatus } = require('./http');
const { validate, compute } = require('./ubl');

// TODO confirm in provider docs on contract: hosts and per-country paths
const ENDPOINTS = { sandbox: 'https://api-sandbox.clear.in', production: 'https://api.clear.in' };
const PATHS = { // TODO confirm in provider docs on contract
  IN: { submit: '/einv/v2/eInvoice/generate', status: (ref) => `/einv/v2/eInvoice/get?irn=${encodeURIComponent(ref)}`, cancel: '/einv/v2/eInvoice/cancel' },
  SA: { submit: '/integration/v2/einvoices/generate', status: (ref) => `/integration/v2/einvoices/${encodeURIComponent(ref)}`, cancel: null },
  AE: { submit: '/integration/v1/ae/einvoices', status: (ref) => `/integration/v1/ae/einvoices/${encodeURIComponent(ref)}`, cancel: null }
};
const WEBHOOK_HEADER = 'x-cleartax-signature'; // TODO confirm in provider docs on contract

const ENV = ['CLEARTAX_AUTH_TOKEN', 'CLEARTAX_ENV'];
const COUNTRIES = ['IN', 'SA', 'AE'];
const base = () => ENDPOINTS[process.env.CLEARTAX_ENV === 'production' ? 'production' : 'sandbox'];
const configured = () => ENV.every((k) => process.env[k]);
const headers = (doc) => {
  if (!configured()) throw notConfigured('ClearTax', ENV);
  return { 'x-cleartax-auth-token': process.env.CLEARTAX_AUTH_TOKEN, ...(doc?.seller?.gstin ? { gstin: doc.seller.gstin } : {}) };
};
// The seller's country decides which ClearTax product handles it
const countryOf = (doc) => (COUNTRIES.includes(doc?.seller?.country) ? doc.seller.country : 'IN');

// India IRN takes the GST schema JSON, not UBL
const toIndiaJson = (doc) => {
  const c = compute(doc);
  return [{
    transaction: {
      Version: '1.1',
      TranDtls: { TaxSch: 'GST', SupTyp: 'B2B' },
      DocDtls: { Typ: 'INV', No: doc.number, Dt: String(doc.issue_date).split('-').reverse().join('/') },
      SellerDtls: { Gstin: doc.seller.gstin, LglNm: doc.seller.name, Addr1: doc.seller.street, Loc: doc.seller.city, Pin: Number(doc.seller.postal_code) || undefined },
      BuyerDtls: { Gstin: doc.buyer.vat || 'URP', LglNm: doc.buyer.name, Addr1: doc.buyer.street || doc.buyer.address, Loc: doc.buyer.city, Pin: Number(doc.buyer.postal_code) || undefined },
      ItemList: c.lines.map((l, i) => ({
        SlNo: String(i + 1), PrdDesc: l.description, IsServc: 'N', Qty: l.quantity, UnitPrice: l.price,
        TotAmt: l.net, AssAmt: l.net, GstRt: l.rate, IgstAmt: l.tax, TotItemVal: l.net + l.tax
      })),
      ValDtls: { AssVal: c.net, IgstVal: c.tax, TotInvVal: c.gross }
    }
  }];
};

module.exports = {
  id: 'cleartax', name: 'ClearTax', auth: 'API token header', env: ENV,
  optionalEnv: ['CLEARTAX_WEBHOOK_SECRET'],
  countries: 'India (IRN), Saudi Arabia (ZATCA), UAE',
  configured,
  validate(country, doc) {
    const result = validate(country, doc);
    if (!COUNTRIES.includes(doc?.seller?.country)) result.errors.push('ClearTax covers sellers in India, Saudi Arabia and the UAE');
    result.ok = result.errors.length === 0;
    return result;
  },
  async submit(doc, { xml }) {
    const cc = countryOf(doc);
    const body = cc === 'IN' ? toIndiaJson(doc) : { invoice: Buffer.from(xml).toString('base64'), format: 'UBL' };
    const data = await call(`${base()}${PATHS[cc].submit}`, { method: cc === 'IN' ? 'PUT' : 'POST', headers: headers(doc), body });
    const first = Array.isArray(data) ? data[0] : data;
    const ref = first?.govt_response?.Irn || first?.irn || first?.id || first?.uuid;
    const ok = first?.govt_response?.Success;
    return { provider_ref: ref, status: ok === 'N' ? 'rejected' : mapStatus(first?.status || (ref ? 'generated' : 'submitted')), response: data };
  },
  async status(ref, { doc } = {}) {
    const cc = countryOf(doc);
    const data = await call(`${base()}${PATHS[cc].status(ref)}`, { headers: headers(doc) });
    return { provider_ref: ref, status: mapStatus(data?.status || data?.Status), response: data };
  },
  async cancel(ref, { doc } = {}) {
    const cc = countryOf(doc);
    if (!PATHS[cc].cancel) {
      const err = new Error('Cleared invoices here are corrected with a credit note, not cancelled.');
      err.status = 400;
      throw err;
    }
    const data = await call(`${base()}${PATHS[cc].cancel}`, {
      method: 'PUT', headers: headers(doc), body: [{ irn: ref, CnlRsn: '2', CnlRem: 'Cancelled from Get-ly' }]
    });
    return { provider_ref: ref, status: 'cancelled', response: data };
  },
  // ClearTax e-invoicing is outbound; purchase invoices come through its GST products instead
  async fetchInbound() { return []; },
  webhook: {
    secretConfigured: () => Boolean(process.env.CLEARTAX_WEBHOOK_SECRET),
    verify: (raw, h) => hmacOk(raw, h[WEBHOOK_HEADER], process.env.CLEARTAX_WEBHOOK_SECRET),
    parse: (body) => ({ provider_ref: body?.irn || body?.id, status: mapStatus(body?.status) })
  }
};

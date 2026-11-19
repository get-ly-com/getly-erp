// Local fake provider for tests and demos. Nothing leaves the server: a document that passes
// validation is accepted at once, one that fails is rejected with the validation errors.
'use strict';
const crypto = require('crypto');
const { validate, toUbl } = require('./ubl');
const { hmacOk } = require('./http');

const sandbox = {
  id: 'sandbox',
  name: 'Sandbox (test only)',
  auth: 'none',
  env: [],
  optionalEnv: ['SANDBOX_EINVOICE_WEBHOOK_SECRET'],
  countries: 'Any (nothing is sent)',
  configured: () => true,
  validate: (country, doc) => validate(country, doc),

  async submit(doc, { xml } = {}) {
    const check = validate(doc?.buyer?.country, doc);
    const ref = `SBX-${crypto.randomUUID()}`;
    const body = xml || toUbl(doc);
    if (!check.ok) return { provider_ref: ref, status: 'rejected', response: { sandbox: true, errors: check.errors, warnings: check.warnings } };
    return {
      provider_ref: ref, status: 'accepted',
      response: { sandbox: true, warnings: check.warnings, bytes: Buffer.byteLength(body), received_at: new Date().toISOString() }
    };
  },
  async status(ref) { return { provider_ref: ref, status: 'accepted', response: { sandbox: true } }; },
  async cancel(ref) { return { provider_ref: ref, status: 'cancelled', response: { sandbox: true } }; },

  // One sample supplier invoice per day, so the inbound list and bill inbox can be tried out
  async fetchInbound() {
    const day = new Date().toISOString().slice(0, 10);
    return [{
      provider_ref: `SBX-IN-${day}`, sender_id: '0088:5790000435968', supplier_name: 'Sandbox Supplies Ltd',
      supplier_tax_id: 'GB123456789', number: `SUP-${day.replace(/-/g, '')}`, issue_date: day, currency: 'USD', total: 115,
      lines: [{ description: 'Sample office supplies', quantity: 2, unit_price: 50, net_amount: 100, tax_amount: 15 }],
      xml: null
    }];
  },

  webhook: {
    verify: (raw, headers) => hmacOk(raw, headers['x-sandbox-signature'], process.env.SANDBOX_EINVOICE_WEBHOOK_SECRET),
    secretConfigured: () => Boolean(process.env.SANDBOX_EINVOICE_WEBHOOK_SECRET),
    parse: (body) => ({ provider_ref: body?.provider_ref, status: body?.status })
  }
};

module.exports = sandbox;

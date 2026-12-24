// Shared by plan-billing.js and plan-refunds.js: the billing part of the database, and Stripe.
const { svcClient } = require('./svc-client');

const STRIPE_API = 'https://api.stripe.com';
const V2_VERSION = '2026-08-26.preview';   // Stripe's newer addresses (/v2/…) need a version by name
const PRODUCT = 'erpjoy_plan';

let db = null;
const serviceDb = () => {
  if (!db) db = svcClient('SERVER_KEY_BILLING')?.schema('integrations') || null;
  return db;
};
const ready = () => Boolean(process.env.STRIPE_SECRET_KEY && serviceDb());

class PlanBillingError extends Error {
  constructor(message, status = 400) { super(message); this.status = status; }
}

const rpc = async (name, args) => {
  const { data, error } = await serviceDb().rpc(name, args || {});
  if (error) throw error;
  return data;
};

const form = (value, prefix, out = new URLSearchParams()) => {
  if (value === undefined || value === null) return out;
  if (Array.isArray(value)) value.forEach((v, i) => form(v, `${prefix}[${i}]`, out));
  else if (typeof value === 'object') for (const [k, v] of Object.entries(value)) form(v, prefix ? `${prefix}[${k}]` : k, out);
  else out.append(prefix, String(value));
  return out;
};

const stripe = async (method, path, params, idempotencyKey) => {
  const headers = { Authorization: `Bearer ${process.env.STRIPE_SECRET_KEY}` };
  const v2 = path.startsWith('/v2/');
  if (v2) headers['Stripe-Version'] = V2_VERSION;
  let url = `${STRIPE_API}${v2 ? '' : '/v1'}${path}`;
  let body;
  if (method === 'GET') {
    if (params) url += `?${form(params)}`;
  } else {
    headers['Content-Type'] = 'application/x-www-form-urlencoded';
    body = form(params || {});
  }
  if (idempotencyKey) headers['Idempotency-Key'] = idempotencyKey;
  const response = await fetch(url, { method, headers, body, signal: AbortSignal.timeout(20000) });
  const json = await response.json().catch(() => null);
  if (!response.ok) {
    const err = new PlanBillingError(json?.error?.message || `Stripe ${response.status}`, response.status >= 500 ? 502 : 400);
    err.http = response.status;
    err.stripe = json?.error || { type: 'unknown' };   // set for every answer that came from Stripe
    throw err;
  }
  return json;
};

module.exports = { PRODUCT, PlanBillingError, ready, rpc, stripe };

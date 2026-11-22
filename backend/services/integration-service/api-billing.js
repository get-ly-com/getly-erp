// Developer API billing with Stripe: save a card, charge each month's usage, keep status in sync.
// Keys come only from this service's environment:
//   STRIPE_SECRET_KEY, STRIPE_API_WEBHOOK_SECRET, SUPABASE_SERVICE_ROLE_KEY
// Nothing here runs until they are all set.
const crypto = require('crypto');
const express = require('express');
const { createClient } = require('@supabase/supabase-js');

const STRIPE_API = 'https://api.stripe.com/v1';
const APP_URL = (process.env.APP_URL || 'https://app.get-ly.com').replace(/\/+$/, '');

const ready = () => Boolean(process.env.STRIPE_SECRET_KEY && process.env.SUPABASE_SERVICE_ROLE_KEY);

let db = null;
const serviceDb = () => {
  if (!process.env.SUPABASE_SERVICE_ROLE_KEY) return null;
  if (!db) {
    db = createClient(process.env.SUPABASE_URL, process.env.SUPABASE_SERVICE_ROLE_KEY, {
      auth: { persistSession: false, autoRefreshToken: false }
    }).schema('integrations');
  }
  return db;
};

const rpc = async (name, args) => {
  const { data, error } = await serviceDb().rpc(name, args);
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

class BillingError extends Error {
  constructor(message, status = 400) { super(message); this.status = status; }
}

const stripe = async (method, path, params, idempotencyKey) => {
  const headers = { Authorization: `Bearer ${process.env.STRIPE_SECRET_KEY}` };
  let url = `${STRIPE_API}${path}`;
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
    const err = new BillingError(json?.error?.message || `Stripe ${response.status}`, response.status >= 500 ? 502 : 400);
    err.stripe = json?.error;
    throw err;
  }
  return json;
};

const verifySignature = (raw, header, secret, tolerance = 300) => {
  if (!Buffer.isBuffer(raw) || typeof header !== 'string' || !secret) return false;
  let t = '';
  const sigs = [];
  for (const part of header.split(',')) {
    const [k, v] = part.split('=');
    if (k?.trim() === 't') t = (v || '').trim();
    if (k?.trim() === 'v1') sigs.push((v || '').trim());
  }
  if (!/^\d{1,12}$/.test(t) || !sigs.length || Math.abs(Date.now() / 1000 - Number(t)) > tolerance) return false;
  const expected = crypto.createHmac('sha256', secret).update(`${t}.`).update(raw).digest();
  return sigs.some((s) => /^[0-9a-f]{64}$/i.test(s) && crypto.timingSafeEqual(Buffer.from(s, 'hex'), expected));
};

// The company's Stripe customer, made on first use
const customerFor = async (tenantId) => {
  const info = await rpc('api_billing_customer', { p_tenant: tenantId });
  if (!info) throw new BillingError('Company not found', 404);
  if (info.customer) return info.customer;
  const made = await stripe('POST', '/customers', {
    name: info.name || undefined,
    email: info.email || undefined,
    metadata: { getly_tenant_id: tenantId, product: 'developer_api' }
  }, `getly-api-customer-${tenantId}`);
  await rpc('api_billing_set_customer', { p_tenant: tenantId, p_customer: made.id });
  return made.id;
};

// ---- Routes for signed-in owners and admins (after the tenant middleware) ----
// `call` checks manager rights through the user's own database client before anything else.
const tenantRoutes = (app) => {
  const asManager = async (req) => {
    const { data, error } = await req.db.schema('integrations').rpc('api_payment_info', { p_tenant: req.tenantId });
    if (error) throw error;
    return data;
  };
  const reply = (res, error) => {
    if (error instanceof BillingError) {
      if (error.stripe) console.error('[api billing stripe]', error.message);
      return res.status(error.status).json({ error: error.stripe ? 'The card step could not be started. Please try again.' : error.message });
    }
    if (error?.code === 'P0001' || error?.code === '42501') return res.status(403).json({ error: error.message || 'You don’t have access to that' });
    console.error('[api billing]', error);
    res.status(400).json({ error: 'That didn’t work. Please try again.' });
  };

  app.get('/api-billing/payment', async (req, res) => {
    try {
      res.json({ ...(await asManager(req)), ready: ready() });
    } catch (error) { reply(res, error); }
  });

  // Stripe's billing portal, straight to "add a payment method": the card is saved at Stripe, never
  // here, and becomes the customer's default for invoices. The webhook (customer.updated) records it.
  // Uses the portal rather than Checkout so a restricted key without Checkout access still works.
  app.post('/api-billing/card', async (req, res) => {
    try {
      await asManager(req);
      if (!ready()) throw new BillingError('Card payments aren’t switched on yet', 503);
      const customer = await customerFor(req.tenantId);
      const session = await stripe('POST', '/billing_portal/sessions', {
        customer,
        return_url: `${APP_URL}/saas/api?tab=billing&card=added`,
        flow_data: { type: 'payment_method_update', after_completion: { type: 'redirect', redirect: { return_url: `${APP_URL}/saas/api?tab=billing&card=added` } } }
      });
      res.json({ url: session.url });
    } catch (error) { reply(res, error); }
  });

  // Stripe's own billing portal: change card, download invoices and receipts
  app.post('/api-billing/portal', async (req, res) => {
    try {
      const info = await asManager(req);
      if (!ready()) throw new BillingError('Card payments aren’t switched on yet', 503);
      if (!info?.card) throw new BillingError('Add a card first');
      const customer = await customerFor(req.tenantId);
      const session = await stripe('POST', '/billing_portal/sessions', { customer, return_url: `${APP_URL}/saas/api?tab=billing` });
      res.json({ url: session.url });
    } catch (error) { reply(res, error); }
  });
};

// ---- Stripe webhook (no signed-in user; mounted before the tenant middleware) ----
const webhookRoute = (app) => {
  app.post('/public/stripe-webhook', express.raw({ type: '*/*', limit: '1mb' }), async (req, res) => {
    if (!ready() || !process.env.STRIPE_API_WEBHOOK_SECRET) return res.status(503).json({ error: 'Not set up' });
    if (!verifySignature(req.body, req.headers['stripe-signature'], process.env.STRIPE_API_WEBHOOK_SECRET)) {
      return res.status(400).json({ error: 'The signature does not match' });
    }
    let event;
    try { event = JSON.parse(req.body.toString('utf8')); } catch { return res.status(400).json({ error: 'Bad body' }); }
    const obj = event?.data?.object || {};
    try {
      if (event.type === 'checkout.session.completed' && obj.mode === 'setup' && obj.metadata?.product === 'developer_api') {
        const intent = await stripe('GET', `/setup_intents/${obj.setup_intent}`, { 'expand[]': 'payment_method' });
        const pm = intent.payment_method;
        if (pm?.id) {
          await stripe('POST', `/customers/${obj.customer}`, { invoice_settings: { default_payment_method: pm.id } });
          const card = pm.card || {};
          await rpc('api_billing_set_card', {
            p_customer: obj.customer,
            p_brand: card.brand || 'card',
            p_last4: card.last4 || '????',
            p_exp: card.exp_month ? `${String(card.exp_month).padStart(2, '0')}/${String(card.exp_year).slice(-2)}` : ''
          });
          // Retry any bill that failed for want of a card
          runCharges().catch((e) => console.error('[api billing run]', e.message));
        }
      } else if (event.type === 'customer.updated' && obj.metadata?.product === 'developer_api'
          && obj.invoice_settings?.default_payment_method
          && event.data?.previous_attributes?.invoice_settings) {
        // A card was added or changed in the billing portal
        const pmId = obj.invoice_settings.default_payment_method;
        const pm = typeof pmId === 'string' ? await stripe('GET', `/payment_methods/${pmId}`) : pmId;
        const card = pm?.card || {};
        await rpc('api_billing_set_card', {
          p_customer: obj.id,
          p_brand: card.brand || 'card',
          p_last4: card.last4 || '????',
          p_exp: card.exp_month ? `${String(card.exp_month).padStart(2, '0')}/${String(card.exp_year).slice(-2)}` : ''
        });
        runCharges().catch((e) => console.error('[api billing run]', e.message));
      } else if ((event.type === 'invoice.paid' || event.type === 'invoice.payment_failed') && obj.metadata?.product === 'getly_ai') {
        await rpc('ai_charge_update', {
          p_invoice: obj.id,
          p_status: event.type === 'invoice.paid' ? 'paid' : 'failed',
          p_url: obj.hosted_invoice_url || null,
          p_error: event.type === 'invoice.paid' ? null : (obj.last_finalization_error?.message || 'The card was declined')
        });
      } else if ((event.type === 'invoice.paid' || event.type === 'invoice.payment_failed') && obj.metadata?.product === 'developer_api') {
        await rpc('api_charge_update', {
          p_invoice: obj.id,
          p_status: event.type === 'invoice.paid' ? 'paid' : 'failed',
          p_url: obj.hosted_invoice_url || null,
          p_error: event.type === 'invoice.paid' ? null : (obj.last_finalization_error?.message || 'The card was declined')
        });
      }
      res.json({ received: true });
    } catch (error) {
      console.error('[api billing webhook]', error.message);
      res.status(500).json({ error: 'Could not handle the event' });
    }
  });
};

// ---- Monthly charges ----
// Bills every finished month that hasn't been billed yet. Safe to run any number of times: each
// bill has a unique row per company and month, and Stripe calls use idempotency keys.
let running = false;
const runCharges = async () => {
  if (!ready() || running) return;
  running = true;
  try {
    // Free mode is enforced in the database: api_charges_due() returns nothing until billing_live
    // stamps live_since. (The service role has no SELECT on api_billing_config, so reading it here
    // always came back empty and silently skipped every charge.)
    const due = (await rpc('api_charges_due', {})) || [];
    for (const bill of due) {
      const month = String(bill.month).slice(0, 10);
      const tag = `${bill.tenant_id}-${month}`;
      const base = { p_tenant: bill.tenant_id, p_month: month, p_reads: bill.reads, p_writes: bill.writes, p_amount: bill.amount_cents };
      // No card yet: leave the month unbilled so it is charged as soon as a card is saved. Recording
      // it as 'failed' would drop it from api_charges_due() forever and api_allowed() would then
      // block the company permanently, even after it adds a card.
      if (!bill.customer || !bill.card_last4) continue;
      // Stripe won't charge less than 50 cents; tiny bills are waived
      if (bill.amount_cents < 50) {
        await rpc('api_charge_record', { ...base, p_status: 'waived', p_invoice: null, p_url: null, p_error: null });
        continue;
      }
      try {
        const label = new Date(`${month}T00:00:00Z`).toLocaleString('en-US', { month: 'long', year: 'numeric', timeZone: 'UTC' });
        const invoice = await stripe('POST', '/invoices', {
          customer: bill.customer,
          collection_method: 'charge_automatically',
          auto_advance: 'true',
          pending_invoice_items_behavior: 'exclude',
          description: `Get-ly API usage, ${label}`,
          metadata: { product: 'developer_api', getly_tenant_id: bill.tenant_id, month }
        }, `getly-api-inv-${tag}`);
        await stripe('POST', '/invoiceitems', {
          customer: bill.customer,
          invoice: invoice.id,
          amount: bill.amount_cents,
          currency: 'usd',
          description: `API calls, ${label}: ${Number(bill.reads).toLocaleString()} reads, ${Number(bill.writes).toLocaleString()} writes`
        }, `getly-api-item-${tag}`);
        await rpc('api_charge_record', { ...base, p_status: 'pending', p_invoice: invoice.id, p_url: null, p_error: null });
        const finalized = await stripe('POST', `/invoices/${invoice.id}/finalize`, {}, `getly-api-fin-${tag}`);
        let paid = finalized;
        try {
          paid = await stripe('POST', `/invoices/${invoice.id}/pay`, {}, `getly-api-pay-${tag}`);
        } catch (error) {
          await rpc('api_charge_record', { ...base, p_status: 'failed', p_invoice: invoice.id, p_url: finalized.hosted_invoice_url, p_error: error.message });
          continue;
        }
        await rpc('api_charge_record', { ...base, p_status: paid.status === 'paid' ? 'paid' : 'pending', p_invoice: invoice.id, p_url: paid.hosted_invoice_url, p_error: null });
      } catch (error) {
        console.error('[api billing charge]', tag, error.message);
      }
    }
    await runAiCharges();
  } finally {
    running = false;
  }
};

// ---- Get-ly AI (migration 1045) ----
// Each finished month's Get-ly AI usage (Settings -> AI, mode 'getly') goes on its own invoice to the same
// Stripe customer and card. Own-key usage is never billed. Failed AI bills are retried when the card changes.
const runAiCharges = async () => {
  const due = (await rpc('ai_charges_due', {})) || [];
  for (const bill of due) {
    const month = String(bill.month).slice(0, 10);
    const tag = `${bill.tenant_id}-${month}`;
    const base = { p_tenant: bill.tenant_id, p_month: month, p_calls: bill.calls, p_amount: bill.amount_cents };
    if (!bill.customer || !bill.card_last4) continue;
    if (bill.amount_cents < 50) {
      await rpc('ai_charge_record', { ...base, p_status: 'waived', p_invoice: null, p_url: null, p_error: null });
      continue;
    }
    try {
      const label = new Date(`${month}T00:00:00Z`).toLocaleString('en-US', { month: 'long', year: 'numeric', timeZone: 'UTC' });
      const invoice = await stripe('POST', '/invoices', {
        customer: bill.customer,
        collection_method: 'charge_automatically',
        auto_advance: 'true',
        pending_invoice_items_behavior: 'exclude',
        description: `Get-ly AI usage, ${label}`,
        metadata: { product: 'getly_ai', getly_tenant_id: bill.tenant_id, month }
      }, `getly-ai-inv-${tag}`);
      await stripe('POST', '/invoiceitems', {
        customer: bill.customer,
        invoice: invoice.id,
        amount: bill.amount_cents,
        currency: 'usd',
        description: `Get-ly AI, ${label}: ${Number(bill.calls).toLocaleString()} requests`
      }, `getly-ai-item-${tag}`);
      await rpc('ai_charge_record', { ...base, p_status: 'pending', p_invoice: invoice.id, p_url: null, p_error: null });
      const finalized = await stripe('POST', `/invoices/${invoice.id}/finalize`, {}, `getly-ai-fin-${tag}`);
      let paid = finalized;
      try {
        paid = await stripe('POST', `/invoices/${invoice.id}/pay`, {}, `getly-ai-pay-${tag}-${bill.card_last4}`);
      } catch (error) {
        await rpc('ai_charge_record', { ...base, p_status: 'failed', p_invoice: invoice.id, p_url: finalized.hosted_invoice_url, p_error: error.message });
        continue;
      }
      await rpc('ai_charge_record', { ...base, p_status: paid.status === 'paid' ? 'paid' : 'pending', p_invoice: invoice.id, p_url: paid.hosted_invoice_url, p_error: null });
    } catch (error) {
      console.error('[ai billing charge]', tag, error.message);
    }
  }
  // Retry failed AI bills once per card (the idempotency key carries the card's last 4 digits)
  const failed = (await rpc('ai_charges_failed', {})) || [];
  for (const f of failed) {
    if (!f.card_last4 || !f.invoice) continue;
    try {
      const paid = await stripe('POST', `/invoices/${f.invoice}/pay`, {}, `getly-ai-pay-${f.tenant_id}-${String(f.month).slice(0, 10)}-${f.card_last4}`);
      if (paid.status === 'paid') await rpc('ai_charge_update', { p_invoice: f.invoice, p_status: 'paid', p_url: paid.hosted_invoice_url || null, p_error: null });
    } catch (error) {
      // Same card already tried: Stripe replays the stored result; keep it failed
    }
  }
};

const startCharger = () => {
  const tick = () => runCharges().catch((e) => console.error('[api billing run]', e.message));
  setTimeout(tick, 30 * 1000);
  setInterval(tick, 60 * 60 * 1000);
};

module.exports = { tenantRoutes, webhookRoute, startCharger, verifySignature };

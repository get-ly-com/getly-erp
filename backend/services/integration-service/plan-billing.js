// ErpJoy plan billing (migration 6828): a company on a quoted monthly price saves a card on Stripe's
// own page, and is charged at once and then every month. No webhook is needed: after the card page
// the app calls /plan-billing/confirm, and the server asks Stripe itself for the card and the charge
// result. Cards stay at Stripe; only the brand and last 4 digits are stored.
// Uses the same Stripe key and service-role database access as the Developer API billing.
const { createClient } = require('@supabase/supabase-js');

const STRIPE_API = 'https://api.stripe.com/v1';
const PRODUCT = 'erpjoy_plan';
const DEFAULT_ORIGIN = 'https://app.erpjoy.com';
// Where Stripe may send people back to: the live app, this project's Vercel previews, local dev
const ORIGIN_OK = [
  /^https:\/\/app\.erpjoy\.com$/,
  /^https:\/\/multi-saas-frontend-[a-z0-9]+-boomboomlegacy25-4771s-projects\.vercel\.app$/,
  /^http:\/\/localhost:\d{2,5}$/
];

const ready = () => Boolean(process.env.STRIPE_SECRET_KEY && process.env.SUPABASE_SERVICE_ROLE_KEY);

class PlanBillingError extends Error {
  constructor(message, status = 400) { super(message); this.status = status; }
}

let db = null;
const rpc = async (name, args) => {
  if (!db) {
    db = createClient(process.env.SUPABASE_URL, process.env.SUPABASE_SERVICE_ROLE_KEY, {
      auth: { persistSession: false, autoRefreshToken: false }
    }).schema('integrations');
  }
  const { data, error } = await db.rpc(name, args);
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
    const err = new PlanBillingError(json?.error?.message || `Stripe ${response.status}`, response.status >= 500 ? 502 : 400);
    err.stripe = json?.error;
    throw err;
  }
  return json;
};

const originOf = (value) => {
  const origin = typeof value === 'string' ? value.trim().replace(/\/+$/, '') : '';
  return ORIGIN_OK.some((re) => re.test(origin)) ? origin : DEFAULT_ORIGIN;
};

const customerFor = async (tenantId, info) => {
  if (info.customer) return info.customer;
  const made = await stripe('POST', '/customers', {
    name: info.name || undefined,
    email: info.email || undefined,
    metadata: { erpjoy_tenant_id: tenantId, product: PRODUCT }
  }, `erpjoy-plan-customer-${tenantId}`);
  await rpc('plan_billing_set_customer', { p_tenant: tenantId, p_customer: made.id });
  return made.id;
};

// The customer's default card, as Stripe has it now (set by the billing portal)
const cardOf = async (customer) => {
  const c = await stripe('GET', `/customers/${customer}`);
  const pmId = c?.invoice_settings?.default_payment_method;
  if (!pmId) return null;
  const pm = typeof pmId === 'string' ? await stripe('GET', `/payment_methods/${pmId}`) : pmId;
  return pm?.card ? { brand: pm.card.brand || 'card', last4: pm.card.last4 || '????' } : { brand: 'card', last4: '????' };
};

const record = (tenantId, status, invoice, url, error) =>
  rpc('plan_billing_record', { p_tenant: tenantId, p_status: status, p_invoice: invoice, p_url: url || null, p_error: error || null });

// Pay one invoice we made before. Returns null when it can no longer be paid (voided), so a new
// one is made instead. Our invoices don't auto-advance, so Stripe never retries them on its own:
// this service is the only thing that charges, and it never leaves two open invoices for one month.
const settle = async (tenantId, invoiceId) => {
  let inv = await stripe('GET', `/invoices/${invoiceId}`);
  if (inv.metadata?.product !== PRODUCT) return null;
  if (inv.status === 'draft') inv = await stripe('POST', `/invoices/${invoiceId}/finalize`, { auto_advance: 'false' });
  if (inv.status === 'paid') return record(tenantId, 'paid', inv.id, inv.hosted_invoice_url);
  if (inv.status !== 'open') return null;
  try {
    const paid = await stripe('POST', `/invoices/${inv.id}/pay`);
    if (paid.status !== 'paid') throw new PlanBillingError('The payment didn’t go through');
    return record(tenantId, 'paid', inv.id, paid.hosted_invoice_url);
  } catch (error) {
    return record(tenantId, 'failed', inv.id, inv.hosted_invoice_url, error.stripe?.message || error.message);
  }
};

// One month's charge: retry the open invoice of a failed charge, else bill the next month. The tag
// (company + period start + price) makes a repeated call return the same invoice, not a second one.
const chargeMonth = async (tenantId, sub) => {
  if (sub.last_invoice && (sub.status === 'quoted' || sub.status === 'past_due')) {
    const done = await settle(tenantId, sub.last_invoice);
    if (done) return done;
  }
  const start = sub.paid_through && new Date(sub.paid_through) > new Date() ? new Date(sub.paid_through) : new Date();
  const period = start.toISOString().slice(0, 10);
  const tag = `${tenantId}-${period}-${sub.amount_cents}`;
  const label = start.toLocaleString('en-US', { month: 'long', year: 'numeric', timeZone: 'UTC' });
  const invoice = await stripe('POST', '/invoices', {
    customer: sub.customer,
    collection_method: 'charge_automatically',
    auto_advance: 'false',
    pending_invoice_items_behavior: 'exclude',
    currency: sub.currency,
    description: `ErpJoy plan, month from ${period}`,
    metadata: { product: PRODUCT, erpjoy_tenant_id: tenantId, period }
  }, `erpjoy-plan-inv-${tag}`);
  if (invoice.status === 'draft' && !(invoice.lines?.data || []).length) {
    await stripe('POST', '/invoiceitems', {
      customer: sub.customer,
      invoice: invoice.id,
      amount: sub.amount_cents,
      currency: sub.currency,
      description: `ErpJoy plan, ${label}`
    }, `erpjoy-plan-item-${tag}`);
  }
  return (await settle(tenantId, invoice.id))
    || record(tenantId, 'failed', invoice.id, null, 'The invoice could not be charged');
};

// ---- Routes for signed-in owners and admins (after the tenant middleware) ----
const tenantRoutes = (app) => {
  // public.my_upgrade checks owner/admin rights as the signed-in user before anything else
  const asManager = async (req) => {
    const { data, error } = await req.db.schema('public').rpc('my_upgrade', { p_tenant: req.tenantId });
    if (error) throw error;
    return data;
  };
  const reply = (res, error) => {
    if (error instanceof PlanBillingError) {
      if (error.stripe) console.error('[plan billing stripe]', error.message);
      return res.status(error.status).json({ error: error.stripe ? 'The card step could not be finished. Please try again.' : error.message });
    }
    if (error?.code === 'P0001' || error?.code === '42501') return res.status(403).json({ error: error.message || 'You don’t have access to that' });
    console.error('[plan billing]', error);
    res.status(400).json({ error: 'That didn’t work. Please try again.' });
  };
  const needQuote = (mine) => {
    if (!mine?.amount_cents || !['quoted', 'active', 'past_due'].includes(mine.status)) {
      throw new PlanBillingError('Your price isn’t ready yet. We’ll let you know as soon as it is.');
    }
  };

  // Stripe's page to add or change the card (billing portal, so no Checkout access is needed)
  app.post('/plan-billing/card', async (req, res) => {
    try {
      const mine = await asManager(req);
      needQuote(mine);
      if (!ready()) throw new PlanBillingError('Card payments aren’t switched on yet', 503);
      const info = await rpc('plan_billing_info', { p_tenant: req.tenantId });
      const customer = await customerFor(req.tenantId, info);
      const back = `${originOf(req.body?.origin)}/dashboard/setup/plan?card=saved`;
      const session = await stripe('POST', '/billing_portal/sessions', {
        customer,
        return_url: back,
        flow_data: { type: 'payment_method_update', after_completion: { type: 'redirect', redirect: { return_url: back } } }
      });
      res.json({ url: session.url });
    } catch (error) { reply(res, error); }
  });

  // Back from Stripe: record the card, and charge the first month (or a past-due one) right away
  app.post('/plan-billing/confirm', async (req, res) => {
    try {
      const mine = await asManager(req);
      needQuote(mine);
      if (!ready()) throw new PlanBillingError('Card payments aren’t switched on yet', 503);
      const info = await rpc('plan_billing_info', { p_tenant: req.tenantId });
      if (!info?.customer) throw new PlanBillingError('Add your card first');
      const card = await cardOf(info.customer);
      if (!card) throw new PlanBillingError('No card was saved. Please add your card again.');
      await rpc('plan_billing_set_card', { p_tenant: req.tenantId, p_brand: card.brand, p_last4: card.last4 });
      const due = mine.status === 'quoted' || mine.status === 'past_due'
        || (mine.status === 'active' && mine.paid_through && new Date(mine.paid_through) <= new Date());
      if (due) await chargeMonth(req.tenantId, info);
      res.json(await asManager(req));
    } catch (error) { reply(res, error); }
  });

  // Stripe's billing portal: change card, download invoices and receipts
  app.post('/plan-billing/portal', async (req, res) => {
    try {
      await asManager(req);
      if (!ready()) throw new PlanBillingError('Card payments aren’t switched on yet', 503);
      const info = await rpc('plan_billing_info', { p_tenant: req.tenantId });
      if (!info?.customer) throw new PlanBillingError('Add your card first');
      const session = await stripe('POST', '/billing_portal/sessions', {
        customer: info.customer,
        return_url: `${originOf(req.body?.origin)}/dashboard/setup/plan`
      });
      res.json({ url: session.url });
    } catch (error) { reply(res, error); }
  });
};

// ---- Monthly charges: every active subscription past its paid-through date, and past-due retries ----
let running = false;
const runPlanCharges = async () => {
  if (!ready() || running) return;
  running = true;
  try {
    const due = (await rpc('plan_billing_due', {})) || [];
    for (const sub of due) {
      try {
        await chargeMonth(sub.tenant_id, sub);
      } catch (error) {
        console.error('[plan billing charge]', sub.tenant_id, error.message);
      }
    }
  } finally {
    running = false;
  }
};

const startPlanCharger = () => {
  const tick = () => runPlanCharges().catch((e) => console.error('[plan billing run]', e.message));
  setTimeout(tick, 45 * 1000);
  setInterval(tick, 60 * 60 * 1000);
};

module.exports = { tenantRoutes, startPlanCharger, originOf };

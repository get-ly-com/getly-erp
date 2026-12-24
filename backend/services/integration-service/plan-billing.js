// ErpJoy plan billing (migration 6828): a company on a quoted monthly price saves a card on Stripe's
// own page, and is charged at once and then every month. No webhook is needed: after the card page
// the app calls /plan-billing/confirm, and the server asks Stripe itself for the card and the charge
// result. Cards stay at Stripe; only the brand and last 4 digits are stored.
// Uses the same Stripe key and billing server key (SERVER_KEY_BILLING, via public.svc_call) as the
// Developer API billing; no service-role key (migration 3214). The functions are on the billing
// key's allow-list (migration 6830).
const { PRODUCT, PlanBillingError, ready, rpc, stripe } = require('./plan-stripe');
const { runRefunds } = require('./plan-refunds');

const DEFAULT_ORIGIN = 'https://app.erpjoy.com';
// Where Stripe may send people back to: the live app, this project's Vercel previews, local dev
const ORIGIN_OK = [
  /^https:\/\/app\.erpjoy\.com$/,
  /^https:\/\/multi-saas-frontend-[a-z0-9]+-boomboomlegacy25-4771s-projects\.vercel\.app$/,
  /^http:\/\/localhost:\d{2,5}$/
];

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

// What the company may read: a bank's answer as it is, anything technical as one plain sentence (the details are logged)
const reasonFor = (error) => (error.stripe?.type === 'card_error' ? error.stripe.message : error.forCompany) || 'The payment could not be finished. We will try again.';

const PAYABLE = ['quoted', 'active', 'past_due'];
const isDue = (info) => info.status === 'quoted' || info.status === 'past_due'
  || (info.status === 'active' && info.paid_through && new Date(info.paid_through) <= new Date());

// Pay one of our invoices. Returns null when it can't be paid (voided, or not ours). Our invoices
// never auto-advance, so Stripe doesn't retry them on its own: only this service charges. The
// database credits each invoice once (6829), so settling the same invoice twice never adds a month.
const settle = async (tenantId, given) => {
  let inv = given;
  if (inv.metadata?.product !== PRODUCT || inv.metadata?.erpjoy_tenant_id !== tenantId) return null;
  if (inv.status === 'draft') inv = await stripe('POST', `/invoices/${inv.id}/finalize`, { auto_advance: 'false' });
  if (inv.status === 'paid') return record(tenantId, 'paid', inv.id, inv.hosted_invoice_url);
  if (inv.status !== 'open') return null;
  // Look again right before the card is charged: the plan may have been stopped, and Stripe may have added an old balance
  const info = await rpc('plan_billing_info', { p_tenant: tenantId });
  if (!PAYABLE.includes(info?.status)) return dropInvoice(tenantId, inv.id);
  if (info.last_invoice === inv.id && inv.amount_due !== info.last_total_cents) return refuseTotal(tenantId, inv.id);
  try {
    const paid = await stripe('POST', `/invoices/${inv.id}/pay`);
    if (paid.status !== 'paid') throw Object.assign(new Error('Not paid'), { forCompany: 'The payment didn’t go through' });
    return record(tenantId, 'paid', paid.id, paid.hosted_invoice_url);
  } catch (error) {
    // Paid a moment ago by another tab or the monthly run? Ask Stripe before calling it a failure.
    const now = await stripe('GET', `/invoices/${inv.id}`).catch(() => null);
    if (now?.status === 'paid') return record(tenantId, 'paid', now.id, now.hosted_invoice_url);
    console.error('[plan billing pay]', inv.id, error.message);
    return record(tenantId, 'failed', inv.id, inv.hosted_invoice_url, reasonFor(error));
  }
};

// A draft we deleted is gone at Stripe
const invoiceNow = (invoiceId) => stripe('GET', `/invoices/${invoiceId}`).catch((error) => {
  if (error.stripe?.code === 'resource_missing') return { id: invoiceId, status: 'deleted' };
  throw error;
});

// Never charge anything but the total the database worked out
const refuseTotal = async (tenantId, invoiceId) => {
  await dropInvoice(tenantId, invoiceId);
  throw new PlanBillingError('The invoice did not add up, so nothing was charged. We will try again.');
};

// An invoice we will not collect any more. Paid while we looked? Then it counts as paid. Otherwise it is cancelled at
// Stripe first and only then in the database, which gives its credit back (9500).
const dropInvoice = async (tenantId, invoiceId) => {
  const inv = await invoiceNow(invoiceId);
  if (inv.status === 'paid') return settle(tenantId, inv);
  if (['open', 'uncollectible'].includes(inv.status)) await stripe('POST', `/invoices/${invoiceId}/void`);
  if (inv.status === 'draft') await stripe('DELETE', `/invoices/${invoiceId}`);
  await rpc('plan_billing_void', { p_tenant: tenantId, p_invoice: invoiceId });
  return null;
};

// The last invoice, if it is still unpaid: pay it when it was made for today's price, discount and credit, else cancel it
const finishLast = async (tenantId, info) => {
  if (info.last_invoice_current && PAYABLE.includes(info.status)) {
    const inv = await invoiceNow(info.last_invoice);
    // Paid or failed, this was the charge for the period: never make a second invoice beside it. A draft may miss lines.
    if (inv.status === 'paid' || (inv.status === 'open' && inv.total === info.last_total_cents)) return settle(tenantId, inv);
  }
  return dropInvoice(tenantId, info.last_invoice);
};

// What the invoice says, line by line. The amounts come from the database (plan_billing_prepare).
const linesOf = (due, label) => [
  { key: 'item', amount: due.price_cents, description: `ErpJoy plan, ${label}` },
  { key: 'discount', amount: -due.discount_cents, description: 'Discount' },
  { key: 'credit', amount: -due.credit_cents, description: 'Credit' }
].filter((line) => line.amount !== 0);

// A new invoice for the next period. It is recorded before it is paid, so a crash in between is settled from that same
// invoice next time.
const chargeNew = async (tenantId, info) => {
  const period = info.status === 'quoted' || !info.paid_through ? `first-${info.quoted_at}` : String(info.paid_through).slice(0, 10);
  // The number of earlier charges keeps a new invoice apart from a cancelled one for the same period
  const tag = `${tenantId}-${period}-${info.charges}-${info.amount_cents}-${info.currency}`.replace(/[^A-Za-z0-9-]/g, '');
  const start = info.paid_through && new Date(info.paid_through) > new Date() ? new Date(info.paid_through) : new Date();
  const label = start.toLocaleString('en-US', { month: 'long', year: 'numeric', timeZone: 'UTC' });
  const invoice = await stripe('POST', '/invoices', {
    customer: info.customer,
    collection_method: 'charge_automatically',
    auto_advance: 'false',
    pending_invoice_items_behavior: 'exclude',
    currency: info.currency,
    description: `ErpJoy plan, ${label}`,
    metadata: { product: PRODUCT, erpjoy_tenant_id: tenantId, period }
  }, `erpjoy-plan-inv-${tag}`);
  const due = await rpc('plan_billing_prepare', { p_tenant: tenantId, p_invoice: invoice.id, p_url: invoice.hosted_invoice_url || null });
  for (const { key, amount, description } of linesOf(due, label)) {
    await stripe('POST', '/invoiceitems', { customer: info.customer, invoice: invoice.id, amount, currency: due.currency, description },
      `erpjoy-plan-${key}-${invoice.id}`);
  }
  const filled = await stripe('GET', `/invoices/${invoice.id}`);
  if (filled.status !== 'paid' && filled.total !== due.total_cents) return refuseTotal(tenantId, invoice.id);
  return (await settle(tenantId, filled))
    || record(tenantId, 'failed', invoice.id, null, 'The invoice could not be charged');
};

// Charge what is due for one company: first finish its last invoice, then, if a payment is still due, make a new one
const chargeOnce = async (tenantId) => {
  let info = await rpc('plan_billing_info', { p_tenant: tenantId });
  if (!info?.customer || !info.amount_cents || !info.currency) throw new PlanBillingError('Add your card first');
  if (info.last_invoice && !info.last_invoice_credited && !info.last_invoice_void) {
    const done = await finishLast(tenantId, info);
    if (done) return done;
    info = await rpc('plan_billing_info', { p_tenant: tenantId });
  }
  return isDue(info) ? chargeNew(tenantId, info) : info;
};

// One charge at a time per company: the card page and the hourly run share the same one
const charging = new Map();
const chargeMonth = (tenantId) => {
  if (!charging.has(tenantId)) charging.set(tenantId, chargeOnce(tenantId).finally(() => charging.delete(tenantId)));
  return charging.get(tenantId);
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
      if (isDue(info)) await chargeMonth(req.tenantId);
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
    // Unpaid 7 days past the paid-through date: back to free. Then cancel the open invoices of every ended plan.
    await rpc('plan_billing_lapse', {});
    for (const old of (await rpc('plan_billing_to_void', {})) || []) {
      await dropInvoice(old.tenant_id, old.invoice).catch((error) => console.error('[plan billing cancel]', old.invoice, error.message));
    }
    // First payments that were cut off: paid at Stripe after all? Then the month counts. The card is not charged here.
    for (const cut of (await rpc('plan_billing_unsure', {})) || []) {
      await invoiceNow(cut.invoice).then((inv) => (inv.status === 'paid' ? settle(cut.tenant_id, inv) : null))
        .catch((error) => console.error('[plan billing check]', cut.invoice, error.message));
    }
    const due = (await rpc('plan_billing_due', {})) || [];
    for (const sub of due) {
      try {
        await chargeMonth(sub.tenant_id);
      } catch (error) {
        // Recorded, so the company goes past due and then lapses instead of staying paid for free
        console.error('[plan billing charge]', sub.tenant_id, error.message);
        const now = await rpc('plan_billing_info', { p_tenant: sub.tenant_id }).catch(() => null);
        if (now && !isDue(now)) continue;   // it was paid in the meantime
        await record(sub.tenant_id, 'failed', null, null, reasonFor(error))
          .catch((e) => console.error('[plan billing record]', e.message));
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
  // Refunds an admin asked for (9500)
  const refunds = () => runRefunds().catch((e) => console.error('[plan refunds]', e.message));
  setTimeout(refunds, 30 * 1000);
  setInterval(refunds, 2 * 60 * 1000);
};

module.exports = { tenantRoutes, startPlanCharger, originOf, chargeMonth, runPlanCharges };

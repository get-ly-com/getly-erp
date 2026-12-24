// Refunds of plan payments (migration 9500). An admin's request is written in the database first; this sends it to Stripe
// and records the answer. A refund carries our id, and we look for it before asking, so a crash or a lost answer never
// refunds twice.
const { PRODUCT, PlanBillingError, ready, rpc, stripe } = require('./plan-stripe');

const DONE = { succeeded: 'done', failed: 'failed', canceled: 'failed' };   // anything else is still on its way

// The payment behind an invoice. Newer Stripe versions keep it in a list of its own.
const paymentOf = async (refund) => {
  const inv = await stripe('GET', `/invoices/${refund.invoice}`);
  if (inv.metadata?.product !== PRODUCT || inv.metadata?.erpjoy_tenant_id !== refund.tenant_id) throw new PlanBillingError('That invoice is not a plan payment of this company');
  if (inv.currency !== refund.currency) throw new PlanBillingError('The currency does not match the invoice');
  const idOf = (value) => (typeof value === 'string' ? value : value?.id);
  if (inv.payment_intent) return { payment_intent: idOf(inv.payment_intent) };
  if (inv.charge) return { charge: idOf(inv.charge) };
  const list = await stripe('GET', '/invoice_payments', { invoice: refund.invoice, status: 'paid', limit: 10 });
  const paid = (list.data || []).map((p) => p.payment).find((p) => p?.payment_intent || p?.charge);
  if (!paid) throw new PlanBillingError('There is no card payment on this invoice');
  return paid.payment_intent ? { payment_intent: idOf(paid.payment_intent) } : { charge: idOf(paid.charge) };
};

const askStripe = async (refund) => {
  if (refund.stripe_refund) return stripe('GET', `/refunds/${refund.stripe_refund}`);
  const payment = await paymentOf(refund);
  const earlier = await stripe('GET', '/refunds', { ...payment, limit: 100 });
  const mine = (earlier.data || []).find((r) => r.metadata?.erpjoy_refund_id === refund.id);
  return mine || stripe('POST', '/refunds', { ...payment, amount: refund.amount_cents, metadata: { product: PRODUCT, erpjoy_refund_id: refund.id } }, `erpjoy-plan-refund-${refund.id}`);
};

// Stripe said no, so asking again gives the same answer. Not a wrong key, too many calls, the same request still running
// elsewhere (409) or a lost connection.
const NOT_FINAL = [401, 403, 409, 429];
const isFinal = (error) => error instanceof PlanBillingError && error.status < 500 && !NOT_FINAL.includes(error.http)
  && (!error.stripe || (error.stripe.type === 'invalid_request_error' && error.stripe.code !== 'rate_limit' && !/permission|api key/i.test(error.stripe.message || '')));

const sendRefund = async (refund) => {
  const save = (status, id, error) => rpc('plan_refund_record', { p_refund: refund.id, p_status: status, p_stripe: id || null, p_error: error || null });
  try {
    const made = await askStripe(refund);
    await save(DONE[made.status] || 'sent', made.id, made.failure_reason ? `Stripe: ${made.failure_reason}` : null);
  } catch (error) {
    console.error('[plan refund]', refund.id, error.message);
    // Not final: it keeps its place and is tried again, and the admin sees why
    await save(!refund.stripe_refund && isFinal(error) ? 'failed' : 'waiting', null, error.stripe?.message || error.message);
  }
};

let running = false;
const runRefunds = async () => {
  if (!ready() || running) return;
  running = true;
  try {
    for (const refund of (await rpc('plan_refunds_due', {})) || []) await sendRefund(refund);
  } finally {
    running = false;
  }
};

module.exports = { runRefunds };

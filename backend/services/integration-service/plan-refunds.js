// Refunds of plan payments (migration 9500). An admin's request is written in the database first; this sends it to Stripe
// and records the answer. A refund carries our id, and we look for it before asking, so a crash or a lost answer never
// refunds twice. The Stripe account may hold a refund until a person approves it there. Then we remember that request
// (migration 9501), ask what became of it, and never ask for the refund again.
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

// Why a held refund will not happen any more
const ENDED = {
  rejected: 'It was turned down in Stripe.', canceled: 'The approval request was cancelled in Stripe.',
  expired: 'Nobody approved it in Stripe in time. Start the refund again.', failed: 'It was approved, but Stripe could not make the refund.'
};

// Returns why the refund ended, or null while it waits for a person. The request is saved before we look at it, so it is
// never lost. A look that goes wrong is a plain error: it says nothing about the refund, so that keeps waiting.
const followApproval = async (refund, id) => {
  const save = (url) => rpc('plan_refund_approval', { p_refund: refund.id, p_approval: id, p_url: url });
  if (refund.approval !== id) await save(null);
  const request = await stripe('GET', `/v2/core/approval_requests/${id}`)
    .catch((error) => { throw new Error(`Could not look up the approval: ${error.message}`); });
  if (request.status === 'requires_review') { await save(request.dashboard_url || null); return null; }
  if (ENDED[request.status]) return ENDED[request.status];
  throw new Error(['approved', 'succeeded'].includes(request.status) ? 'It was approved in Stripe, but we can’t see the refund there yet.'
    : `Stripe says this about the approval: ${request.status}`);
};

const askStripe = async (refund) => {
  if (refund.stripe_refund) return stripe('GET', `/refunds/${refund.stripe_refund}`);
  const payment = await paymentOf(refund);
  const earlier = await stripe('GET', '/refunds', { ...payment, limit: 100 });
  const mine = (earlier.data || []).find((r) => r.metadata?.erpjoy_refund_id === refund.id);
  if (mine) return mine;
  if (refund.approval) return { held: refund.approval };
  return stripe('POST', '/refunds', { ...payment, amount: refund.amount_cents, metadata: { product: PRODUCT, erpjoy_refund_id: refund.id } }, `erpjoy-plan-refund-${refund.id}`)
    .catch((error) => {
      if (error.stripe?.code === 'approval_required' && error.stripe.approval_request_id) return { held: error.stripe.approval_request_id };
      throw error;
    });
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
    if (made.held) {
      const ended = await followApproval(refund, made.held);
      if (ended) await save('failed', null, ended);
      return;
    }
    await save(DONE[made.status] || 'sent', made.id, made.failure_reason ? `Stripe: ${made.failure_reason}` : null);
  } catch (error) {
    console.error('[plan refund]', refund.id, error.message);
    // Not final: it keeps its place and is tried again, and the admin sees why. A held refund can still be approved, so only
    // the answer to its approval request ends it.
    await save(!refund.stripe_refund && !refund.approval && isFinal(error) ? 'failed' : 'waiting', null, error.stripe?.message || error.message);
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

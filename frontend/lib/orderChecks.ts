// Plain-English wording for the order approval engine's checks (core_automation.order_decisions.evaluated_data,
// written by process_order_autonomous_godmode in migration 4610). Used by /dashboard/shop/order-checks.

export type CheckLine = { key: string; label: string; text: string; tone: 'ok' | 'bad' | 'note' };

// [label, badge class]
export const SEVERITY: Record<string, [string, string]> = {
  critical: ['Urgent', 'urgent'],
  high: ['High', 'overdue'],
  medium: ['Medium', 'pending'],
  low: ['Low', 'info']
};

export const TYPE_LABEL: Record<string, string> = {
  amount_exceeds_threshold: 'Large order',
  policy_mismatch: 'Over the auto-approve limit',
  unverified_customer: 'Customer not verified',
  duplicate: 'Possible duplicate',
  payment_failed: 'Payment failed',
  manual_requested: 'Sent for a person to check',
  fraud_detected: 'Unusual ordering pattern',
  missing_data: 'Missing information'
};

const money = (value: unknown, currency?: string) => {
  const n = Number(value);
  if (!Number.isFinite(n)) return String(value ?? '');
  try {
    return n.toLocaleString('en', { style: 'currency', currency: currency || 'USD' });
  } catch {
    return `${n.toFixed(2)} ${currency || ''}`.trim();
  }
};

// Rule names are stored as snake_case ids ("escalate_large_5000_plus"); show them as words.
export const ruleWords = (name?: string | null) => (name || '').replace(/_/g, ' ').replace(/\s+/g, ' ').trim();

// "Rule matched: escalate_mid_range" -> "Rule matched: escalate mid range"
export const reasonText = (reason?: string | null) => ruleWords(reason) || 'No reason was recorded.';

export function dueLabel(dueAt?: string | null, now: number = Date.now()): { text: string; late: boolean } {
  if (!dueAt) return { text: 'No due time', late: false };
  const diff = new Date(dueAt).getTime() - now;
  if (!Number.isFinite(diff)) return { text: 'No due time', late: false };
  const mins = Math.round(Math.abs(diff) / 60000);
  const span = mins < 1 ? 'under a minute' : mins < 60 ? `${mins} min` : mins < 48 * 60 ? `${Math.round(mins / 60)} h` : `${Math.round(mins / 1440)} days`;
  return diff >= 0 ? { text: `Due in ${span}`, late: false } : { text: `Overdue by ${span}`, late: true };
}

export function describeChecks(checks: any, ruleName?: string | null): CheckLine[] {
  if (!checks || typeof checks !== 'object') return [];
  const out: CheckLine[] = [];
  const cur = checks.currency || undefined;

  // Amount and currency
  if (checks.base_amount == null) {
    out.push({ key: 'amount', label: 'Amount', tone: 'bad', text: `${money(checks.amount, cur)}. There is no exchange rate for ${cur || 'this currency'}, so it couldn’t be compared with your limits.` });
  } else if (Number(checks.base_amount) !== Number(checks.amount)) {
    out.push({ key: 'amount', label: 'Amount', tone: 'note', text: `${money(checks.amount, cur)}, which is ${Number(checks.base_amount).toLocaleString('en', { maximumFractionDigits: 2 })} in your home currency.` });
  } else {
    out.push({ key: 'amount', label: 'Amount', tone: 'note', text: `${money(checks.amount, cur)}.` });
  }

  // Which approval rule matched
  if (ruleName) out.push({ key: 'rule', label: 'Approval rule', tone: 'note', text: `“${ruleWords(ruleName)}” matched this order.` });

  // Order rate (velocity)
  const v = checks.velocity || {};
  if (v.skipped) {
    out.push({ key: 'velocity', label: 'How often this customer orders', tone: 'note', text: v.skipped === 'no customer' ? 'Not checked: the order isn’t linked to a customer record.' : `Not checked (${v.skipped}).` });
  } else if (v.has_violations) {
    const names = (Array.isArray(v.violations) ? v.violations : []).map((x: any) => x?.rule || x?.rule_name).filter(Boolean);
    out.push({ key: 'velocity', label: 'How often this customer orders', tone: 'bad', text: `Over your limit${names.length ? `: ${names.join('; ')}` : ''}.` });
  } else {
    out.push({ key: 'velocity', label: 'How often this customer orders', tone: 'ok', text: 'Within your limits.' });
  }

  // Duplicate in 24 hours
  if (checks.duplicate_24h) {
    out.push({ key: 'duplicate', label: 'Duplicate order', tone: 'bad', text: 'Same customer, items and amount as another order in the last 24 hours.' });
  } else if (!checks.customer_id) {
    out.push({ key: 'duplicate', label: 'Duplicate order', tone: 'note', text: 'Not checked: the order isn’t linked to a customer record.' });
  } else {
    out.push({ key: 'duplicate', label: 'Duplicate order', tone: 'ok', text: 'No matching order from this customer in the last 24 hours.' });
  }

  // Stock
  const st = checks.stock || {};
  const lines = Array.isArray(checks.items) ? checks.items.length : 0;
  const short = Array.isArray(st.short) ? st.short : [];
  if (short.length) {
    out.push({ key: 'stock', label: 'Stock', tone: 'bad', text: `Not enough stock: ${short.map((x: any) => `${x.sku || 'item'} (wanted ${x.wanted}, ${x.on_hand} on hand)`).join(', ')}.` });
  } else if (lines === 0) {
    out.push({ key: 'stock', label: 'Stock', tone: 'note', text: 'Not checked: the order has no item lines.' });
  } else if (Number(st.unmatched_lines) > 0) {
    out.push({ key: 'stock', label: 'Stock', tone: 'note', text: `${st.unmatched_lines} of ${lines} lines aren’t linked to a stock item, so they weren’t checked. The rest are in stock.` });
  } else {
    out.push({ key: 'stock', label: 'Stock', tone: 'ok', text: 'Everything on the order is in stock.' });
  }

  if (checks.country) out.push({ key: 'country', label: 'Country', tone: 'note', text: String(checks.country) });
  return out;
}

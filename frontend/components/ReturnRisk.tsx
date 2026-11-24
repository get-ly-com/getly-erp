import { amount } from '@/components/ShopNav';

// Return risk for one shopper (commerce.customer_return_risk / customer_return_risks, migration 1517).
// Rules only, and it only informs: nothing here stops a refund.
const LABEL: Record<string, string> = { high: 'High return risk', medium: 'Some returns', low: 'Low return risk' };
const TONE: Record<string, string> = { high: 'urgent', medium: 'pending', low: 'void' };

export function riskCounts(r: any) {
  if (!r) return '';
  const share = r.refunded_share_180_pct != null ? ` · ${r.refunded_share_180_pct}% refunded` : '';
  return `${r.orders_180} ${r.orders_180 === 1 ? 'order' : 'orders'}, ${r.refunds_180} ${r.refunds_180 === 1 ? 'refund' : 'refunds'} in 180 days${share}`;
}

export function riskTitle(r: any) {
  if (!r) return '';
  return `${r.rule} All time: ${r.orders} orders, ${r.refunds} refunds, ${amount(r.refunded, r.currency)} refunded of ${amount(r.spend, r.currency)} paid.`
    + (r.matched_by?.length ? ` Matched by ${r.matched_by.join(', ')}.` : ' No email or phone to match other orders.');
}

// Small badge with the counts underneath; hover or focus shows the rule that set the level
export default function ReturnRiskBadge({ risk, compact }: { risk: any; compact?: boolean }) {
  if (!risk) return null;
  return (
    <span title={riskTitle(risk)} tabIndex={0} style={{ display: 'inline-block' }}>
      <span className={`badge ${TONE[risk.level] || 'void'}`}>{LABEL[risk.level] || risk.level}</span>
      {!compact && <span className="muted small" style={{ display: 'block' }}>{riskCounts(risk)}</span>}
    </span>
  );
}

// Fuller box for the order drawer
export function ReturnRiskBox({ risk }: { risk: any }) {
  if (!risk) return null;
  return (
    <div aria-label="Return risk for this shopper"
      style={{ display: 'grid', gap: 4, marginTop: 10, padding: '10px 12px', borderRadius: 'var(--r-md)', background: 'var(--sunken)', fontSize: 'var(--text-sm)' }}>
      <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
        <ReturnRiskBadge risk={risk} compact />
        <span className="muted small">{riskCounts(risk)}</span>
      </div>
      <small className="muted">
        All time: {risk.orders} {risk.orders === 1 ? 'order' : 'orders'}, {risk.refunds} {risk.refunds === 1 ? 'refund' : 'refunds'}, {amount(risk.refunded, risk.currency)} refunded of {amount(risk.spend, risk.currency)} paid.
        {' '}{risk.rule} This never blocks a refund.
      </small>
    </div>
  );
}

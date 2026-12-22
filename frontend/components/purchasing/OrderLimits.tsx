import { ops } from '@/components/OpsKit';
import { rpc } from '@/lib/db';
import { isMissingFunction } from '@/lib/purchaseOrder';

// Who approves purchase orders from which amount (migration 9161), inside Buying rules.

export type OrderLimit = { min_amount: string; approver: 'manager' | 'owner' | 'both'; needs_signature: boolean };

// null: the database doesn't have order limits yet, so the section stays hidden
export const loadOrderLimits = (): Promise<OrderLimit[] | null> =>
  rpc<OrderLimit[]>('procure', 'order_limits')
    .then((rows) => (rows || []).map((row) => ({ ...row, min_amount: String(Number(row.min_amount)) })))
    .catch((error) => {
      if (isMissingFunction(error)) return null;
      throw error;
    });

export const saveOrderLimits = (limits: OrderLimit[]) =>
  rpc('procure', 'save_order_limits', { p_rules: limits.filter((row) => row.min_amount !== '') });

export default function OrderLimitFields({
  value,
  onChange,
}: {
  value: OrderLimit[];
  onChange: (rows: OrderLimit[]) => void;
}) {
  const change = (index: number, patch: Partial<OrderLimit>) =>
    onChange(value.map((row, i) => (i === index ? { ...row, ...patch } : row)));
  return (
    <>
      <h3 className="small" style={{ margin: 'var(--s-4) 0 8px' }}>
        Who approves purchase orders
      </h3>
      <div className="stack" style={{ gap: 8 }}>
        {value.map((row, index) => (
          <div key={index} className={ops.row} style={{ flexWrap: 'wrap' }}>
            <span>From</span>
            <input
              aria-label="Order amount"
              type="number"
              min="0"
              step="0.01"
              required
              style={{ width: 120 }}
              value={row.min_amount}
              onChange={(e) => change(index, { min_amount: e.target.value })}
            />
            <select
              aria-label="Who approves the order"
              value={row.approver}
              onChange={(e) => change(index, { approver: e.target.value as OrderLimit['approver'] })}
            >
              <option value="manager">an owner or admin approves</option>
              <option value="owner">only the owner approves</option>
              <option value="both">two people approve, one of them an owner</option>
            </select>
            <label className={ops.row} style={{ fontWeight: 400 }}>
              <input
                type="checkbox"
                style={{ width: 'auto' }}
                checked={row.needs_signature}
                onChange={(e) => change(index, { needs_signature: e.target.checked })}
              />
              with a signature
            </label>
            <button
              type="button"
              className="icon-button"
              aria-label="Remove limit"
              onClick={() => onChange(value.filter((_, i) => i !== index))}
            >
              ×
            </button>
          </div>
        ))}
        {value.length < 10 && (
          <div>
            <button
              type="button"
              className="link"
              onClick={() => onChange([...value, { min_amount: '', approver: 'manager', needs_signature: false }])}
            >
              + Add a limit
            </button>
          </div>
        )}
      </div>
      <p className="muted small">
        Amounts are order totals in your own currency. Below the lowest amount, or with no limits, one owner or admin
        approves. A second currency uses your own exchange rate. Only the owner can change these limits. They don’t
        apply to orders made from an approved purchase request or called off an active supplier agreement.
      </p>
    </>
  );
}

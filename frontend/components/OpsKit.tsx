// Shared bits for the procurement, warehouse and planning pages in Inventory.
// Their rules live in the procure schema, so pages call it straight through rpc().
import { useCallback, useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { money } from '@/lib/api';
import s from '@/styles/operations.module.css';

export { s as ops };

// Loads one procure function and reloads it on demand
export function useProcure<T = any>(name: string, params: Record<string, unknown> = {}) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState('');
  const key = JSON.stringify(params);
  const load = useCallback(async () => {
    try {
      setData(await rpc<T>('procure', name, params));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [name, key]);
  useEffect(() => {
    load();
  }, [load]);
  return { data, error, reload: load, setError };
}

export const call = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('procure', name, params);

// 12.50 -> "12.5", 40.00 -> "40"
export const qty = (value: number | string | null | undefined) => {
  const n = Number(value || 0);
  return Number.isInteger(n) ? n.toLocaleString() : n.toLocaleString(undefined, { maximumFractionDigits: 2 });
};

export const pct = (value: number | string | null | undefined, digits = 1) =>
  value === null || value === undefined || value === '' ? null : `${Number(value).toFixed(digits).replace(/\.0+$/, '')}%`;

export const monthName = (iso: string, long = false) =>
  new Date(`${iso.slice(0, 10)}T00:00:00`).toLocaleDateString(undefined, long ? { month: 'long', year: 'numeric' } : { month: 'short' });

export const REQUEST_LABELS: Record<string, string> = {
  draft: 'Draft',
  pending: 'Waiting for approval',
  approved: 'Approved',
  rejected: 'Turned down',
  ordered: 'Ordered',
  cancelled: 'Cancelled'
};

export const REQUEST_CLASS: Record<string, string> = {
  draft: 'draft',
  pending: 'pending',
  approved: 'approved',
  rejected: 'rejected',
  ordered: 'posted',
  cancelled: 'cancelled'
};

export function RequestPill({ status }: { status: string }) {
  return <span className={`badge ${REQUEST_CLASS[status] || status}`}>{REQUEST_LABELS[status] || status}</span>;
}

// Budget for the month, account by account: what's spent, what's promised, and this request
export function BudgetCheck({ rows }: { rows: any[] }) {
  if (!rows.length) return null;
  return (
    <div className={s.budget}>
      {rows.map((row) => {
        if (!row.has_budget) {
          return (
            <div key={row.account_id} className={s.budgetRow}>
              <span>{row.account}</span>
              <span className="muted">No budget set this month</span>
            </div>
          );
        }
        const budget = Math.max(Number(row.budget), 0.01);
        const total = Number(row.spent) + Number(row.committed) + Number(row.this_request);
        const scale = Math.max(budget, total);
        const width = (value: number) => `${Math.max(0, (value / scale) * 100)}%`;
        return (
          <div key={row.account_id} className={s.budgetRow}>
            <span>{row.account}</span>
            <strong className={row.over ? s.bad : undefined}>
              {row.over ? `${money(-Number(row.left))} over` : `${money(row.left)} left`}
            </strong>
            <div className={`${s.track} ${row.over ? s.over : ''}`} role="img"
              aria-label={`Budget ${money(row.budget)}: spent ${money(row.spent)}, promised ${money(row.committed)}, this request ${money(row.this_request)}`}>
              <span className={s.spent} style={{ width: width(Number(row.spent)) }} />
              <span className={s.committed} style={{ width: width(Number(row.committed)) }} />
              <span className={s.mine} style={{ width: width(Number(row.this_request)) }} />
            </div>
            <div className={s.legend}>
              <span><i className={s.spent} style={{ background: 'var(--series-1)' }} />Spent {money(row.spent)}</span>
              <span><i style={{ background: 'var(--series-2)' }} />On orders and requests {money(row.committed)}</span>
              <span><i style={{ background: row.over ? 'var(--danger)' : 'var(--accent)' }} />This request {money(row.this_request)}</span>
              <span>Budget {money(row.budget)}</span>
            </div>
          </div>
        );
      })}
    </div>
  );
}

export function ScoreBadge({ score }: { score: number | null }) {
  if (score === null || score === undefined) return <span className="muted small">No deliveries yet</span>;
  const tone = score >= 85 ? s.high : score >= 65 ? s.mid : s.low;
  return <span className={`${s.score} ${tone}`} aria-label={`Score ${score} out of 100`}>{score}</span>;
}

// Where a pick list is: picked, packed, shipped
const STEPS = [
  { id: 'open', label: 'Pick' },
  { id: 'picked', label: 'Pack' },
  { id: 'packed', label: 'Ship' },
  { id: 'shipped', label: 'Shipped' }
];

export function PickSteps({ status }: { status: string }) {
  const at = STEPS.findIndex((step) => step.id === status);
  return (
    <div className={s.steps} aria-label={`Status: ${status}`}>
      {STEPS.map((step, index) => (
        <span key={step.id} style={{ display: 'contents' }}>
          {index > 0 && <span className={s.stepArrow} aria-hidden>›</span>}
          <span className={`${s.step} ${index < at || status === 'shipped' ? s.done : index === at ? s.now : ''}`}>{step.label}</span>
        </span>
      ))}
    </div>
  );
}

export const PICK_LABELS: Record<string, string> = { open: 'To pick', picked: 'Picked', packed: 'Packed', shipped: 'Shipped', cancelled: 'Cancelled' };
export const PICK_CLASS: Record<string, string> = { open: 'new', picked: 'pending', packed: 'pending', shipped: 'delivered', cancelled: 'cancelled' };

export function PickPill({ status }: { status: string }) {
  return <span className={`badge ${PICK_CLASS[status] || status}`}>{PICK_LABELS[status] || status}</span>;
}

// Accounts a purchase line can go to: expense or asset, not cash, receivables, depreciation or stock
export const buyAccounts = (accounts: any[]) =>
  accounts.filter((account) => ['expense', 'asset'].includes(account.type) && account.is_active && !account.is_cash
    && !['1200', '1300', '1400', '1590'].includes(account.code));

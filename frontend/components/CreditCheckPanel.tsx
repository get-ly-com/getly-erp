import Link from 'next/link';
import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

type CreditCheck = {
  credit_limit: number | null;
  owed: number;
  open_orders: number;
  oldest_overdue_days: number;
  hold_reason: string | null;
  terms: { block_over_limit?: boolean; hold_enabled?: boolean } | null;
};

// Shows a customer's credit position while an invoice is being written: limit, what they owe
// (invoices + open orders), what is left, and whether issuing this one will be blocked.
// Uses accounting.coll_credit_check, the same numbers the database guard (8617) uses.
export default function CreditCheckPanel({ customerId, amount, counts }: {
  customerId: string;
  amount: number; // this document in base currency
  counts: boolean; // false when the invoice is already sent, so it is already in what they owe
}) {
  const [check, setCheck] = useState<CreditCheck | null>(null);

  useEffect(() => {
    if (!customerId) { setCheck(null); return; }
    let current = true;
    rpc<CreditCheck>('accounting', 'coll_credit_check', { p_customer: customerId, p_amount: 0 })
      .then((data) => current && setCheck(data))
      .catch(() => current && setCheck(null)); // the guard on save still applies; the panel is a hint only
    return () => { current = false; };
  }, [customerId]);

  if (!check) return null;
  const limit = check.credit_limit == null ? null : Number(check.credit_limit);
  const already = Number(check.owed || 0) + Number(check.open_orders || 0);
  const after = already + (counts ? amount : 0);
  const blocks = Boolean(check.terms?.block_over_limit);
  const over = limit != null && after > limit;
  const overdueHold = check.hold_reason && !/credit limit/.test(check.hold_reason) ? check.hold_reason : null;

  if (limit == null && !overdueHold) return null;

  const stopped = Boolean(overdueHold) || (over && blocks);
  return (
    <div className={stopped ? 'error' : over ? 'warning' : 'muted'} role="status" style={{ margin: '12px 0' }}>
      {limit != null && (
        <p style={{ margin: 0 }}>
          Credit limit {money(limit)}. Owes {money(Number(check.owed || 0))}
          {Number(check.open_orders) > 0 && <> plus {money(Number(check.open_orders))} on open orders</>}.
          {' '}{counts && amount > 0 ? <>After this invoice: {money(after)}</> : <>Available: {money(Math.max(limit - already, 0))}</>}
          {over && <>, {money(after - limit)} over the limit</>}.
        </p>
      )}
      {overdueHold && <p style={{ margin: '4px 0 0' }}>{overdueHold}</p>}
      {stopped ? (
        <p style={{ margin: '4px 0 0' }}>You can save it as a draft, but it can't be sent until they pay or the hold is released in{' '}
          <Link href="/dashboard/accounting/collections">Collections</Link>.</p>
      ) : over ? (
        <p style={{ margin: '4px 0 0' }}>Blocking over the limit is off, so you can still send it.{' '}
          <Link href="/dashboard/accounting/collections">Change this in Collections</Link>.</p>
      ) : null}
    </div>
  );
}

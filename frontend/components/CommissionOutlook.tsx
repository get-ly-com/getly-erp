import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Commission so far this month, and what the next rate takes (migration 8905). Nothing shows for someone without commission rules.

type Outlook = {
  currency: string;
  earned: number;
  rate: number | null;
  next_pct: number | null;
  next_rate: number | null;
  next_needs: number | null;
};

export default function CommissionOutlook({ user }: { user?: string }) {
  const [data, setData] = useState<Outlook | null>(null);
  useEffect(() => {
    let live = true;
    setData(null);
    // An extra on this card: if it cannot load, the plan itself is still useful
    rpc<Outlook | null>('hr', 'commission_outlook', user ? { p_user: user } : {})
      .then((next) => live && setData(next))
      .catch(() => {});
    return () => {
      live = false;
    };
  }, [user]);

  if (!data) return null;
  const m = (value: number) => money(value, data.currency);
  return (
    <p style={{ margin: '12px 0 0' }}>
      Commission this month: <b>{m(data.earned)}</b>.
      {data.next_pct !== null && data.next_needs !== null && (
        <>
          {' '}
          Sell {m(data.next_needs)} more to reach {Number(data.next_pct)}% of target, and the rate on invoices goes from{' '}
          {Number(data.rate || 0)}% to {Number(data.next_rate)}% for the whole month.
        </>
      )}
    </p>
  );
}

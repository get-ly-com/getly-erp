import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Real Profit Today (migration 5301): one honest profit number for the month so far, from the books.
// Owners and admins only; everyone else gets nothing drawn.

type Profit = {
  money_visible: boolean; currency?: string; profit?: number; revenue?: number; expenses?: number;
  margin_pct?: number | null; last_profit?: number | null; sentence?: string;
  top_costs?: { name: string; amount: number }[];
  not_booked?: { draft_bills: number; draft_amount: number; documents_waiting: number };
};

export default function RealProfitCard({ tenant }: { tenant: string }) {
  const [p, setP] = useState<Profit | null>(null);
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    let live = true;
    setP(null); setFailed(false);
    rpc<Profit>('accounting', 'real_profit_today')
      .then((d) => live && setP(d))
      .catch(() => live && setFailed(true));
    return () => { live = false; };
  }, [tenant]);

  if (failed || !p || !p.money_visible) return null;
  const cur = p.currency || 'USD';
  const m = (v?: number | null) => compactMoney(Number(v) || 0, cur);
  const down = (p.profit || 0) < 0;

  return (
    <section className="card stack" aria-label="Real profit this month">
      <span className="muted">Real profit this month</span>
      <strong style={{ fontSize: 28, color: down ? 'var(--danger, #b42318)' : undefined }}>{m(p.profit)}</strong>
      <p style={{ margin: 0 }}>{p.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        Sales {m(p.revenue)} · Costs {m(p.expenses)}{p.margin_pct != null ? ` · Margin ${p.margin_pct}%` : ''}
      </p>
      {!!p.top_costs?.length && (
        <p className="muted" style={{ margin: 0 }}>Biggest costs: {p.top_costs.map((c) => `${c.name} ${m(c.amount)}`).join(', ')}</p>
      )}
      {!!p.not_booked?.documents_waiting && (
        <Link href="/dashboard/accounting/bill-inbox">{p.not_booked.documents_waiting} bills waiting in the inbox are not counted yet</Link>
      )}
      <Link href="/dashboard/accounting/reports">See the full profit and loss</Link>
    </section>
  );
}

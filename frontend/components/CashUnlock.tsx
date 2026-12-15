import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Cash unlock (5630): cash stuck in slow stock, overdue invoices and early supplier payments, ranked by cash freed.
// Reads analytics.cash_unlock, which reuses slow stock (197), open items (receivables and bills) and the 13-week
// forecast (1646). Hides until 5630 is applied or when the person can't see cash.

type StockItem = { item_id: string; sku: string; name: string; excess: number; cover_days: number | null; last_sale: string | null;
  tied_up: number; markdown_pct: number; new_price: number; freed: number };
type Invoice = { id: string; number: string; customer: string | null; due: string; days_late: number; amount: number };
type Supplier = { vendor_id: string; vendor: string | null; paid_early_count: number; avg_days_early: number; open_bills: number; amount: number; next_due: string };
type Move = { kind: 'stock' | 'receivables' | 'suppliers'; title: string; detail: string; takes: string; amount: number; count: number; link: string;
  items: (StockItem | Invoice | Supplier)[]; buckets?: { d1_30: number; d31_60: number; d61_90: number; d90_plus: number } };
export type CashUnlockResult = { currency: string; opening_cash: number; min_cash: number; lowest: number; gap: number; tight: boolean;
  moves: Move[]; total: number; covers_gap: boolean; notes: string[] };

function Rows({ m, cur }: { m: Move; cur: string }) {
  if (m.kind === 'stock') {
    return <ul className="small" style={{ margin: '6px 0 0', paddingLeft: 18 }}>{(m.items as StockItem[]).slice(0, 5).map((i) => (
      <li key={i.item_id}>{i.name} ({i.sku}): {i.excess} extra, {i.cover_days ? `${i.cover_days} days of cover` : 'no recent sales'}, sell at {money(i.new_price, cur)} ({i.markdown_pct}% off) for {money(i.freed, cur)}</li>
    ))}</ul>;
  }
  if (m.kind === 'receivables') {
    const b = m.buckets;
    return <>
      {b && <p className="small muted" style={{ margin: '6px 0 0' }}>1 to 30 days late {money(b.d1_30, cur)} · 31 to 60 {money(b.d31_60, cur)} · 61 to 90 {money(b.d61_90, cur)} · over 90 {money(b.d90_plus, cur)}</p>}
      <ul className="small" style={{ margin: '6px 0 0', paddingLeft: 18 }}>{(m.items as Invoice[]).slice(0, 5).map((i) => (
        <li key={i.id}>{i.customer || 'Customer'} {i.number}: {money(i.amount, cur)}, {i.days_late} day{i.days_late === 1 ? '' : 's'} late (due {formatDate(i.due)})</li>
      ))}</ul>
    </>;
  }
  return <ul className="small" style={{ margin: '6px 0 0', paddingLeft: 18 }}>{(m.items as Supplier[]).slice(0, 5).map((i) => (
    <li key={i.vendor_id}>{i.vendor || 'Supplier'}: paid {i.avg_days_early} days early on average, {money(i.amount, cur)} due from {formatDate(i.next_due)}</li>
  ))}</ul>;
}

export default function CashUnlock() {
  const [r, setR] = useState<CashUnlockResult | null>(null);
  useEffect(() => { rpc<CashUnlockResult>('analytics', 'cash_unlock').then(setR).catch(() => setR(null)); }, []);
  if (!r) return null;
  const cur = r.currency;

  return (
    <section className="card" id="cash-unlock">
      <h3 style={{ marginTop: 0 }}><NewTag />Cash unlock</h3>
      {r.moves.length === 0 ? (
        <p className="muted">Nothing stuck right now: no slow stock to clear, no overdue invoices and no suppliers you pay early.</p>
      ) : (
        <>
          <p className="small" style={{ marginTop: 0 }}>
            Up to <b>{money(r.total, cur)}</b> can be freed.{' '}
            {r.gap > 0
              ? <>Your lowest forecast cash is {money(r.lowest, cur)}, {money(r.gap, cur)} under your line; {r.covers_gap ? 'these moves cover it' : 'these moves do not cover all of it'}.</>
              : <>Your forecast stays above your line, so this is spare cash you could put to work.</>}
          </p>
          <div className="stack" style={{ gap: 8 }}>
            {r.moves.map((m, i) => (
              <div key={m.kind} className="card">
                <div><b>{i + 1}. <Link href={m.link}>{m.title}</Link></b> · {money(m.amount, cur)}</div>
                <div className="small">{m.detail}</div>
                <div className="small muted">What it takes: {m.takes}</div>
                <Rows m={m} cur={cur} />
              </div>
            ))}
          </div>
          <p className="small muted" style={{ marginBottom: 0 }}>
            The three amounts are not added into the forecast: stock needs sales, invoices need chasing, and supplier timing is a delay.
          </p>
        </>
      )}
    </section>
  );
}

import { ChangeEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ShopNav, { amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import Stat from '@/components/ui/Stat';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Payout matching (commerce.import_payout, migration 1510). Download the payout or transactions file from your
// payment gateway (Stripe, Adyen, Checkout.com, Tap, PayPal and others all export CSV), drop it here, and each line is
// matched to an online order: by the gateway reference, then an order number in the text, then the same amount
// paid within 10 days. You see the fees you paid, what is matched and what still needs a look. Rules only.

type Row = { date: string; reference: string; description: string; gross: string; fee: string; net: string };

// Column names the common gateway exports use
const PICK: Record<keyof Row, RegExp> = {
  date: /^(created|date|available.?on|transaction.?date|booking.?date|settlement.?date|paid.?on)/i,
  reference: /^(id|reference|charge.?id|payment.?id|psp.?reference|transaction.?id|source.?id)/i,
  description: /^(description|order|merchant.?reference|metadata|note|details)/i,
  gross: /^(amount|gross|charge.?amount|value)$/i,
  fee: /^(fee|fees|commission|processing.?fee)/i,
  net: /^(net|net.?amount|payout)/i
};

function parseCsv(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let cell = '';
  let quoted = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quoted) {
      if (c === '"' && text[i + 1] === '"') { cell += '"'; i++; } else if (c === '"') quoted = false; else cell += c;
    } else if (c === '"') quoted = true;
    else if (c === ',' || c === ';' || c === '\t') { row.push(cell); cell = ''; }
    else if (c === '\n' || c === '\r') { if (c === '\r' && text[i + 1] === '\n') i++; row.push(cell); rows.push(row); row = []; cell = ''; }
    else cell += c;
  }
  if (cell || row.length) { row.push(cell); rows.push(row); }
  return rows.filter((r) => r.some((x) => x.trim()));
}
const toIsoDate = (v: string) => {
  const t = v.trim();
  if (/^\d{4}-\d{2}-\d{2}/.test(t)) return t.slice(0, 10);
  const m = t.match(/^(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})/);
  if (m) return `${m[3]}-${m[2].padStart(2, '0')}-${m[1].padStart(2, '0')}`;
  const d = new Date(t);
  return isNaN(d.getTime()) ? '' : d.toISOString().slice(0, 10);
};
const num = (v: string) => (v || '').replace(/[^0-9.,-]/g, '').replace(/,(?=\d{3}\b)/g, '').replace(',', '.');

export default function ShopPayouts() {
  return <AppShell><PayoutsApp /></AppShell>;
}

function PayoutsApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [report, setReport] = useState<any>(null);
  const [error, setError] = useState('');
  const [rows, setRows] = useState<Row[] | null>(null);
  const [batch, setBatch] = useState('');
  const [view, setView] = useState<'all' | 'unmatched'>('all');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setReport(await rpc('commerce', 'payout_report')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const read = async (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = '';
    if (!file) return;
    setProblem('');
    const table = parseCsv(await file.text());
    if (table.length < 2) { setProblem('That file has no lines. Download the payout or transactions CSV from your gateway.'); return; }
    const header = table[0].map((h) => h.trim().replace(/^﻿/, ''));
    const col = (k: keyof Row) => header.findIndex((h) => PICK[k].test(h));
    const idx = { date: col('date'), reference: col('reference'), description: col('description'), gross: col('gross'), fee: col('fee'), net: col('net') };
    if (idx.gross < 0 && idx.net < 0) { setProblem('We couldn’t find an amount column. The file needs a column called Amount, Gross or Net.'); return; }
    const parsed = table.slice(1).map((r) => ({
      date: idx.date >= 0 ? toIsoDate(r[idx.date] || '') : '',
      reference: idx.reference >= 0 ? (r[idx.reference] || '').trim() : '',
      description: idx.description >= 0 ? (r[idx.description] || '').trim() : '',
      gross: num(idx.gross >= 0 ? r[idx.gross] : r[idx.net]),
      fee: idx.fee >= 0 ? num(r[idx.fee]) : '',
      net: idx.net >= 0 ? num(r[idx.net]) : ''
    })).filter((r) => r.gross !== '');
    setRows(parsed);
    setBatch(file.name.replace(/\.[a-z]+$/i, '').slice(0, 80));
  };

  const save = () => run(async () => {
    setProblem('');
    try {
      const r = await rpc('commerce', 'import_payout', { p_batch: batch, p_rows: rows });
      setReport(r);
      setRows(null);
      const b = (r.batches || []).find((x: any) => x.batch === batch);
      toast.success('Payout matched', { detail: b ? `${b.matched} of ${b.lines} lines matched to orders` : undefined });
    } catch (err: any) { setProblem(err.message); }
  });

  const lines: any[] = report?.lines || [];
  const shown = useMemo(() => (view === 'unmatched' ? lines.filter((l) => !l.order_id) : lines), [lines, view]);
  const gross = lines.reduce((n, l) => n + Number(l.gross), 0);
  const fees = lines.reduce((n, l) => n + Number(l.fee), 0);
  const matched = lines.filter((l) => l.order_id).length;

  const head = (
    <div className="page-head">
      <div>
        <h1>Payouts</h1>
        <p className="muted">Match what your payment gateway paid out to your orders. See every fee, and what still needs a look.</p>
      </div>
      {canEdit && <label className="button primary" style={{ cursor: 'pointer' }}>Import payout file<input type="file" accept=".csv,text/csv,text/plain" hidden onChange={read} /></label>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Payouts didn’t load" message={error} onRetry={load} /></div>;
  if (!report) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={5} columns={5} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <ErrorNotice message={problem} />
      {rows && (
        <section className="card" aria-labelledby="po-check">
          <h2 id="po-check" className={s.title}>Check the file <span className="muted small">{rows.length} lines</span></h2>
          <label>Name this payout<input maxLength={80} value={batch} onChange={(e) => setBatch(e.target.value)} placeholder="e.g. Stripe payout 24 Nov" /></label>
          <div className="table-wrap" style={{ maxHeight: 260, overflow: 'auto', marginTop: 8 }}>
            <table>
              <thead><tr><th>Date</th><th>Reference</th><th className={s.hidePhone}>Description</th><th className="num">Amount</th><th className="num">Fee</th></tr></thead>
              <tbody>{rows.slice(0, 50).map((r, i) => <tr key={i}><td>{r.date || '—'}</td><td className="wrap small">{r.reference || '—'}</td><td className={`wrap small ${s.hidePhone}`}>{r.description}</td><td className="num">{r.gross}</td><td className="num">{r.fee || '—'}</td></tr>)}</tbody>
            </table>
          </div>
          {rows.length > 50 && <p className="muted small">Showing the first 50.</p>}
          <div className="form-actions"><button className="primary" disabled={busy || !batch.trim()} onClick={save}>{busy ? 'Matching…' : 'Match to orders'}</button><button type="button" onClick={() => setRows(null)}>Cancel</button></div>
        </section>
      )}
      {lines.length === 0 && !rows ? (
        <div className="card">
          <EmptyState icon="bank" title="No payouts imported yet" line="Download the payout or transactions CSV from your payment gateway and import it. Each line is matched to an order by reference, order number or amount and date."
            action={canEdit ? { label: 'How to get the file', href: '/dashboard/shop/payments' } : undefined} />
        </div>
      ) : lines.length > 0 && (
        <>
          <div className="stats">
            <Stat label="Paid in by shoppers" value={amount(gross)} note={`${lines.length} lines`} />
            <Stat label="Gateway fees" value={amount(fees)} note={gross > 0 ? `${((fees / gross) * 100).toFixed(2)}% of sales` : ''} tone={gross > 0 && fees / gross > 0.04 ? 'warn' : undefined} />
            <Stat label="Matched to orders" value={`${matched} of ${lines.length}`} tone={matched === lines.length ? 'good' : 'warn'} />
            <Stat label="Card orders not paid out yet" value={(report.unpaid_out || []).length} note="Paid online in the last 60 days" />
          </div>
          <section className="card">
            <div className={s.filterBar}>
              <button type="button" className={`small ${view === 'all' ? 'primary' : ''}`} onClick={() => setView('all')}>All lines</button>
              <button type="button" className={`small ${view === 'unmatched' ? 'primary' : ''}`} onClick={() => setView('unmatched')}>Needs a look ({lines.length - matched})</button>
            </div>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Date</th><th>Reference</th><th className="num">Amount</th><th className="num">Fee</th><th className="num">Net</th><th>Order</th><th className={s.hidePhone}>Matched by</th></tr></thead>
                <tbody>
                  {shown.map((l) => (
                    <tr key={l.id}>
                      <td>{l.paid_on || '—'}<div className="muted small">{l.batch}</div></td>
                      <td className="wrap small">{l.reference || l.description || '—'}</td>
                      <td className="num">{amount(l.gross)}</td>
                      <td className="num">{Number(l.fee) ? `−${amount(l.fee)}` : '—'}</td>
                      <td className="num">{amount(l.net)}</td>
                      <td>{l.order_id ? <a href={`/dashboard/shop/orders?id=${l.order_id}`}>#{l.number}</a> : <span className="badge due">Not matched</span>}{l.order_id && Number(l.order_total) !== Number(l.gross) && <div className="small" style={{ color: 'var(--warn)' }}>Order {amount(l.order_total)}</div>}</td>
                      <td className={`small ${s.hidePhone}`}>{l.rule || '—'}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>
        </>
      )}
      {(report.unpaid_out || []).length > 0 && (
        <section className="card">
          <h2 className={s.title}>Paid by card online, not in any payout yet</h2>
          <ul className={s.rows}>{report.unpaid_out.slice(0, 20).map((o: any) => <li key={o.order_id}><span><a href={`/dashboard/shop/orders?id=${o.order_id}`}>#{o.number}</a> <span className="muted small">{new Date(o.paid_at).toLocaleDateString()}</span></span><span className={s.num}>{amount(o.amount)}</span></li>)}</ul>
        </section>
      )}
    </div>
  );
}

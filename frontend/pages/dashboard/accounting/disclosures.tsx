import { useCallback, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { ShareBar } from '@/components/ui/DataViz';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function Disclosures() {
  return <AppShell><Notes /></AppShell>;
}

type Line = { category: string; line: string; amount: number };
type Data = {
  as_of: string; currency: string;
  categories: { assets: Line[]; liabilities: Line[] };
  credit_risk: { gross_receivables: number; allowance: number; max_exposure: number;
    matrix: { label: string; rate: number; exposure: number; allowance: number }[];
    movement: { opening: number; charged: number; closing: number } };
  liquidity_risk: {
    payables: { overdue: number; within_30: number; days_31_90: number; days_91_365: number; over_1_year: number; total: number };
    leases: { within_1_year: number; years_1_5: number; over_5_years: number; undiscounted: number; carrying: number };
    borrowings?: { within_1_year: number; years_1_5: number; over_5_years: number; undiscounted: number; carrying: number } };
  treasury?: { source: string; bonds_carrying: number; borrowings_carrying: number; floating_borrowings: number; rate_sensitivity_100bp: number;
    bond_maturities: { within_1_year: number; years_1_5: number; over_5_years: number };
    bonds: { id: string; name: string; issuer_type: string; rating: string | null; face: number; coupon: number; maturity: string; cost: number; carrying: number }[];
    facilities: { id: string; lender: string; kind: string; rate_type: string; rate: number; maturity: string | null; carrying: number; bucket: string; interest_to_maturity: number }[] };
  currency_risk: { currency: string; receivable: number; payable: number; receivable_base: number; payable_base: number;
    net_base: number; sensitivity_10pct: number }[];
  hedging: { cash_flow: number; fair_value: number; reserve: number; derivative_assets: number; derivative_liabilities: number };
  texts: Record<string, string>;
};

const TEXTS: { key: string; title: string; hint: string }[] = [
  { key: 'policies', title: 'Accounting policies for financial instruments', hint: 'How you classify and measure financial assets and liabilities.' },
  { key: 'credit_risk', title: 'Credit risk management', hint: 'How you vet customers, set credit limits and chase overdue balances.' },
  { key: 'liquidity_risk', title: 'Liquidity risk management', hint: 'How you make sure you can pay what you owe when it falls due.' },
  { key: 'market_risk', title: 'Market risk management', hint: 'Currency and interest rate exposures, and how you hedge them.' },
  { key: 'fair_value', title: 'Fair value', hint: 'Whether carrying amounts approximate fair value, and the fair value hierarchy level used.' },
  { key: 'capital', title: 'Capital management', hint: 'What you treat as capital and how you manage it (IAS 1.134).' }
];

function Total({ lines }: { lines: Line[] }) {
  return <tr><td><strong>Total</strong></td><td /><td className="num"><strong>{money(lines.reduce((s, l) => s + Number(l.amount), 0))}</strong></td></tr>;
}

function Notes() {
  const [asOf, setAsOf] = useState(today());
  const [data, setData] = useState<Data | null>(null);
  const [drafts, setDrafts] = useState<Record<string, string>>({});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Data>('accounting', 'ifrs7_disclosures', { p_as_of: asOf });
      setData(d);
      setDrafts(d.texts || {});
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [asOf]);

  useEffect(() => { load(); }, [load]);

  const save = (key: string) => run(async () => {
    try {
      await rpc('accounting', 'save_disclosure_text', { p_key: key, p_body: drafts[key] || '' });
      toast.success('Note saved');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Disclosure notes didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={8} columns={4} />}</div>;
  }

  const { credit_risk: cr, liquidity_risk: lr, hedging: h, treasury: tr } = data;
  const missingTexts = TEXTS.filter((t) => !(data.texts[t.key] || '').trim());
  const goTo = (id: string) => document.getElementById(id)?.scrollIntoView({ behavior: 'smooth', block: 'start' });

  return (
    <div className="stack">
      <AccountingNav />
      <div className="page-head">
        <div>
          <h1>Disclosure notes</h1>
          <p className="muted">IFRS 7: financial instruments, credit, liquidity and market risk, built from your ledger as at {formatDate(data.as_of)}. Amounts in {data.currency}.</p>
        </div>
        <div className="actions">
          <label>As at <input type="date" value={asOf} onChange={(e) => setAsOf(e.target.value)} /></label>
          <button type="button" className="ghost" onClick={() => window.print()}>Print</button>
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {(missingTexts.length > 0 || cr.matrix.length === 0 || Number(lr.payables.overdue) > 0) && (
        <div className={`card ${k.attention} no-print`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {missingTexts.length > 0 && <li><b>{missingTexts.length}</b> narrative {missingTexts.length === 1 ? 'note is' : 'notes are'} still empty: {missingTexts.map((t) => t.title).join(', ')}. <button type="button" className="link" onClick={() => goTo('narrative-notes')}>Write them</button></li>}
            {cr.matrix.length === 0 && <li>No expected credit loss rates are set, so the credit risk matrix is empty. Set them on the Period end page.</li>}
            {Number(lr.payables.overdue) > 0 && <li><b>{money(lr.payables.overdue)}</b> of trade payables is overdue at this date.</li>}
          </ul>
        </div>
      )}

      <div className="card table-wrap" aria-live="polite">
        <h2>1. Categories of financial instruments</h2>
        <table>
          <thead><tr><th>Financial assets</th><th>Category</th><th className="num">Carrying amount</th></tr></thead>
          <tbody>
            {data.categories.assets.map((l) => <tr key={l.line}><td>{l.line}</td><td className="muted">{l.category}</td><td className="num">{money(l.amount)}</td></tr>)}
            <Total lines={data.categories.assets} />
          </tbody>
        </table>
        <table>
          <thead><tr><th>Financial liabilities</th><th>Category</th><th className="num">Carrying amount</th></tr></thead>
          <tbody>
            {data.categories.liabilities.map((l) => <tr key={l.line}><td>{l.line}</td><td className="muted">{l.category}</td><td className="num">{money(l.amount)}</td></tr>)}
            <Total lines={data.categories.liabilities} />
          </tbody>
        </table>
      </div>

      <div className="card table-wrap">
        <h2>2. Credit risk</h2>
        <p>Maximum exposure to credit risk: <strong>{money(cr.max_exposure)}</strong> (cash, net receivables, group balances, bond investments and derivative assets).</p>
        {cr.matrix.length > 0 ? (
          <table>
            <thead><tr><th>Trade receivables (simplified approach)</th><th className="num">Loss rate</th><th className="num">Gross amount</th><th className="num">Loss allowance</th></tr></thead>
            <tbody>
              {cr.matrix.map((m) => <tr key={m.label}><td>{m.label}</td><td className="num">{(Number(m.rate) * 100).toFixed(2)}%</td><td className="num">{money(m.exposure)}</td><td className="num">{money(m.allowance)}</td></tr>)}
            </tbody>
          </table>
        ) : <p className="muted">No ECL rates set yet. Set them on the Period end page.</p>}
        <table>
          <thead><tr><th>Loss allowance movement</th><th className="num">Amount</th></tr></thead>
          <tbody>
            <tr><td>Opening balance (start of year)</td><td className="num">{money(cr.movement.opening)}</td></tr>
            <tr><td>Charged / (released) in the year</td><td className="num">{money(cr.movement.charged)}</td></tr>
            <tr><td><strong>Closing balance</strong></td><td className="num"><strong>{money(cr.movement.closing)}</strong></td></tr>
          </tbody>
        </table>
      </div>

      <div className="card table-wrap">
        <h2>3. Liquidity risk</h2>
        <p className="muted">Contractual maturities. Lease amounts are undiscounted, so they differ from the carrying amount.</p>
        {Number(lr.payables.total) > 0 && <ShareBar title="Trade payables by maturity" total={Number(lr.payables.total)} fmt={(v) => money(v)} parts={[
          { label: 'Overdue', amount: Number(lr.payables.overdue), tone: 'danger' as const }, { label: 'Within 30 days', amount: Number(lr.payables.within_30), tone: 'warn' as const },
          { label: '31 to 90 days', amount: Number(lr.payables.days_31_90), tone: 'accent' as const }, { label: '91 days to 1 year', amount: Number(lr.payables.days_91_365), tone: 'neutral' as const },
          { label: 'Over 1 year', amount: Number(lr.payables.over_1_year), tone: 'good' as const }].filter((x) => x.amount > 0)} />}
        <table>
          <thead><tr><th /><th className="num">Overdue</th><th className="num">Within 30 days</th><th className="num">31 to 90 days</th><th className="num">91 days to 1 year</th><th className="num">Over 1 year</th><th className="num">Total</th></tr></thead>
          <tbody>
            <tr><td>Trade payables</td><td className="num">{money(lr.payables.overdue)}</td><td className="num">{money(lr.payables.within_30)}</td>
              <td className="num">{money(lr.payables.days_31_90)}</td><td className="num">{money(lr.payables.days_91_365)}</td>
              <td className="num">{money(lr.payables.over_1_year)}</td><td className="num">{money(lr.payables.total)}</td></tr>
          </tbody>
        </table>
        <table>
          <thead><tr><th /><th className="num">Within 1 year</th><th className="num">1 to 5 years</th><th className="num">Over 5 years</th><th className="num">Undiscounted total</th><th className="num">Carrying amount</th></tr></thead>
          <tbody>
            <tr><td>Lease liabilities</td><td className="num">{money(lr.leases.within_1_year)}</td><td className="num">{money(lr.leases.years_1_5)}</td>
              <td className="num">{money(lr.leases.over_5_years)}</td><td className="num">{money(lr.leases.undiscounted)}</td><td className="num">{money(lr.leases.carrying)}</td></tr>
            {lr.borrowings && Number(lr.borrowings.carrying) !== 0 && (
              <tr><td>Borrowings <span className="muted">principal and interest</span></td><td className="num">{money(lr.borrowings.within_1_year)}</td><td className="num">{money(lr.borrowings.years_1_5)}</td>
                <td className="num">{money(lr.borrowings.over_5_years)}</td><td className="num">{money(lr.borrowings.undiscounted)}</td><td className="num">{money(lr.borrowings.carrying)}</td></tr>
            )}
          </tbody>
        </table>
      </div>

      {tr && (tr.bonds.length > 0 || tr.facilities.length > 0) && (
        <div className="card table-wrap">
          <h2>Treasury bonds and borrowings</h2>
          <p className="muted">From the treasury register, not the ledger. Bonds are held at amortised cost (premium or discount spread straight-line to maturity); borrowings are financial liabilities at amortised cost (the drawn amount). Lease facilities are in lease liabilities above. Lines with no maturity date are treated as repayable within a year.</p>
          {tr.bonds.length > 0 && (
            <table>
              <thead><tr><th>Bond investment</th><th>Maturity</th><th className="num">Face</th><th className="num">Cost</th><th className="num">Amortised cost</th></tr></thead>
              <tbody>
                {tr.bonds.map((b) => <tr key={b.id}><td>{b.name} <span className="muted">{b.issuer_type}{b.rating ? ` · ${b.rating}` : ''} · {Number(b.coupon)}%</span></td><td>{formatDate(b.maturity)}</td>
                  <td className="num">{money(b.face)}</td><td className="num">{money(b.cost)}</td><td className="num">{money(b.carrying)}</td></tr>)}
                <tr><td><strong>Total</strong> <span className="muted">within 1 year {money(tr.bond_maturities.within_1_year)} · 1 to 5 years {money(tr.bond_maturities.years_1_5)} · over 5 years {money(tr.bond_maturities.over_5_years)}</span></td><td /><td /><td /><td className="num"><strong>{money(tr.bonds_carrying)}</strong></td></tr>
              </tbody>
            </table>
          )}
          {tr.facilities.length > 0 && (
            <table>
              <thead><tr><th>Borrowing</th><th>Rate</th><th>Maturity</th><th className="num">Carrying amount</th><th className="num">Interest to maturity</th></tr></thead>
              <tbody>
                {tr.facilities.map((f) => <tr key={f.id}><td>{f.lender} <span className="muted">{f.kind.replace('_', ' ')}</span></td><td>{Number(f.rate)}% {f.rate_type}</td>
                  <td>{f.maturity ? formatDate(f.maturity) : 'On demand'}</td><td className="num">{money(f.carrying)}</td><td className="num">{money(f.interest_to_maturity)}</td></tr>)}
                <tr><td><strong>Total</strong></td><td /><td /><td className="num"><strong>{money(tr.borrowings_carrying)}</strong></td><td /></tr>
              </tbody>
            </table>
          )}
          {Number(tr.floating_borrowings) > 0 && <p>Interest rate risk: floating-rate borrowings {money(tr.floating_borrowings)}; a 1 percentage point rise in rates costs about {money(tr.rate_sensitivity_100bp)} a year.</p>}
        </div>
      )}

      <div className="card table-wrap">
        <h2>4. Currency risk</h2>
        {data.currency_risk.length === 0 ? <p className="muted">No open foreign currency receivables or payables at this date.</p> : (
          <table>
            <thead><tr><th>Currency</th><th className="num">Receivables</th><th className="num">Payables</th><th className="num">Net exposure ({data.currency})</th><th className="num">Effect of a 10% move</th></tr></thead>
            <tbody>
              {data.currency_risk.map((c) => (
                <tr key={c.currency}><td>{c.currency}</td><td className="num">{money(c.receivable)}</td><td className="num">{money(c.payable)}</td>
                  <td className="num">{money(c.net_base)}</td><td className="num">±{money(Math.abs(c.sensitivity_10pct))}</td></tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      <div className="card">
        <h2>5. Hedge accounting</h2>
        <p>{h.cash_flow} cash flow hedges and {h.fair_value} fair value hedges designated. Cash flow hedge reserve: <strong>{money(h.reserve)}</strong>.
          Derivative assets {money(h.derivative_assets)}, derivative liabilities {money(h.derivative_liabilities)}.</p>
      </div>

      <div className="card stack" id="narrative-notes">
        <h2>6. Narrative notes</h2>
        {TEXTS.map((t) => (
          <label key={t.key}>
            <strong>{t.title}</strong> <span className="muted">{t.hint}</span>
            <textarea rows={4} maxLength={8000} value={drafts[t.key] || ''} onChange={(e) => setDrafts({ ...drafts, [t.key]: e.target.value })} />
            <button type="button" className="ghost small" disabled={busy || (drafts[t.key] || '') === (data.texts[t.key] || '')} onClick={() => save(t.key)} aria-label={`Save ${t.title}`}>Save</button>
          </label>
        ))}
      </div>
    </div>
  );
}

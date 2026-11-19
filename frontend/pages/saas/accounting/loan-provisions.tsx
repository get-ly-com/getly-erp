import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Loan loss provisions. Loans are aged by how many days their oldest unpaid instalment is late.
// Each age band has a provision rate you set (from your regulator or your own policy). Posting
// brings the Loan Loss Allowance to the required amount, up or down.

export default function LoanProvisions() {
  return <AppShell><LoanProvisionsApp /></AppShell>;
}

type Band = { bucket: string; rate: number; loans: number; outstanding: number; provision: number };
type Report = { as_of: string; bands: Band[]; outstanding: number; required: number; allowance: number; rates_set: boolean;
  loans: { id: string; number: number; borrower: string; principal_left: number; days: number; bucket: string; rate: number; provision: number }[];
  runs: { as_of: string; required: number; previous: number; created_at: string }[] };

const LABEL: Record<string, string> = { current: 'Not late', d1_30: '1 to 30 days late', d31_60: '31 to 60 days', d61_90: '61 to 90 days', d91_180: '91 to 180 days', d180_plus: 'Over 180 days' };

function LoanProvisionsApp() {
  const [asOf, setAsOf] = useState(today());
  const [data, setData] = useState<Report | null>(null);
  const [error, setError] = useState('');
  const [rates, setRates] = useState<Record<string, string> | null>(null);
  const { busy, run } = useSubmit();

  const load = async (d = asOf) => {
    try { setData(await rpc<Report>('accounting', 'loan_portfolio_report', { p_as_of: d })); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const saveRates = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try { await rpc('accounting', 'save_loan_provision_rates', { p_rates: rates }); toast.success('Provision rates saved'); setRates(null); await load(); }
    catch (err: any) { setError(err.message); }
  }); };
  const post = () => {
    if (!data) return;
    const change = Number(data.required) - Number(data.allowance);
    if (!window.confirm(`Bring the Loan Loss Allowance to ${money(data.required)} as of ${formatDate(asOf)}? That posts a change of ${money(change)} to your books.`)) return;
    run(async () => {
      try { const r = await rpc<{ change: number }>('accounting', 'post_loan_provision', { p_as_of: asOf }); toast.success('Provision posted', { detail: `Change ${money(r.change)}` }); await load(); }
      catch (err: any) { setError(err.message); }
    });
  };

  if (!data) return <div className="stack"><AccountingNav />{error ? <p className="error">{error}</p> : <SkeletonTable rows={6} columns={5} />}</div>;
  const change = Number(data.required) - Number(data.allowance);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Loan provisions" line="Your loan book aged by days late, with the provision each age band needs at the rates you set.">
        <label className="small">As of <input type="date" max={today()} value={asOf} onChange={(e) => { setAsOf(e.target.value); load(e.target.value); }} /></label>
        <button onClick={() => setRates(Object.fromEntries(data.bands.map((b) => [b.bucket, String(b.rate)])))}>Set rates</button>
        {data.rates_set && Math.abs(change) >= 0.005 && <button className="primary" disabled={busy} onClick={post}>Post provision</button>}
      </PageHead>
      {error && <p className="error">{error}</p>}

      <div className="stats">
        <div className="card"><span className="muted small">Principal outstanding</span><strong>{money(data.outstanding)}</strong></div>
        <div className="card"><span className="muted small">Provision needed</span><strong>{money(data.required)}</strong></div>
        <div className="card"><span className="muted small">Allowance in the books</span><strong>{money(data.allowance)}</strong>
          <span className="muted small">{Math.abs(change) < 0.005 ? 'Up to date' : `${change > 0 ? 'Raise' : 'Release'} ${money(Math.abs(change))}`}</span></div>
      </div>

      {rates && (
        <form className="card" onSubmit={saveRates}>
          <h2>Provision rates</h2>
          <p className="muted small">Enter the percentage of principal to hold for each age band, as your regulator or credit policy requires.</p>
          <div className="form-grid">
            {Object.keys(LABEL).map((k) => <label key={k}>{LABEL[k]} (%)<input required type="number" min="0" max="100" step="0.01" value={rates[k] ?? '0'} onChange={(e) => setRates({ ...rates, [k]: e.target.value })} /></label>)}
          </div>
          <div className="form-actions"><button type="button" onClick={() => setRates(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
        </form>
      )}

      {!data.rates_set && <p className="muted">Set your provision rates first. Until then every band uses 0%.</p>}

      <div className="card table-wrap">
        <table>
          <thead><tr><th>Age band</th><th className="num">Loans</th><th className="num">Outstanding</th><th className="num">Rate</th><th className="num">Provision</th></tr></thead>
          <tbody>{data.bands.map((b) => (
            <tr key={b.bucket}><td>{LABEL[b.bucket]}</td><td className="num">{b.loans}</td><td className="num">{money(b.outstanding)}</td><td className="num">{Number(b.rate)}%</td><td className="num">{money(b.provision)}</td></tr>))}
          </tbody>
        </table>
      </div>

      {data.loans.length === 0 ? <EmptyState title="No active loans" line="Loans you pay out on the Loans page show here, aged by how late their repayments are." /> : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Loan</th><th>Borrower</th><th className="num">Principal left</th><th className="num">Days late</th><th>Band</th><th className="num">Provision</th></tr></thead>
            <tbody>{data.loans.map((l) => (
              <tr key={l.id}><td>{l.number}</td><td>{l.borrower}</td><td className="num">{money(l.principal_left)}</td><td className="num">{l.days > 0 ? l.days : '—'}</td><td>{LABEL[l.bucket]}</td><td className="num">{money(l.provision)}</td></tr>))}
            </tbody>
          </table>
        </div>
      )}

      {data.runs.length > 0 && (
        <div className="card">
          <strong>Past postings</strong>
          {data.runs.map((r, i) => <div key={i} className="small">{formatDate(r.as_of)} · allowance {money(r.previous)} → {money(r.required)}</div>)}
        </div>
      )}
    </div>
  );
}

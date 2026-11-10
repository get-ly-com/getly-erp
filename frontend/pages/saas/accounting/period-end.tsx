import Link from 'next/link';
import { useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

type Band = { min_days: number; label: string; rate_percent: string };

export default function PeriodEnd() {
  return <AppShell><PeriodEndApp /></AppShell>;
}

// Last day of the previous month: the usual date to close
const lastMonthEnd = () => {
  const d = new Date();
  d.setDate(0);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};

function PeriodEndApp() {
  const [asOf, setAsOf] = useState(lastMonthEnd());
  const [data, setData] = useState<any>(null);
  const [bands, setBands] = useState<Band[]>([]);
  const [editing, setEditing] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async (date = asOf) => {
    try {
      const result = await api.get(`/api/accounting/period-end?as_of=${date}`);
      setData(result);
      setBands((result.ecl || []).map((row: any) => ({
        min_days: row.min_days, label: row.label, rate_percent: String(Number(row.rate) * 100)
      })));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load(asOf);
  }, [asOf]);

  const runEcl = () => run(async () => {
    try {
      const result = await api.post('/api/accounting/period-end/ecl', { as_of: asOf });
      toast.success(result.entry_id ? 'Allowance updated' : 'Allowance already up to date',
        { detail: `Expected credit losses at ${formatDate(asOf)}` });
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const runFx = () => run(async () => {
    try {
      const result = await api.post('/api/accounting/period-end/fx', { as_of: asOf });
      toast.success(result.entry_id ? 'Revaluation posted' : 'Nothing to revalue',
        { detail: result.entry_id ? `Posted at ${formatDate(asOf)} and reversed the next day` : 'No open foreign-currency balances' });
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const saveBands = () => run(async () => {
    try {
      await api.put('/api/accounting/period-end/ecl-rates', { rates: bands });
      toast.success('Loss rates saved');
      setEditing(false);
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const setBand = (index: number, patch: Partial<Band>) =>
    setBands(bands.map((band, i) => (i === index ? { ...band, ...patch } : band)));

  if (!data) {
    return error ? <div className="stack"><AccountingNav /><p className="error">{error}</p></div> : (
      <div className="stack" role="status" aria-label="Loading">
        <AccountingNav />
        <Skeleton width={180} height={26} />
        <SkeletonTable rows={5} columns={4} />
      </div>
    );
  }

  const ecl = data.ecl || [];
  const fx = data.fx || [];
  const exposure = ecl.reduce((sum: number, row: any) => sum + Number(row.exposure), 0);
  const allowance = ecl.reduce((sum: number, row: any) => sum + Number(row.allowance), 0);
  const fxNet = fx.reduce((sum: number, row: any) => sum + Number(row.change) * (row.kind === 'payable' ? -1 : 1), 0);
  const revalued = (data.fx_runs || []).some((row: any) => row.as_of === asOf);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Period end" line="Credit-loss allowance (IFRS 9) and foreign currency revaluation (IAS 21). Run both before you lock the period." />

      {error && <p className="error">{error}</p>}

      <div className="card">
        <div className="report-filters">
          <label>Period-end date<input type="date" max={today()} value={asOf} onChange={(e) => setAsOf(e.target.value)} /></label>
        </div>
        <p className="muted">Steps: save closing rates on <Link href="/saas/accounting/currencies">Currencies</Link>, revalue, update the allowance, then set the lock date on <Link href="/saas/accounting/controls">Controls</Link>.</p>
      </div>

      <div className="card table-wrap">
        <h2>Foreign currency revaluation</h2>
        <p className="muted">Open invoices and bills in other currencies, restated at the closing rate. The difference goes to Unrealised Exchange Gain or Loss and is reversed the next day.</p>
        {fx.length === 0 ? (
          <EmptyState compact icon="money" title="No open foreign-currency balances" line={`Nothing to revalue at ${formatDate(asOf)}.`} />
        ) : (
          <table>
            <thead><tr><th>Document</th><th>Currency</th><th className="num">Open</th><th className="num">Booked</th><th className="num">Closing rate</th><th className="num">Restated</th><th className="num">Gain or loss</th></tr></thead>
            <tbody>
              {fx.map((row: any) => {
                const effect = Number(row.change) * (row.kind === 'payable' ? -1 : 1);
                return (
                  <tr key={row.doc_id}>
                    <td>{row.doc_number} <span className="muted">{row.kind === 'payable' ? 'bill' : 'invoice'}</span></td>
                    <td>{row.currency}</td>
                    <td className="num">{money(row.foreign_open, row.currency)}</td>
                    <td className="num">{money(row.booked_base)}</td>
                    <td className="num">{Number(row.closing_rate)}</td>
                    <td className="num">{money(row.revalued_base)}</td>
                    <td className="num">{money(effect)}</td>
                  </tr>
                );
              })}
              <tr><td colSpan={6}><strong>Net gain or loss</strong></td><td className="num"><strong>{money(fxNet)}</strong></td></tr>
            </tbody>
          </table>
        )}
        <div className="form-actions">
          <button className="primary" disabled={busy || revalued} onClick={runFx}>
            {revalued ? 'Already revalued for this date' : 'Post revaluation'}
          </button>
        </div>
      </div>

      <div className="card table-wrap">
        <h2>Expected credit losses</h2>
        <p className="muted">What customers owe at {formatDate(asOf)}, grouped by how overdue it is, times the loss rate for each band. Base the rates on your own loss history and outlook.</p>
        {editing ? (
          <table>
            <thead><tr><th>From days past due</th><th>Label</th><th className="num">Loss rate %</th><th /></tr></thead>
            <tbody>
              {bands.map((band, i) => (
                <tr key={i}>
                  <td><input type="number" min="0" value={band.min_days} disabled={i === 0} onChange={(e) => setBand(i, { min_days: Number(e.target.value) })} /></td>
                  <td><input value={band.label} onChange={(e) => setBand(i, { label: e.target.value })} /></td>
                  <td className="num"><input type="number" min="0" max="100" step="any" value={band.rate_percent} onChange={(e) => setBand(i, { rate_percent: e.target.value })} /></td>
                  <td>{i > 0 && <button type="button" onClick={() => setBands(bands.filter((_, j) => j !== i))}>Remove</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        ) : (
          <table>
            <thead><tr><th>Band</th><th className="num">Owed</th><th className="num">Loss rate</th><th className="num">Allowance</th></tr></thead>
            <tbody>
              {ecl.map((row: any) => (
                <tr key={row.min_days}>
                  <td>{row.label}</td>
                  <td className="num">{money(row.exposure)}</td>
                  <td className="num">{(Number(row.rate) * 100).toFixed(2)}%</td>
                  <td className="num">{money(row.allowance)}</td>
                </tr>
              ))}
              <tr><td><strong>Total</strong></td><td className="num"><strong>{money(exposure)}</strong></td><td /><td className="num"><strong>{money(allowance)}</strong></td></tr>
            </tbody>
          </table>
        )}
        <div className="form-actions">
          {editing ? (
            <>
              <button type="button" onClick={() => setBands([...bands, { min_days: (bands[bands.length - 1]?.min_days || 0) + 30, label: '', rate_percent: '0' }])}>Add band</button>
              <button type="button" onClick={() => { setEditing(false); load(); }}>Cancel</button>
              <button className="primary" disabled={busy} onClick={saveBands}>Save rates</button>
            </>
          ) : (
            <>
              <button type="button" onClick={() => setEditing(true)}>Edit loss rates</button>
              <button className="primary" disabled={busy} onClick={runEcl}>Update allowance</button>
            </>
          )}
        </div>
      </div>

      <div className="card table-wrap">
        <h2>History</h2>
        {(data.ecl_runs || []).length === 0 && (data.fx_runs || []).length === 0 ? (
          <EmptyState compact icon="money" title="No period-end runs yet" line="Runs appear here once posted." />
        ) : (
          <table>
            <thead><tr><th>Date</th><th>Run</th><th className="num">Result</th></tr></thead>
            <tbody>
              {(data.fx_runs || []).map((row: any) => (
                <tr key={`fx-${row.as_of}`}>
                  <td>{formatDate(row.as_of)}</td>
                  <td>FX revaluation</td>
                  <td className="num">{money(Number(row.receivable_change) - Number(row.payable_change))}</td>
                </tr>
              ))}
              {(data.ecl_runs || []).map((row: any, i: number) => (
                <tr key={`ecl-${i}`}>
                  <td>{formatDate(row.as_of)}</td>
                  <td>Credit-loss allowance</td>
                  <td className="num">{money(row.previous_allowance)} → {money(row.required_allowance)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}

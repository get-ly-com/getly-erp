import { useEffect, useState } from 'react';
import Link from 'next/link';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { money, today } from '@/lib/api';
import { rpc } from '@/lib/db';

export default function CostVariance() {
  return <AppShell><VarianceApp /></AppShell>;
}

type VRow = { id: string; code: string; name: string; status: string; plan_month: number; actual_month: number;
  variance_month: number; variance_pct: number | null; plan_ytd: number; actual_ytd: number; variance_ytd: number; why: string };
type VData = { currency: string; year: number; month: number; budget: { id: string; name: string } | null; note: string | null;
  totals: { plan_month: number; actual_month: number; plan_ytd: number; actual_ytd: number; over: number; no_plan: number }; centers: VRow[] };
type Point = { month: string; amount: number };
type FRow = { id: string | null; code: string; name: string; history: Point[]; base: number; trend_per_month: number;
  steadiness: string; forecast: Point[]; forecast_total: number; why: string };
type FData = { currency: string; months_ahead: number; from: string; centers: FRow[] };

const TONE: Record<string, string> = { over: 'danger', 'no plan': 'warn', under: 'accent', 'on plan': 'good' };
const LABEL: Record<string, string> = { over: 'Over plan', 'no plan': 'No plan', under: 'Under plan', 'on plan': 'On plan' };
const monthName = (iso: string) => new Date(`${iso.slice(0, 7)}-01T00:00:00`).toLocaleDateString(undefined, { month: 'short', year: 'numeric' });

function VarianceApp() {
  const [tab, setTab] = useState<'variance' | 'forecast'>('variance');
  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Cost variance and forecast"
        line="Where each cost center spent more or less than its budget and why, and what costs are likely to be in the coming months." />
      <Segmented label="View" value={tab} onChange={setTab} options={[
        { value: 'variance', label: 'Against budget' }, { value: 'forecast', label: 'Forecast' }]} />
      {tab === 'variance' ? <Variance /> : <Forecast />}
    </div>
  );
}

function Variance() {
  const [period, setPeriod] = useState(today().slice(0, 7));
  const [data, setData] = useState<VData | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);
  const [open, setOpen] = useState<string | null>(null);

  const load = async () => {
    setLoading(true);
    try {
      const [y, m] = period.split('-').map(Number);
      setData(await rpc<VData>('accounting', 'cost_variance', { p_year: y, p_month: m }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };
  useEffect(() => { if (/^\d{4}-\d{2}$/.test(period)) load(); }, [period]); // eslint-disable-line react-hooks/exhaustive-deps

  const cur = data?.currency;
  return (
    <>
      <div className="card">
        <div className="form-grid">
          <label>Month<input type="month" value={period} onChange={(e) => setPeriod(e.target.value)} /></label>
        </div>
        {data && (
          <p>
            {data.budget ? <>Budget used: <strong>{data.budget.name}</strong>. </> : null}
            This month: planned {money(data.totals.plan_month, cur)}, spent {money(data.totals.actual_month, cur)}.
            Year to date: planned {money(data.totals.plan_ytd, cur)}, spent {money(data.totals.actual_ytd, cur)}.
            {data.totals.over > 0 && <> <strong>{data.totals.over}</strong> center{data.totals.over === 1 ? ' is' : 's are'} over plan.</>}
          </p>
        )}
        {data?.note && <p className="muted">{data.note} <Link href="/dashboard/accounting/budgets">Open budgets</Link></p>}
      </div>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {loading && !data ? <SkeletonTable rows={5} columns={6} /> : data && data.centers.length === 0 ? (
        <div className="card"><EmptyState icon="search" title="Nothing to compare" line="No budget and no spending tagged to cost centers in this month." /></div>
      ) : data && (
        <div className="card table-wrap" aria-live="polite">
          <table>
            <thead>
              <tr><th>Cost center</th><th className="num">Plan (month)</th><th className="num">Spent (month)</th><th className="num">Difference</th>
                <th className="num">Plan (year)</th><th className="num">Spent (year)</th><th>Status</th><th /></tr>
            </thead>
            <tbody>
              {data.centers.map((c) => [
                <tr key={c.id}>
                  <td className="wrap"><strong>{c.code}</strong> {c.name}</td>
                  <td className="num">{money(c.plan_month, cur)}</td>
                  <td className="num">{money(c.actual_month, cur)}</td>
                  <td className={`num ${c.variance_month > 0 ? 'negative' : ''}`}>
                    {money(c.variance_month, cur)}{c.variance_pct !== null && <span className="muted"> ({c.variance_pct}%)</span>}
                  </td>
                  <td className="num">{money(c.plan_ytd, cur)}</td>
                  <td className="num">{money(c.actual_ytd, cur)}</td>
                  <td><span className={`badge ${TONE[c.status] || ''}`}>{LABEL[c.status] || c.status}</span></td>
                  <td><button className="small" aria-expanded={open === c.id} onClick={() => setOpen(open === c.id ? null : c.id)}>Why?</button></td>
                </tr>,
                open === c.id && <tr key={`${c.id}-why`}><td colSpan={8} className="wrap muted">{c.why} Over or under means more than 10 percent away from plan.</td></tr>
              ])}
            </tbody>
          </table>
        </div>
      )}
    </>
  );
}

function Forecast() {
  const [months, setMonths] = useState<'3' | '6' | '12'>('3');
  const [data, setData] = useState<FData | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);
  const [open, setOpen] = useState<string | null>(null);

  const load = async () => {
    setLoading(true);
    try {
      setData(await rpc<FData>('accounting', 'cost_forecast', { p_months: Number(months) }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };
  useEffect(() => { load(); }, [months]); // eslint-disable-line react-hooks/exhaustive-deps

  const cur = data?.currency;
  const total = (data?.centers || []).reduce((sum, c) => sum + c.forecast_total, 0);
  const heads = data?.centers[0]?.forecast.map((p) => p.month) || [];

  return (
    <>
      <div className="card">
        <Segmented label="Months ahead" value={months} onChange={setMonths} options={[
          { value: '3', label: 'Next 3 months' }, { value: '6', label: 'Next 6 months' }, { value: '12', label: 'Next 12 months' }]} />
        {data && data.centers.length > 0 && (
          <p>Costs over the next {data.months_ahead} month{data.months_ahead === 1 ? '' : 's'} are forecast at <strong>{money(total, cur)}</strong>,
            worked out from the last 12 full months of spending. Open Why? on a row to see how.</p>
        )}
      </div>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {loading && !data ? <SkeletonTable rows={5} columns={5} /> : data && data.centers.length === 0 ? (
        <div className="card"><EmptyState icon="search" title="No spending history yet" line="Once costs have been posted for a few months, a forecast appears here." /></div>
      ) : data && (
        <div className="card table-wrap" aria-live="polite">
          <table>
            <thead>
              <tr><th>Cost center</th><th className="num">Recent monthly average</th>
                {heads.map((m) => <th key={m} className="num">{monthName(m)}</th>)}
                <th className="num">Total</th><th>Spending pattern</th><th /></tr>
            </thead>
            <tbody>
              {data.centers.map((c) => {
                const key = c.id || 'untagged';
                return [
                  <tr key={key}>
                    <td className="wrap"><strong>{c.code}</strong> {c.name}</td>
                    <td className="num">{money(c.base, cur)}</td>
                    {c.forecast.map((p) => <td key={p.month} className="num">{money(p.amount, cur)}</td>)}
                    <td className="num"><strong>{money(c.forecast_total, cur)}</strong></td>
                    <td>{c.steadiness}</td>
                    <td><button className="small" aria-expanded={open === key} onClick={() => setOpen(open === key ? null : key)}>Why?</button></td>
                  </tr>,
                  open === key && <tr key={`${key}-why`}><td colSpan={heads.length + 5} className="wrap muted">{c.why}</td></tr>
                ];
              })}
            </tbody>
          </table>
        </div>
      )}
    </>
  );
}

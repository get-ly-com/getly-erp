import { type FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import k from '@/styles/accounting.module.css';

// Even monthly spread of a contract's value: how much is earned each month and how much is still
// owed to the customer in service. Plans are not edited; a correction is a new plan.
const BASE = '/api/accounting/revenue-schedules';

type Summary = { id: string; name: string; contract_value: number; start_month: string; periods: number; created_at: string };
type Line = { period_index: number; period: string; recognised: number; cumulative: number; deferred: number };
type Detail = Summary & { lines: Line[]; check: { ok: boolean }; balance: { as_of: string; recognised: number; deferred: number; ok: boolean } | null };

const EMPTY = { name: '', contract_value: '', start_month: `${today().slice(0, 7)}-01`, periods: '12' };
const monthName = (iso: string) => new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, { month: 'short', year: 'numeric' });

export default function RevenueSchedulesPlan() {
  return <AppShell><PlanApp /></AppShell>;
}

function PlanApp() {
  const [rows, setRows] = useState<Summary[]>([]);
  const [loaded, setLoaded] = useState(false);
  const [error, setError] = useState('');
  const [showForm, setShowForm] = useState(false);
  const [form, setForm] = useState(EMPTY);
  const [openId, setOpenId] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setRows(await api.get(BASE));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoaded(true);
    }
  };

  useEffect(() => { load(); }, []);

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const out = await api.post(BASE, form);
        setForm(EMPTY);
        setShowForm(false);
        await load();
        setOpenId(out.id);
        toast.success('Plan created', { detail: `${money(out.contract_value)} spread over ${out.periods} months.` });
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Monthly earning plans" line="Spread a contract evenly over the months you deliver it, and see how much is earned and how much is still owed in service on any date.">
        <button className="primary" onClick={() => setShowForm((v) => !v)}>{showForm ? 'Close' : 'New plan'}</button>
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {showForm && (
        <form className="card" onSubmit={save}>
          <h2>New plan</h2>
          <div className="report-filters">
            <label>Name<input required value={form.name} placeholder="Acme yearly support" onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Contract value<input type="number" min="0.01" step="0.01" required value={form.contract_value} onChange={(e) => setForm({ ...form, contract_value: e.target.value })} /></label>
            <label>First month<input type="month" required value={form.start_month.slice(0, 7)} onChange={(e) => setForm({ ...form, start_month: `${e.target.value}-01` })} /></label>
            <label>Number of months<input type="number" min="1" step="1" required value={form.periods} onChange={(e) => setForm({ ...form, periods: e.target.value })} /></label>
          </div>
          <p className="muted">Each month gets an equal share; any leftover cents go in the last month. Plans can’t be edited, so a correction is a new plan.</p>
          <div className="form-actions"><button className="primary" disabled={busy}>Create plan</button></div>
        </form>
      )}

      {!loaded ? <SkeletonTable rows={4} columns={4} /> : rows.length === 0 ? (
        <EmptyState icon="calendar" title="No earning plans yet" line="Create one for each contract you deliver over several months." action={{ label: 'New plan', onClick: () => setShowForm(true) }} />
      ) : (
        <div className="card table-wrap">
          <table className={k.collapse}>
            <thead><tr><th>Name</th><th>Contract value</th><th>Starts</th><th>Months</th><th className={k.lo}>Created</th><th /></tr></thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.id}>
                  <td>{r.name}</td><td>{money(r.contract_value)}</td><td>{monthName(r.start_month)}</td><td>{r.periods}</td>
                  <td className={k.lo}>{formatDate(r.created_at)}</td>
                  <td><button className="link" onClick={() => setOpenId(openId === r.id ? null : r.id)}>{openId === r.id ? 'Hide' : 'Open'}</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {openId && <PlanDetail key={openId} id={openId} />}
    </div>
  );
}

function PlanDetail({ id }: { id: string }) {
  const [asOf, setAsOf] = useState(today());
  const [data, setData] = useState<Detail | null>(null);
  const [error, setError] = useState('');

  const load = async () => {
    try {
      setData(await api.get(`${BASE}/${id}?as_of=${encodeURIComponent(asOf)}`));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { if (asOf) load(); }, [asOf]);

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!data) return <div className="card"><Skeleton width={200} height={18} /><SkeletonTable rows={6} columns={4} /></div>;

  return (
    <div className="card table-wrap" aria-live="polite">
      <h2>{data.name}</h2>
      {!data.check.ok && <div className={`card ${k.attention}`} role="note"><strong>Needs attention</strong><p>The months in this plan don’t add up to the contract value. Create a new plan to correct it.</p></div>}
      <div className="report-filters"><label>Position on<input type="date" value={asOf} onChange={(e) => setAsOf(e.target.value)} /></label></div>
      {data.balance && (
        <p>On {formatDate(data.balance.as_of)}: <strong>{money(data.balance.recognised)}</strong> earned, <strong>{money(data.balance.deferred)}</strong> still owed in service.</p>
      )}
      <table className={k.collapse}>
        <thead><tr><th>#</th><th>Month</th><th>Earned this month</th><th className={k.lo}>Earned so far</th><th>Still owed</th></tr></thead>
        <tbody>
          {data.lines.map((l) => (
            <tr key={l.period_index}>
              <td>{l.period_index}</td><td>{monthName(l.period)}</td><td>{money(l.recognised)}</td>
              <td className={k.lo}>{money(l.cumulative)}</td><td>{money(l.deferred)}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

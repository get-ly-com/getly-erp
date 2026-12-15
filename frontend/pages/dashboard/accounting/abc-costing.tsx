import { type FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import k from '@/styles/accounting.module.css';

// Cost by activity: put shared costs (setups, deliveries, support) into activity pots, record how
// much of each activity every product or customer used, and share the pot out in that proportion.
const BASE = '/api/accounting/abc-costing';

type Activity = { id: string; name: string; pool_amount: number; period_start: string; period_end: string; notes: string | null };
type ReportRow = { id: string; name: string; poolAmount: number; totalUnits: number; rate: number; allocations: { costObject: string; units: number; amount: number }[]; unallocated: number };
type Report = { activities: ReportRow[]; objects: { costObject: string; total: number }[]; errors: string[] };

const year = today().slice(0, 4);

export default function AbcCosting() {
  return <AppShell><AbcApp /></AppShell>;
}

function AbcApp() {
  const [period, setPeriod] = useState({ period_start: `${year}-01-01`, period_end: `${year}-12-31` });
  const [activities, setActivities] = useState<Activity[]>([]);
  const [report, setReport] = useState<Report | null>(null);
  const [loaded, setLoaded] = useState(false);
  const [error, setError] = useState('');
  const [showForm, setShowForm] = useState(false);
  const [form, setForm] = useState({ name: '', pool_amount: '', notes: '' });
  const [usage, setUsage] = useState({ activity_id: '', driver_name: '', cost_object: '', units: '' });
  const { busy, run } = useSubmit();
  const qs = `period_start=${period.period_start}&period_end=${period.period_end}`;

  const load = async () => {
    try {
      const [a, r] = await Promise.all([api.get(`${BASE}/activities?${qs}`), api.get(`${BASE}/report?${qs}`)]);
      setActivities(a);
      setReport(r);
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoaded(true);
    }
  };

  useEffect(() => { if (period.period_start && period.period_end) load(); }, [period.period_start, period.period_end]);

  const saveActivity = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await api.post(`${BASE}/activities`, { ...form, ...period });
        setForm({ name: '', pool_amount: '', notes: '' });
        setShowForm(false);
        await load();
        toast.success('Activity added', { detail: form.name });
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const saveUsage = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const { activity_id, ...body } = usage;
        await api.post(`${BASE}/activities/${activity_id}/drivers`, body);
        setUsage({ ...usage, cost_object: '', units: '' });
        await load();
        toast.success('Usage recorded', { detail: `${body.units} ${body.driver_name} for ${body.cost_object}` });
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Cost by activity" line="Share overheads fairly: put each shared cost into an activity, record how much each product or customer used it, and see the true cost of each.">
        <button className="primary" onClick={() => setShowForm((v) => !v)}>{showForm ? 'Close' : 'New activity'}</button>
      </PageHead>

      <div className="card report-filters">
        <label>From<input type="date" value={period.period_start} onChange={(e) => setPeriod({ ...period, period_start: e.target.value })} /></label>
        <label>To<input type="date" value={period.period_end} onChange={(e) => setPeriod({ ...period, period_end: e.target.value })} /></label>
      </div>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {showForm && (
        <form className="card" onSubmit={saveActivity}>
          <h2>New activity</h2>
          <p className="muted">An activity is something your business does that costs money but serves many products or customers, like machine setups or deliveries.</p>
          <div className="report-filters">
            <label>Activity<input required value={form.name} placeholder="Machine setups" onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Cost for the period<input type="number" min="0" step="0.01" required value={form.pool_amount} onChange={(e) => setForm({ ...form, pool_amount: e.target.value })} /></label>
            <label>Notes<input value={form.notes} onChange={(e) => setForm({ ...form, notes: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button className="primary" disabled={busy}>Save activity</button></div>
        </form>
      )}

      {!loaded ? <SkeletonTable rows={4} columns={3} /> : activities.length === 0 ? (
        <EmptyState icon="layers" title="No activities in this period" line="Add the shared costs you want to share out, then record who used them." action={{ label: 'New activity', onClick: () => setShowForm(true) }} />
      ) : (
        <>
          <form className="card" onSubmit={saveUsage}>
            <h2>Record usage</h2>
            <p className="muted">How much of an activity one product or customer used. Saving again for the same product replaces the number.</p>
            <div className="report-filters">
              <label>Activity<select required value={usage.activity_id} onChange={(e) => setUsage({ ...usage, activity_id: e.target.value })}>
                <option value="">Choose…</option>
                {activities.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></label>
              <label>Measured in<input required value={usage.driver_name} placeholder="setups" onChange={(e) => setUsage({ ...usage, driver_name: e.target.value })} /></label>
              <label>Product or customer<input required value={usage.cost_object} placeholder="Blue widget" onChange={(e) => setUsage({ ...usage, cost_object: e.target.value })} /></label>
              <label>Amount used<input type="number" min="0" step="any" required value={usage.units} onChange={(e) => setUsage({ ...usage, units: e.target.value })} /></label>
            </div>
            <div className="form-actions"><button className="primary" disabled={busy}>Save usage</button></div>
          </form>

          {report && report.errors.length > 0 && (
            <div className={`card ${k.attention}`} role="note">
              <strong>Needs attention</strong>
              <ul>{report.errors.map((e) => <li key={e}>{e.replace('no driver volume, so the pool cannot be allocated', 'no usage recorded yet, so its cost can’t be shared out')}</li>)}</ul>
            </div>
          )}

          {report && (
            <div className="card table-wrap">
              <h2>Cost per activity</h2>
              <table className={k.collapse}>
                <thead><tr><th>Activity</th><th>Cost</th><th className={k.lo}>Total used</th><th>Cost per unit</th><th>Shared to</th><th className={k.lo}>Not shared</th></tr></thead>
                <tbody>
                  {report.activities.map((a) => (
                    <tr key={a.id}>
                      <td>{a.name}</td><td>{money(a.poolAmount)}</td><td className={k.lo}>{a.totalUnits}</td><td>{money(a.rate)}</td>
                      <td className="wrap">{a.allocations.length === 0 ? '—' : a.allocations.map((x) => `${x.costObject} ${money(x.amount)}`).join('; ')}</td>
                      <td className={k.lo}>{money(a.unallocated)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}

          {report && (
            <div className="card table-wrap">
              <h2>Cost per product or customer</h2>
              {report.objects.length === 0 ? <EmptyState compact icon="search" title="Nothing shared out yet" line="Record usage above to see each product's share." /> : (
                <table>
                  <thead><tr><th>Product or customer</th><th>Share of overheads</th></tr></thead>
                  <tbody>{[...report.objects].sort((a, b) => b.total - a.total).map((o) => <tr key={o.costObject}><td>{o.costObject}</td><td>{money(o.total)}</td></tr>)}</tbody>
                </table>
              )}
            </div>
          )}
        </>
      )}
    </div>
  );
}

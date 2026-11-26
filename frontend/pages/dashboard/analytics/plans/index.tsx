import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AnalyticsNav, { Attention, ChartTable } from '@/components/AnalyticsNav';
import Segmented from '@/components/ui/Segmented';
import a from '@/styles/analytics.module.css';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { Card, LineChart, StatusPill } from '@/components/PlanningKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import {
  KIND_LABEL, Overview, SCENARIO_LABEL, VersionKind, compact, money, monthLabel, monthRangeLabel, thisMonth
} from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';
import p from '@/styles/planning.module.css';

// Plans: budgets, rolling forecasts and scenarios, each built from drivers. Open one to edit it,
// or tick a few to compare them month by month.

export default function PlansPage() {
  return <AppShell><Plans /></AppShell>;
}

type Compared = { base: string; versions: { id: string; name: string; scenario: string | null; months: { month: string; revenue: number; costs: number; profit: number }[] | null }[] };

function Plans() {
  const account = useAccount();
  const router = useRouter();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<{ name: string; kind: VersionKind; scenario: string; start_month: string; months: number; seed: boolean } | null>(null);
  const [picked, setPicked] = useState<string[]>([]);
  const [compared, setCompared] = useState<Compared | null>(null);
  const saving = useSubmit();
  const [query, setQuery] = useState('');
  const [kind, setKind] = useState<'all' | VersionKind>('all');

  const load = useCallback(async () => {
    try {
      const overview = await rpc<Overview>('planning', 'overview');
      setData(overview);
      setError('');
      setPicked((now) => (now.length ? now : overview.versions.filter((v) => v.kind !== 'forecast').slice(0, 3).map((v) => v.id)));
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  useEffect(() => {
    if (!picked.length) { setCompared(null); return; }
    rpc<Compared>('planning', 'compare', { p_versions: picked }).then(setCompared).catch(() => setCompared(null));
  }, [picked.join(',')]);

  const newPlan = () => setForm({ name: '', kind: 'budget', scenario: 'base', start_month: `${new Date().getFullYear()}-01-01`, months: 12, seed: true });

  const create = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    saving.run(async () => {
      try {
        const id = await rpc<string>('planning', 'save_version', {
          p_version: null,
          p_data: { name: form.name, kind: form.kind, scenario: form.kind === 'scenario' ? form.scenario : null, start_month: form.start_month, months: form.months }
        });
        if (form.seed) {
          const seeded = await rpc<any>('planning', 'seed_from_actuals', { p_version: id }).catch((err) => ({ error: err.message }));
          if (seeded?.error) toast.info('Plan made without drivers', { detail: seeded.error });
          else toast.success('Plan made from your last three months', { detail: `${seeded.drivers} drivers${seeded.people ? ` and ${seeded.people} people from HR` : ''}. Check them before you share it.` });
        } else {
          toast.success('Plan made', { detail: 'Add drivers to fill it in.' });
        }
        router.push(`/dashboard/analytics/plans/${id}`);
      } catch (err: any) {
        toast.error('The plan wasn’t made', { detail: err.message });
      }
    });
  };

  const months = useMemo(() => {
    const set = new Set<string>();
    compared?.versions.forEach((v) => v.months?.forEach((m) => set.add(m.month.slice(0, 10))));
    return Array.from(set).sort();
  }, [compared]);

  const base = data?.base || 'USD';
  const classes = [p.series1, p.series2, p.series3, p.series4];

  const versions = data?.versions || [];
  const kindCount = (k: VersionKind) => versions.filter((v) => v.kind === k).length;
  const needle = query.trim().toLowerCase();
  const listed = versions.filter((v) => (kind === 'all' || v.kind === kind) && (!needle || v.name.toLowerCase().includes(needle)));
  const budget = versions.find((v) => v.kind === 'budget' && (v.status === 'approved' || v.status === 'locked'));
  const waiting = versions.filter((v) => v.status === 'submitted');
  const losing = versions.filter((v) => v.revenue - v.costs < 0);

  return (
    <div className={`stack ${a.touch}`}>
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Plans</h1>
          {budget ? (
            <p className={a.headline}>
              <span>Approved budget: {budget.name}</span>
              <strong>{money(budget.revenue - budget.costs, base)} profit</strong>
              <span>{money(budget.revenue, base)} sales, {money(budget.costs, base)} costs · <Link href={`/dashboard/analytics/variance?v=${budget.id}`}>Actual against it</Link></span>
            </p>
          ) : <p className="muted">Budgets, rolling forecasts and what-if scenarios, built from drivers you can explain.</p>}
        </div>
        {canEdit && <button className="primary" onClick={newPlan}>New plan</button>}
      </div>

      <ErrorNotice title="Plans didn’t load" message={error} onRetry={load} />
      {!data && !error && <div aria-busy="true" aria-label="Loading plans"><SkeletonTable rows={3} columns={4} /></div>}

      {data && versions.length > 0 && (
        <Attention clear={budget ? 'No plans waiting for approval, and none planned at a loss.' : 'No plans waiting for approval.'}
          items={[
            ...(!budget ? [{ key: 'nobudget', flag: 'No budget', text: <>No budget is approved yet, so Variance has nothing firm to compare against.</> }] : []),
            ...waiting.map((v) => ({ key: `w${v.id}`, flag: 'Awaiting approval', text: <>{v.name}</>, action: <Link href={`/dashboard/analytics/plans/${v.id}`}>Review</Link> })),
            ...losing.map((v) => ({ key: `l${v.id}`, tone: 'danger' as const, flag: 'Loss', text: <>{v.name} plans a loss of <b className="tabular">{money(Math.abs(v.revenue - v.costs), base)}</b></>, action: <Link href={`/dashboard/analytics/plans/${v.id}`}>Open</Link> }))
          ]} />
      )}

      {data && versions.length > 0 && (
        <div className={a.filters}>
          <input type="search" aria-label="Find a plan" placeholder="Find a plan" value={query} onChange={(e) => setQuery(e.target.value)} />
          <Segmented label="Kind of plan" value={kind} onChange={setKind} options={[
            { value: 'all', label: `All ${versions.length}` },
            { value: 'budget', label: `Budgets ${kindCount('budget')}` },
            { value: 'forecast', label: `Forecasts ${kindCount('forecast')}` },
            { value: 'scenario', label: `Scenarios ${kindCount('scenario')}` }
          ]} />
        </div>
      )}
      {data && versions.length > 0 && listed.length === 0 && (
        <div className="card"><EmptyState compact icon="search" title="No plans match" line="Try another name or kind." action={{ label: 'Clear filters', onClick: () => { setQuery(''); setKind('all'); } }} /></div>
      )}

      {data && data.versions.length === 0 && (
        <div className="card">
          <EmptyState icon="analytics" title="No plans yet" line="Start one from your last three months of actuals, then adjust the drivers."
            action={canEdit ? { label: 'New plan', onClick: newPlan } : undefined} />
        </div>
      )}

      {listed.length > 0 && (
        <div className={p.versions}>
          {listed.map((v) => (
            <div key={v.id} className={`card ${p.version}`}>
              <div className={p.versionHead}>
                <div>
                  <Link href={`/dashboard/analytics/plans/${v.id}`}><strong>{v.name}</strong></Link>
                  <div className="muted small">{KIND_LABEL[v.kind]}{v.scenario ? `, ${SCENARIO_LABEL[v.scenario].toLowerCase()}` : ''} · {monthRangeLabel(v.start_month, v.months)}</div>
                </div>
                <StatusPill status={v.status} />
              </div>
              <div className={p.versionNums}>
                <div><span>Sales</span><b>{compact(v.revenue, base)}</b></div>
                <div><span>Costs</span><b>{compact(v.costs, base)}</b></div>
                <div><span>Profit</span><b className={v.revenue - v.costs < 0 ? p.bad : ''}>{compact(v.revenue - v.costs, base)}{v.revenue - v.costs < 0 && <span className={a.word}>loss</span>}</b></div>
              </div>
              <label className="small" style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                <input type="checkbox" aria-label={`Compare ${v.name}`} checked={picked.includes(v.id)} disabled={!picked.includes(v.id) && picked.length >= 4}
                  onChange={(e) => setPicked((now) => (e.target.checked ? [...now, v.id] : now.filter((id) => id !== v.id)))} />
                Compare
                {v.cash_overlay && <span className="chip">In the cash forecast</span>}
              </label>
            </div>
          ))}
        </div>
      )}

      {compared && compared.versions.length > 0 && (
        <Card title="Compare plans" aside="Profit each month">
          <p className="sr-only">{compared.versions.map((v) => `${v.name}: profit ${compact((v.months || []).reduce((s, m) => s + Number(m.profit || 0), 0), base)} in total.`).join(" ")}</p>
          <LineChart title="Profit each month for the plans being compared" months={months}
            series={compared.versions.map((v, i) => ({
              key: v.id, label: v.name, className: `${p.lineActual} ${classes[i % 4]}`,
              values: months.map((m) => v.months?.find((x) => x.month.slice(0, 10) === m)?.profit ?? null)
            }))}
            format={(n) => compact(n, base)} />
          <div className={p.chartLegend}>
            {compared.versions.map((v, i) => <span key={v.id} style={{ color: ['var(--series-1)', 'var(--series-2)', 'var(--good)', 'var(--warn)'][i % 4] }}><i />{v.name}</span>)}
          </div>
          <ChartTable caption="Profit each month for the plans being compared" head={['Month', ...compared.versions.map((v) => v.name)]}
            rows={months.map((m) => [monthLabel(m), ...compared.versions.map((v) => {
              const found = v.months?.find((x) => x.month.slice(0, 10) === m);
              return found ? money(found.profit, base) : '-';
            })])} />
          <div className="table-wrap" style={{ marginTop: 12 }}>
            <table>
              <thead><tr><th>Plan</th><th className="num">Sales</th><th className="num">Costs</th><th className="num">Profit</th><th className="num">Lowest month</th></tr></thead>
              <tbody>
                {compared.versions.map((v) => {
                  const ms = v.months || [];
                  const sum = (k: 'revenue' | 'costs' | 'profit') => ms.reduce((s, m) => s + Number(m[k]), 0);
                  const low = ms.length ? ms.reduce((a, b) => (Number(b.profit) < Number(a.profit) ? b : a)) : null;
                  return (
                    <tr key={v.id}>
                      <td>{v.name}</td>
                      <td className="num">{money(sum('revenue'), base)}</td>
                      <td className="num">{money(sum('costs'), base)}</td>
                      <td className={`num ${sum('profit') < 0 ? p.bad : ''}`}>{money(sum('profit'), base)}</td>
                      <td className="num">{low ? `${money(low.profit, base)} in ${monthLabel(low.month)}` : '-'}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
          <p className={p.source}>
            Plans marked “show in the cash forecast” are offered to Finance as an overlay on the 13-week cash view: each week gets the plan’s profit for those days, and the difference from your approved budget.
          </p>
        </Card>
      )}

      {form && (
        <Modal title="New plan" onClose={() => setForm(null)}>
          <form onSubmit={create} className="stack">
            <label>Name<input autoFocus required maxLength={80} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="Budget 2027" /></label>
            <div className="form-grid">
              <label>Kind
                <select value={form.kind} onChange={(e) => {
                  const kind = e.target.value as VersionKind;
                  setForm({ ...form, kind, start_month: kind === 'forecast' ? thisMonth() : form.start_month });
                }}>
                  <option value="budget">Budget</option>
                  <option value="forecast">Rolling forecast</option>
                  <option value="scenario">Scenario</option>
                </select>
              </label>
              {form.kind === 'scenario' && (
                <label>Scenario
                  <select value={form.scenario} onChange={(e) => setForm({ ...form, scenario: e.target.value })}>
                    <option value="base">Base</option><option value="upside">Upside</option><option value="downside">Downside</option>
                  </select>
                </label>
              )}
              <label>First month<input type="month" required value={form.start_month.slice(0, 7)} onChange={(e) => setForm({ ...form, start_month: `${e.target.value}-01` })} /></label>
              <label>Months<input type="number" min={1} max={36} value={form.months} onChange={(e) => setForm({ ...form, months: Number(e.target.value) })} /></label>
            </div>
            <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
              <input type="checkbox" checked={form.seed} onChange={(e) => setForm({ ...form, seed: e.target.checked })} />
              Start from my last three months: sales at their run rate, cost of sales as a share of sales, pay from HR
            </label>
            {form.kind === 'forecast' && <p className="muted small" style={{ margin: 0 }}>In a rolling forecast, months that have closed show what really happened. Start it a few months back to see them side by side.</p>}
            <div className="form-actions">
              <button type="button" onClick={() => setForm(null)}>Cancel</button>
              <button className="primary" disabled={saving.busy}>{saving.busy ? 'Making…' : 'Make plan'}</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}

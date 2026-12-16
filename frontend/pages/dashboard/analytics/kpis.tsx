import { FormEvent, useCallback, useEffect, useState } from 'react';
import Link from 'next/link';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/analytics.module.css';

// Saved KPIs (8382): a named number from the monthly summary, a target, and whether last month hit it.
export default function Kpis() {
  return <AppShell><KpisApp /></AppShell>;
}

type Measure = 'sales' | 'purchases' | 'expenses' | 'left_over' | 'margin_pct';
type Kpi = { id: string; name: string; measure: Measure; target: number; better: 'higher' | 'lower'; value: number | null; previous: number | null; status: 'on_track' | 'off_track' | 'no_data'; why: string };
type Data = { month: string; kpis: Kpi[] };
type Draft = { id: string | null; name: string; measure: Measure; target: string; better: 'higher' | 'lower' };

const MEASURES: { id: Measure; name: string }[] = [
  { id: 'sales', name: 'Sales' },
  { id: 'purchases', name: 'Purchases' },
  { id: 'expenses', name: 'Expenses' },
  { id: 'left_over', name: 'Left over (sales minus purchases and expenses)' },
  { id: 'margin_pct', name: 'Left over as % of sales' }
];
const STATUS: Record<Kpi['status'], { label: string; tone: string }> = {
  on_track: { label: 'On target', tone: 'success' },
  off_track: { label: 'Missed', tone: 'danger' },
  no_data: { label: 'No figures yet', tone: 'muted' }
};
const EMPTY: Draft = { id: null, name: '', measure: 'sales', target: '', better: 'higher' };

const show = (k: Pick<Kpi, 'measure'>, n: number | null) => n == null ? '—'
  : k.measure === 'margin_pct' ? `${n}%` : Number(n).toLocaleString(undefined, { maximumFractionDigits: 2 });

function KpisApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [draft, setDraft] = useState<Draft | null>(null);
  const [formError, setFormError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(() => rpc<Data>('analytics', 'bi8382_list').then(setData).catch((err) => setError(err.message)), []);
  useEffect(() => { load(); }, [load]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!draft) return;
    const target = Number(draft.target);
    if (!draft.name.trim()) { setFormError('Give the KPI a name.'); return; }
    if (draft.target.trim() === '' || Number.isNaN(target)) { setFormError('Set a target as a number.'); return; }
    run(async () => {
      try {
        await rpc('analytics', 'bi8382_save', { p_id: draft.id, p_name: draft.name.trim(), p_measure: draft.measure, p_target: target, p_better: draft.better });
        toast.success('KPI saved', { detail: draft.name.trim() });
        setDraft(null);
        await load();
      } catch (err: any) {
        setFormError(err.message);
      }
    });
  };

  const remove = async (k: Kpi) => {
    if (!(await confirmDialog(`Delete the KPI "${k.name}"? It is removed for everyone in the company.`))) return;
    try {
      await rpc('analytics', 'bi8382_delete', { p_id: k.id });
      toast.success('KPI deleted');
      load();
    } catch (err: any) {
      setError(err.message);
    }
  };

  const kpis = data?.kpis || [];
  const hit = kpis.filter((k) => k.status === 'on_track').length;

  return (
    <div className={`stack ${a.touch}`}>
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Saved KPIs</h1>
          {kpis.length && data ? (
            <p className={a.headline}>
              <span>{new Date(`${data.month.slice(0, 10)}T00:00:00`).toLocaleDateString(undefined, { month: 'long', year: 'numeric' })}</span>
              <strong>{hit} of {kpis.length} on target</strong>
            </p>
          ) : <p className="muted">Pick the numbers that matter, set a target, and see each month whether you hit it and why.</p>}
          <p className="muted small">Figures come from <Link href="/dashboard/analytics/at-a-glance">Business at a glance</Link>.</p>
        </div>
        <div className="row-actions"><button className="primary" onClick={() => { setFormError(''); setDraft(EMPTY); }}>New KPI</button></div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} />}

      {!data ? (error ? null : <div aria-busy="true" aria-label="Loading KPIs"><SkeletonTable rows={3} columns={5} /></div>) : !kpis.length ? (
        <div className="card">
          <EmptyState icon="analytics" title="No KPIs saved yet" line="For example: Sales of at least 50,000 a month, or expenses under 8,000."
            action={{ label: 'New KPI', onClick: () => setDraft(EMPTY) }} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>KPI</th><th className="num">Last month</th><th className="num">Month before</th><th className="num">Target</th><th>Result</th><th>Why?</th><th /></tr></thead>
            <tbody>
              {kpis.map((k) => (
                <tr key={k.id}>
                  <td>{k.name}<div className="muted small">{MEASURES.find((m) => m.id === k.measure)?.name}, {k.better} is better</div></td>
                  <td className="num">{show(k, k.value)}</td>
                  <td className="num">{show(k, k.previous)}</td>
                  <td className="num">{show(k, k.target)}</td>
                  <td><span className={`badge ${STATUS[k.status].tone}`}>{STATUS[k.status].label}</span></td>
                  <td className="small">{k.why}</td>
                  <td className="row-actions">
                    <button type="button" className="link" onClick={() => { setFormError(''); setDraft({ id: k.id, name: k.name, measure: k.measure, target: String(k.target), better: k.better }); }}>Edit</button>
                    <button type="button" className="link" onClick={() => remove(k)}>Delete</button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {draft && (
        <Modal title={draft.id ? 'Edit KPI' : 'New KPI'} onClose={() => setDraft(null)}>
          <form className="stack" onSubmit={save}>
            {formError && <ErrorNotice message={formError} />}
            <label>Name<input value={draft.name} maxLength={80} onChange={(e) => setDraft({ ...draft, name: e.target.value })} required /></label>
            <label>What to measure
              <select value={draft.measure} onChange={(e) => setDraft({ ...draft, measure: e.target.value as Measure })}>
                {MEASURES.map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}
              </select>
            </label>
            <label>Target{draft.measure === 'margin_pct' ? ' (%)' : ' per month'}<input inputMode="decimal" value={draft.target} onChange={(e) => setDraft({ ...draft, target: e.target.value })} required /></label>
            <label>Which is better
              <select value={draft.better} onChange={(e) => setDraft({ ...draft, better: e.target.value as Draft['better'] })}>
                <option value="higher">Higher is better (at or above the target)</option>
                <option value="lower">Lower is better (at or below the target)</option>
              </select>
            </label>
            <div className="row-actions">
              <button type="button" onClick={() => setDraft(null)}>Cancel</button>
              <button className="primary" type="submit" disabled={busy}>{busy ? 'Saving…' : 'Save KPI'}</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}

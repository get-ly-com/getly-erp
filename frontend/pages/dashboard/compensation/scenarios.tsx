import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CompNav from '@/components/CompNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton, { SkeletonText } from '@/components/Skeleton';
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Pay scenarios (8141): try a raise before running a review cycle. General %, a % per department, lift people to their
// band minimum, stop at the band maximum. Shows the extra cost and who changes most. Nothing is applied to anyone's pay.

type Result = {
  currency: string; people: number; current: number; new: number; extra: number; extra_month: number; extra_pct: number | null;
  lifted: number; capped: number;
  departments: { name: string; people: number; current: number; new: number; extra: number; pct: number }[];
  top: { employee_id: string; name: string; job_title: string | null; department: string; current: number; new: number; change: number; why: string }[];
};
type Scenario = { id: string; name: string; raise_pct: number; dept_pct: Record<string, number>; lift_to_min: boolean;
  cap_at_max: boolean; note: string | null; updated_at: string; result: Result };
type ListData = { departments: string[]; scenarios: Scenario[] };
type Form = { id: string | null; name: string; raise: string; dept: Record<string, string>; lift: boolean; cap: boolean; note: string };

const blank: Form = { id: null, name: '', raise: '3', dept: {}, lift: true, cap: false, note: '' };

export default function ScenariosPage() {
  return <AppShell><Scenarios /></AppShell>;
}

function Scenarios() {
  const [data, setData] = useState<ListData | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<Form>(blank);
  const [preview, setPreview] = useState<Result | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<ListData>('comp', 'sc8141_list')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const params = () => {
    const dept: Record<string, number> = {};
    Object.entries(form.dept).forEach(([k, v]) => { if (v.trim() !== '' && !Number.isNaN(Number(v))) dept[k] = Number(v); });
    return { p_raise: Number(form.raise || 0), p_dept: dept, p_lift: form.lift, p_cap: form.cap };
  };

  const tryIt = () => run(async () => {
    try { setPreview(await rpc<Result>('comp', 'sc8141_preview', params())); } catch (err: any) { toast.error(err.message); }
  });

  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!form.name.trim()) { toast.error('Give the scenario a name'); return; }
    run(async () => {
      try {
        const { p_raise, p_dept, p_lift, p_cap } = params();
        await rpc('comp', 'sc8141_save', { p_id: form.id, p_name: form.name, p_raise, p_dept, p_lift, p_cap, p_note: form.note || null });
        toast.success(form.id ? 'Scenario updated' : 'Scenario saved');
        setForm(blank); setPreview(null); await load();
      } catch (err: any) { toast.error(err.message); }
    });
  };

  const remove = async (s: Scenario) => {
    if (!(await confirmDialog(`Delete the scenario "${s.name}"?`))) return;
    run(async () => {
      try { await rpc('comp', 'sc8141_delete', { p_id: s.id }); toast.success('Scenario deleted'); await load(); } catch (err: any) { toast.error(err.message); }
    });
  };

  const edit = (s: Scenario) => {
    const dept: Record<string, string> = {};
    Object.entries(s.dept_pct || {}).forEach(([k, v]) => { dept[k] = String(v); });
    setForm({ id: s.id, name: s.name, raise: String(s.raise_pct), dept, lift: s.lift_to_min, cap: s.cap_at_max, note: s.note || '' });
    setPreview(s.result);
    window.scrollTo({ top: 0, behavior: 'smooth' });
  };

  if (error) return <div className="stack"><CompNav /><ErrorNotice title="Could not load pay scenarios" message={error} onRetry={() => { setError(''); load(); }} /></div>;
  if (!data) return <div className="stack"><CompNav /><div className="card"><Skeleton width={240} height={26} /><SkeletonText lines={6} /></div></div>;

  return (
    <div className="stack">
      <CompNav />
      <div className="page-head">
        <div>
          <h1>Pay scenarios</h1>
          <p className="muted">Try a pay rise and see what it costs before you run a review cycle. Nothing here changes anyone&apos;s pay.</p>
        </div>
      </div>

      <form className="card stack" onSubmit={save}>
        <h2 style={{ marginTop: 0 }}>{form.id ? 'Change scenario' : 'New scenario'}</h2>
        <div className="form-grid">
          <label>Name<input value={form.name} maxLength={120} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="e.g. 4% for everyone" /></label>
          <label>Raise for everyone (%)<input type="number" step="0.1" min={-50} max={100} value={form.raise} onChange={(e) => setForm({ ...form, raise: e.target.value })} /></label>
        </div>
        {data.departments.length > 0 && (
          <details>
            <summary>A different raise for some departments</summary>
            <div className="form-grid">
              {data.departments.map((d) => (
                <label key={d}>{d} (%)<input type="number" step="0.1" min={-50} max={100} placeholder={`same as everyone (${form.raise || 0})`}
                  value={form.dept[d] ?? ''} onChange={(e) => setForm({ ...form, dept: { ...form.dept, [d]: e.target.value } })} /></label>
              ))}
            </div>
          </details>
        )}
        <label className="check"><input type="checkbox" checked={form.lift} onChange={(e) => setForm({ ...form, lift: e.target.checked })} /> Lift anyone below their band minimum up to it</label>
        <label className="check"><input type="checkbox" checked={form.cap} onChange={(e) => setForm({ ...form, cap: e.target.checked })} /> Stop raises at the band maximum (nobody is cut)</label>
        <label>Note<textarea maxLength={500} rows={2} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></label>
        <div className="row-actions">
          <button type="button" disabled={busy} onClick={tryIt}>Work it out</button>
          <button type="submit" className="primary" disabled={busy}>{form.id ? 'Save changes' : 'Save scenario'}</button>
          {(form.id || preview) && <button type="button" className="ghost" disabled={busy} onClick={() => { setForm(blank); setPreview(null); }}>Clear</button>}
        </div>
      </form>

      {preview && <ResultView r={preview} />}

      <section className="card">
        <h2 style={{ marginTop: 0 }}>Saved scenarios</h2>
        {data.scenarios.length === 0 ? (
          <EmptyState compact icon="chart" title="No saved scenarios" line="Work one out above and save it to compare later." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Scenario</th><th>Rules</th><th className="num">Extra a year</th><th className="num">Extra a month</th><th className="num">Payroll change</th><th>Updated</th><th /></tr></thead>
              <tbody>
                {data.scenarios.map((s) => (
                  <tr key={s.id}>
                    <td>{s.name}{s.note && <div className="muted">{s.note}</div>}</td>
                    <td>{s.raise_pct}% for everyone{Object.keys(s.dept_pct || {}).length > 0 && `, ${Object.keys(s.dept_pct).length} department(s) different`}{s.lift_to_min && ', lift to band minimum'}{s.cap_at_max && ', stop at band maximum'}</td>
                    <td className="num">{money(s.result.extra, s.result.currency)}</td>
                    <td className="num">{money(s.result.extra_month, s.result.currency)}</td>
                    <td className="num">{s.result.extra_pct ?? 0}%</td>
                    <td>{formatDate(s.updated_at)}</td>
                    <td className="row-actions">
                      <button type="button" className="ghost small" onClick={() => edit(s)}>Open</button>
                      <button type="button" className="ghost small" disabled={busy} onClick={() => remove(s)}>Delete</button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </div>
  );
}

function ResultView({ r }: { r: Result }) {
  const cur = (v: number) => money(Number(v), r.currency);
  if (r.people === 0) return <EmptyState icon="users" title="No pay to model" line="Add pay to your employees in HR first." />;
  return (
    <section className="card stack">
      <h2 style={{ marginTop: 0 }}>What it costs</h2>
      <div className="stats">
        <div className="card"><span className="stat-label">Extra a year</span><span className="stat-value">{cur(r.extra)}</span><span className="muted">{r.extra_pct ?? 0}% more payroll</span></div>
        <div className="card"><span className="stat-label">Extra a month</span><span className="stat-value">{cur(r.extra_month)}</span></div>
        <div className="card"><span className="stat-label">New yearly payroll</span><span className="stat-value">{cur(r.new)}</span><span className="muted">from {cur(r.current)}, {r.people} people</span></div>
        <div className="card"><span className="stat-label">Band rules</span><span className="stat-value">{r.lifted + r.capped}</span><span className="muted">{r.lifted} lifted, {r.capped} stopped at maximum</span></div>
      </div>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Department</th><th className="num">People</th><th className="num">Raise</th><th className="num">Now</th><th className="num">After</th><th className="num">Extra</th></tr></thead>
          <tbody>
            {r.departments.map((d) => (
              <tr key={d.name}><td>{d.name}</td><td className="num">{d.people}</td><td className="num">{d.pct}%</td><td className="num">{cur(d.current)}</td><td className="num">{cur(d.new)}</td><td className="num">{cur(d.extra)}</td></tr>
            ))}
          </tbody>
        </table>
      </div>
      <h3>Biggest changes</h3>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Person</th><th>Department</th><th className="num">Now</th><th className="num">After</th><th className="num">Change</th><th>Why</th></tr></thead>
          <tbody>
            {r.top.map((p) => (
              <tr key={p.employee_id}><td>{p.name}{p.job_title && <div className="muted">{p.job_title}</div>}</td><td>{p.department}</td>
                <td className="num">{cur(p.current)}</td><td className="num">{cur(p.new)}</td><td className="num">{cur(p.change)}</td><td>{p.why}</td></tr>
            ))}
          </tbody>
        </table>
      </div>
    </section>
  );
}

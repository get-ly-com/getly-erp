import { FormEvent, useState } from 'react';
import AppShell from '@/components/AppShell';
import CompBenchmarks from '@/components/CompBenchmarks';
import CompNav from '@/components/CompNav';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { compaLabel, useComp } from '@/lib/comp';
import useSubmit from '@/lib/useSubmit';

export default function Compensation() {
  return <AppShell><PayBands /></AppShell>;
}

const BLANK = { id: '', code: '', name: '', rank: '', min: '', mid: '', max: '' };

function PayBands() {
  const { data, error, setError, load } = useComp();
  const [form, setForm] = useState<typeof BLANK | null>(null);
  const { busy, run } = useSubmit();

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        await rpc('comp', 'save_grade', {
          p_grade: form.id || null, p_code: form.code, p_name: form.name, p_rank: form.rank ? Number(form.rank) : 0,
          p_min: Number(form.min), p_mid: Number(form.mid), p_max: Number(form.max)
        });
        toast.success(form.id ? 'Grade updated' : 'Grade added');
        setForm(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const remove = (id: string, code: string) => {
    if (!window.confirm(`Delete grade ${code}?`)) return;
    return run(async () => {
      try {
        await rpc('comp', 'delete_grade', { p_grade: id });
        toast.success('Grade deleted');
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const place = (employee: string, grade: string) => run(async () => {
    try {
      await rpc('comp', 'set_position', { p_employee: employee, p_grade: grade || null });
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (!data) {
    return <div className="stack"><CompNav />{error ? <div className="stack" role="alert"><p className="error">{error}</p><div><button type="button" onClick={() => load()}>Try again</button></div></div> : <SkeletonTable rows={5} columns={6} />}</div>;
  }

  const cur = data.currency;
  const graded = data.people.filter((p) => p.compa !== null);
  const avgCompa = graded.length ? graded.reduce((s, p) => s + Number(p.compa), 0) / graded.length : null;
  const outside = data.people.filter((p) => p.annual && p.band_min !== null && (p.annual < Number(p.band_min) || p.annual > Number(p.band_max))).length;

  return (
    <div className="stack">
      <CompNav />
      <div className="page-head">
        <div>
          <h1>Pay bands</h1>
          <p className="muted">Grades with a min, mid and max annual pay in {cur}. Compa-ratio is pay ÷ band midpoint.</p>
        </div>
        {data.can_edit && <button className="primary" onClick={() => setForm(BLANK)}>Add grade</button>}
      </div>

      {error && <p className="error">{error}</p>}

      <div className="card">
        <p><strong>{data.people.length}</strong> people · <strong>{graded.length}</strong> in a grade · average compa-ratio <strong>{avgCompa === null ? '—' : avgCompa.toFixed(2)}</strong> · <strong>{outside}</strong> outside their band</p>
      </div>

      {form && (
        <form className="card" onSubmit={save}>
          <h2>{form.id ? `Edit ${form.code}` : 'Add a grade'}</h2>
          <div className="form-grid">
            <label>Code<input required maxLength={20} placeholder="G3" value={form.code} onChange={(e) => setForm({ ...form, code: e.target.value })} /></label>
            <label>Name<input maxLength={100} placeholder="Senior" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Order<input type="number" min="0" max="1000" value={form.rank} onChange={(e) => setForm({ ...form, rank: e.target.value })} /></label>
            <label>Minimum ({cur})<input required type="number" min="0" step="any" value={form.min} onChange={(e) => setForm({ ...form, min: e.target.value })} /></label>
            <label>Midpoint ({cur})<input required type="number" min="0" step="any" value={form.mid} onChange={(e) => setForm({ ...form, mid: e.target.value })} /></label>
            <label>Maximum ({cur})<input required type="number" min="0" step="any" value={form.max} onChange={(e) => setForm({ ...form, max: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Save grade</button>
          </div>
        </form>
      )}

      <div className="card table-wrap">
        <h2>Grades</h2>
        {data.grades.length === 0 ? (
          <EmptyState compact icon="money" title="No grades yet" line="Add grades with pay bands, then place people in them below." />
        ) : (
          <table>
            <thead><tr><th>Grade</th><th className="num">Minimum</th><th className="num">Midpoint</th><th className="num">Maximum</th><th className="num">People</th><th /></tr></thead>
            <tbody>
              {data.grades.map((g) => (
                <tr key={g.id}>
                  <td><strong>{g.code}</strong> {g.name && <span className="muted">{g.name}</span>}</td>
                  <td className="num">{g.min === null ? '—' : money(g.min, cur)}</td>
                  <td className="num">{g.mid === null ? '—' : money(g.mid, cur)}</td>
                  <td className="num">{g.max === null ? '—' : money(g.max, cur)}</td>
                  <td className="num">{g.people}</td>
                  <td className="num">
                    {data.can_edit && (
                      <>
                        <button type="button" className="ghost small" onClick={() => setForm({ id: g.id, code: g.code, name: g.name || '', rank: String(g.rank), min: String(g.min ?? ''), mid: String(g.mid ?? ''), max: String(g.max ?? '') })}>Edit</button>
                        <button type="button" className="ghost small" disabled={busy || g.people > 0} onClick={() => remove(g.id, g.code)}>Delete</button>
                      </>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      <div className="card table-wrap">
        <h2>People</h2>
        {data.people.length === 0 ? (
          <EmptyState compact icon="team" title="No employees yet" line="Add employees in HR first." />
        ) : (
          <table>
            <thead><tr><th>Employee</th><th>Grade</th><th className="num">Annual pay</th><th className="num">Band</th><th className="num">Compa-ratio</th><th className="num">In band</th></tr></thead>
            <tbody>
              {data.people.map((p) => (
                <tr key={p.employee_id}>
                  <td>{p.name} <span className="muted">{p.job_title || ''}</span></td>
                  <td>
                    {data.can_edit ? (
                      <select aria-label={`Grade for ${p.name}`} value={p.grade_id || ''} disabled={busy} onChange={(e) => place(p.employee_id, e.target.value)}>
                        <option value="">No grade</option>
                        {data.grades.map((g) => <option key={g.id} value={g.id}>{g.code}</option>)}
                      </select>
                    ) : (p.grade_code || '—')}
                  </td>
                  <td className="num">{p.annual ? money(p.annual, cur) : <span className="muted">No pay set</span>}</td>
                  <td className="num">{p.band_min === null ? '—' : `${money(p.band_min, cur)} – ${money(p.band_max, cur)}`}</td>
                  <td className="num">{compaLabel(p.compa === null ? null : Number(p.compa))}</td>
                  <td className="num">{p.penetration === null ? '—' : `${Math.round(Number(p.penetration) * 100)}%`}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
        <p className="muted">Pay comes from each employee's HR record. "In band" shows where pay sits between the minimum (0%) and maximum (100%).</p>
      </div>

      <CompBenchmarks canEdit={data.can_edit} />
    </div>
  );
}

import { FormEvent, useState } from 'react';
import AppShell from '@/components/AppShell';
import CompBenchmarks from '@/components/CompBenchmarks';
import CompNav from '@/components/CompNav';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { compaLabel, useComp } from '@/lib/comp';
import useSubmit from '@/lib/useSubmit';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/compensation.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Compensation() {
  return <AppShell><PayBands /></AppShell>;
}

const BLANK = { id: '', code: '', name: '', rank: '', min: '', mid: '', max: '' };

function PayBands() {
  const { data, error, setError, load } = useComp();
  const [form, setForm] = useState<typeof BLANK | null>(null);
  const [q, setQ] = useState('');
  const [show, setShow] = useState<'all' | 'outside' | 'ungraded'>('all');
  const { busy, run } = useSubmit();
  const [viewId, setViewId] = useState<string | null>(null);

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

  const remove = async (id: string, code: string) => {
    if (!(await confirmDialog(`Delete grade ${code}?`))) return;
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
    return <div className="stack"><CompNav />{error ? <ErrorNotice title="Could not load compensation" message={error} onRetry={() => load()} /> : <><SkeletonStats count={3} /><SkeletonTable rows={5} columns={6} /></>}</div>;
  }

  const cur = data.currency;
  const viewed = data.people.find((p) => p.employee_id === viewId) || null;
  const graded = data.people.filter((p) => p.compa !== null);
  const avgCompa = graded.length ? graded.reduce((s, p) => s + Number(p.compa), 0) / graded.length : null;
  const isOutside = (p: (typeof data.people)[number]) => !!p.annual && p.band_min !== null && (p.annual < Number(p.band_min) || p.annual > Number(p.band_max));
  const outside = data.people.filter(isOutside).length;
  const ungraded = data.people.filter((p) => !p.grade_id).length;
  const below = data.people.filter((p) => isOutside(p) && p.annual! < Number(p.band_min)).length;
  const needle = q.trim().toLowerCase();
  const people = data.people.filter((p) => (show === 'all' || (show === 'outside' ? isOutside(p) : !p.grade_id))
    && (!needle || `${p.name} ${p.job_title || ''} ${p.grade_code || ''}`.toLowerCase().includes(needle)));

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

      <ErrorNotice message={error} />

      <div className="stats">
        <div className="card"><span className="stat-label">People in a grade</span><span className="stat-value">{graded.length} <span className="muted small">of {data.people.length}</span></span></div>
        <div className="card"><span className="stat-label">Average compa-ratio</span><span className="stat-value">{avgCompa === null ? '—' : avgCompa.toFixed(2)}</span></div>
        <div className="card"><span className="stat-label">Outside their band</span><span className="stat-value">{outside}</span></div>
        <div className="card"><span className="stat-label">Grades</span><span className="stat-value">{data.grades.length}</span></div>
      </div>

      {(outside > 0 || (ungraded > 0 && data.grades.length > 0)) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {outside > 0 && <li><b>{outside}</b> {outside === 1 ? 'person is' : 'people are'} paid outside their band{below ? `, ${below} below the minimum (a retention and fairness risk)` : ''}. <button type="button" className="link" onClick={() => setShow('outside')}>Show them</button></li>}
            {ungraded > 0 && data.grades.length > 0 && <li><b>{ungraded}</b> {ungraded === 1 ? 'person has' : 'people have'} no grade, so their pay can’t be checked. <button type="button" className="link" onClick={() => setShow('ungraded')}>Place them</button></li>}
          </ul>
        </div>
      )}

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
          <EmptyState compact icon="money" title="No grades yet" line="Add grades with pay bands, then place people in them below." action={data.can_edit ? { label: 'Add grade', onClick: () => setForm(BLANK) } : undefined} />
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
          <EmptyState compact icon="team" title="No employees yet" line="Add employees in HR, then place them in a grade here." action={{ label: 'Go to HR', href: '/dashboard/hr' }} />
        ) : (
          <>
          <div className={k.listBar}>
            <label className={k.search}><span className="sr-only">Search people</span>
              <input type="search" placeholder="Search name, title or grade" value={q} onChange={(e) => setQ(e.target.value)} /></label>
            <Segmented label="Show people" size="sm" value={show} onChange={setShow} options={[
              { value: 'all', label: `All ${data.people.length}` }, { value: 'outside', label: `Outside band ${outside}` }, { value: 'ungraded', label: `No grade ${ungraded}` }]} />
          </div>
          {people.length === 0 ? <EmptyState compact icon="search" title="Nobody matches" line="Try another search or show everyone." action={{ label: 'Clear filters', onClick: () => { setQ(''); setShow('all'); } }} /> : (
          <table className={k.collapse}>
            <thead><tr><th>Employee</th><th>Grade</th><th className="num">Annual pay</th><th className={`num ${k.lo}`}>Band</th><th className="num">Compa-ratio</th><th className="num">In band</th></tr></thead>
            <tbody>
              {people.map((p) => (
                <tr key={p.employee_id}>
                  <td><button type="button" className="link" onClick={() => setViewId(p.employee_id)} aria-label={`Open pay details for ${p.name}`}>{p.name}</button> <span className="muted">{p.job_title || ''}</span></td>
                  <td>
                    {data.can_edit ? (
                      <select aria-label={`Grade for ${p.name}`} value={p.grade_id || ''} disabled={busy} onChange={(e) => place(p.employee_id, e.target.value)}>
                        <option value="">No grade</option>
                        {data.grades.map((g) => <option key={g.id} value={g.id}>{g.code}</option>)}
                      </select>
                    ) : (p.grade_code || '—')}
                  </td>
                  <td className="num">{p.annual ? money(p.annual, cur) : <span className="muted">No pay set</span>}</td>
                  <td className={`num ${k.lo}`}>{p.band_min === null ? '—' : `${money(p.band_min, cur)} – ${money(p.band_max, cur)}`}</td>
                  <td className="num">{compaLabel(p.compa === null ? null : Number(p.compa))}</td>
                  <td className="num">{p.penetration === null ? '—' : <span className={`badge ${Number(p.penetration) < 0 || Number(p.penetration) > 1 ? 'overdue' : 'active'}`}>{Number(p.penetration) < 0 ? 'Below ' : Number(p.penetration) > 1 ? 'Above ' : ''}{Math.round(Number(p.penetration) * 100)}%</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
          )}
          </>
        )}
        <p className="muted">Pay comes from each employee's HR record. "In band" shows where pay sits between the minimum (0%) and maximum (100%).</p>
      </div>

      <CompBenchmarks canEdit={data.can_edit} />

      <Drawer open={!!viewed} title={viewed?.name || ''} subtitle={viewed?.job_title || undefined} onClose={() => setViewId(null)}
        footer={viewed && <a className="button" href={`/dashboard/compensation/total-rewards?employee=${viewed.employee_id}`}>Total rewards statement</a>}>
        {viewed && (
          <dl className="stack">
            <div><dt className="stat-label">Annual pay</dt><dd className="stat-value">{viewed.annual ? money(viewed.annual, cur) : 'No pay set'}</dd></div>
            <div><dt className="stat-label">Grade</dt><dd>{viewed.grade_code || 'No grade'}</dd></div>
            <div><dt className="stat-label">Band</dt><dd>{viewed.band_min === null ? '—' : `${money(viewed.band_min, cur)} – ${money(viewed.band_max, cur)}`}</dd></div>
            <div><dt className="stat-label">Compa-ratio</dt><dd>{compaLabel(viewed.compa === null ? null : Number(viewed.compa))}</dd></div>
            <div><dt className="stat-label">Position in band</dt><dd>{viewed.penetration === null ? '—' : `${Math.round(Number(viewed.penetration) * 100)}% of the way from minimum to maximum`}</dd></div>
          </dl>
        )}
      </Drawer>
    </div>
  );
}

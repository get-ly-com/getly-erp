import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import { SkeletonStats, SkeletonTable, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/people.module.css';

// Performance appraisals: a review cycle gives everyone an appraisal. The person writes a self review,
// then their manager reviews and rates each goal from Goals, and 1:1 notes are kept alongside.
export default function Appraisals() {
  return <AppShell><AppraisalsApp /></AppShell>;
}

const STATUS: Record<string, { label: string; tone: string }> = {
  self_review: { label: 'Self review', tone: '' },
  manager_review: { label: 'Manager review', tone: 'overdue' },
  completed: { label: 'Completed', tone: 'done' }
};
const RATINGS = ['', '1 · Below expectations', '2 · Partly meets', '3 · Meets expectations', '4 · Exceeds', '5 · Outstanding'];

function AppraisalsApp() {
  const [data, setData] = useState<any | null>(null);
  const [error, setError] = useState('');
  const [cycleId, setCycleId] = useState('');
  const [cycleForm, setCycleForm] = useState<any | null>(null);
  const [open, setOpen] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const load = async () => {
    try { setData(await rpc('hr', 'appraisals_overview')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const run = async (fn: () => Promise<any>, done: string) => {
    setBusy(true);
    try { const r = await fn(); toast.success(done); await load(); return r ?? true; }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); return undefined; }
    finally { setBusy(false); }
  };

  if (!data) return <div className="stack"><HrNav />{error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={4} /><SkeletonTable rows={5} columns={5} /></>}</div>;

  const cycle = data.cycles.find((c: any) => c.id === cycleId) || data.cycles.find((c: any) => c.status === 'open') || data.cycles[0];
  const rows = cycle ? data.appraisals.filter((a: any) => a.cycle_id === cycle.id) : [];
  const waitingOnMe = rows.filter((a: any) => (a.is_me && a.status === 'self_review') || (a.i_review && a.status === 'manager_review'));
  const saveCycle = (e: FormEvent) => { e.preventDefault(); run(() => rpc('hr', 'review_cycle_save', { p_data: cycleForm }), 'Review cycle saved').then((id) => { if (id) { setCycleForm(null); if (typeof id === 'string') setCycleId(id); } }); };

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Appraisals</h1>
          <p className="muted">Review cycles with a self review, a manager review, ratings on each <Link href="/dashboard/hr/goals">goal</Link> and 1:1 notes.</p>
        </div>
        {data.is_admin && <button onClick={() => setCycleForm({ name: '', period_start: '', period_end: '', self_due: '', manager_due: '' })}>New review cycle</button>}
      </div>

      {data.cycles.length === 0 ? (
        <div className="card"><EmptyState icon="check" title="No review cycles yet" line={data.is_admin ? 'Start a review cycle for a period, then launch it to give everyone an appraisal.' : 'Your HR admin has not started a review cycle yet.'} /></div>
      ) : (
        <>
          {data.cycles.length > 1 && <Segmented label="Review cycle" value={cycle.id} onChange={(v: string) => setCycleId(v)} options={data.cycles.map((c: any) => ({ value: c.id, label: c.name }))} />}
          <div className="stats">
            <div className="card"><div className="stat-label">{cycle.name}</div><div className="stat-value">{cycle.status === 'draft' ? 'Draft' : cycle.status === 'open' ? 'Open' : 'Closed'}</div><div className="muted small">{formatDate(cycle.period_start)} to {formatDate(cycle.period_end)}</div></div>
            <div className="card"><div className="stat-label">Completed</div><div className="stat-value">{cycle.completed} of {cycle.total}</div></div>
            <div className="card"><div className="stat-label">Average rating</div><div className="stat-value">{cycle.average ?? '—'}</div></div>
            <div className="card"><div className="stat-label">Due</div><div className="stat-value" style={{ fontSize: '1rem' }}>Self {cycle.self_due ? formatDate(cycle.self_due) : '—'}<br />Manager {cycle.manager_due ? formatDate(cycle.manager_due) : '—'}</div></div>
          </div>

          {data.is_admin && (
            <div className="actions">
              {cycle.status === 'draft' && <button className="primary" disabled={busy} onClick={() => run(() => rpc('hr', 'review_cycle_status', { p_cycle: cycle.id, p_status: 'open' }), 'Cycle launched: appraisals created')}>Launch cycle</button>}
              {cycle.status === 'open' && <button disabled={busy} onClick={() => run(() => rpc('hr', 'review_cycle_status', { p_cycle: cycle.id, p_status: 'closed' }), 'Cycle closed')}>Close cycle</button>}
              {cycle.status !== 'closed' && <button onClick={() => setCycleForm({ ...cycle })}>Edit cycle</button>}
            </div>
          )}

          {waitingOnMe.length > 0 && <p className="notice" role="status">{waitingOnMe.length} appraisal{waitingOnMe.length === 1 ? ' is' : 's are'} waiting on you.</p>}

          {rows.length === 0 ? (
            <div className="card"><EmptyState compact icon="check" title={cycle.status === 'draft' ? 'Not launched yet' : 'No appraisals you can see'} line={cycle.status === 'draft' ? 'Launch the cycle to create an appraisal for each person.' : 'Appraisals show for the person, their manager and HR admins.'} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Person</th><th>Reviewer</th><th>Stage</th><th>Self</th><th>Manager</th></tr></thead>
                <tbody>
                  {rows.map((a: any) => (
                    <tr key={a.id}>
                      <td className="wrap"><button type="button" className="link" onClick={() => setOpen(a.id)}><strong>{a.employee}</strong></button>{a.is_me && ' (me)'}{a.job_title && <div className="muted small">{a.job_title}</div>}</td>
                      <td>{a.reviewer || <span className="muted">No manager</span>}</td>
                      <td><span className={`badge ${STATUS[a.status].tone}`}>{STATUS[a.status].label}</span></td>
                      <td>{a.self_rating ?? <span className="muted">—</span>}</td>
                      <td>{a.manager_rating ?? <span className="muted">—</span>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}

      {cycleForm && (
        <form className="card" onSubmit={saveCycle}>
          <h3>{cycleForm.id ? 'Edit review cycle' : 'New review cycle'}</h3>
          <div className="form-grid">
            <label style={{ gridColumn: '1 / -1' }}>Name<input required maxLength={120} placeholder="H1 2027 performance review" value={cycleForm.name} onChange={(e) => setCycleForm({ ...cycleForm, name: e.target.value })} /></label>
            <label>Period from<input type="date" required value={cycleForm.period_start} onChange={(e) => setCycleForm({ ...cycleForm, period_start: e.target.value })} /></label>
            <label>Period to<input type="date" required value={cycleForm.period_end} onChange={(e) => setCycleForm({ ...cycleForm, period_end: e.target.value })} /></label>
            <label>Self review due<input type="date" value={cycleForm.self_due || ''} onChange={(e) => setCycleForm({ ...cycleForm, self_due: e.target.value })} /></label>
            <label>Manager review due<input type="date" value={cycleForm.manager_due || ''} onChange={(e) => setCycleForm({ ...cycleForm, manager_due: e.target.value })} /></label>
          </div>
          <div className="actions"><button type="button" onClick={() => setCycleForm(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
        </form>
      )}

      <AppraisalDrawer id={open} onClose={() => setOpen(null)} onChanged={load} />
    </div>
  );
}

function Rating({ label, value, onChange, disabled }: { label: string; value: any; onChange: (v: number | null) => void; disabled?: boolean }) {
  return (
    <label>{label}
      <select value={value ?? ''} disabled={disabled} onChange={(e) => onChange(e.target.value ? Number(e.target.value) : null)}>
        <option value="">Not rated</option>
        {[1, 2, 3, 4, 5].map((n) => <option key={n} value={n}>{RATINGS[n]}</option>)}
      </select>
    </label>
  );
}

function AppraisalDrawer({ id, onClose, onChanged }: { id: string | null; onClose: () => void; onChanged: () => Promise<void> }) {
  const [d, setD] = useState<any | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<any>({});
  const [note, setNote] = useState({ met_on: today(), notes: '', actions: '' });
  const [busy, setBusy] = useState(false);

  const load = async (aid: string) => {
    try {
      const row = await rpc<any>('hr', 'appraisal_detail', { p_appraisal: aid });
      setD(row);
      setForm({ self_rating: row.self_rating, self_summary: row.self_summary || '', manager_rating: row.manager_rating, manager_summary: row.manager_summary || '',
        strengths: row.strengths || '', improvements: row.improvements || '', goals: row.goals.map((g: any) => ({ ...g })) });
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { setD(null); setNote({ met_on: today(), notes: '', actions: '' }); if (id) load(id); }, [id]);

  const act = async (fn: () => Promise<any>, done: string) => {
    setBusy(true);
    try { await fn(); toast.success(done); await Promise.all([load(d.id), onChanged()]); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    finally { setBusy(false); }
  };
  const setGoal = (gid: string, key: string, value: any) => setForm((f: any) => ({ ...f, goals: f.goals.map((g: any) => g.id === gid ? { ...g, [key]: value } : g) }));

  const open = d?.cycle.status === 'open';
  const canSelf = open && d && d.status === 'self_review' && (d.role === 'self' || d.role === 'admin');
  const canManager = open && d && d.status !== 'completed' && (d.role === 'manager' || (d.role === 'admin' && d.status === 'manager_review'));
  const canNote = d && (d.role === 'manager' || d.role === 'admin');
  const saveSelf = (submit: boolean) => act(() => rpc('hr', 'appraisal_self_save', { p_appraisal: d.id, p_submit: submit,
    p_data: { self_rating: form.self_rating, self_summary: form.self_summary, goals: form.goals.map((g: any) => ({ id: g.id, self_rating: g.self_rating })) } }), submit ? 'Self review sent to the manager' : 'Draft saved');
  const saveManager = (submit: boolean) => act(() => rpc('hr', 'appraisal_manager_save', { p_appraisal: d.id, p_submit: submit,
    p_data: { manager_rating: form.manager_rating, manager_summary: form.manager_summary, strengths: form.strengths, improvements: form.improvements,
      goals: form.goals.map((g: any) => ({ id: g.id, manager_rating: g.manager_rating, comment: g.comment })) } }), submit ? 'Appraisal completed' : 'Draft saved');
  const addNote = (e: FormEvent) => { e.preventDefault(); act(() => rpc('hr', 'one_on_one_save', { p_appraisal: d.id, p_data: note }), '1:1 notes saved').then(() => setNote({ met_on: today(), notes: '', actions: '' })); };

  return (
    <Drawer open={!!id} title={d?.employee || 'Appraisal'} subtitle={d ? `${d.cycle.name} · ${STATUS[d.status].label}` : undefined} onClose={onClose}>
      {!d ? (error ? <ErrorNotice message={error} onRetry={() => { if (id) load(id); }} /> : <SkeletonText lines={4} />) : (
        <div className="stack">
          <p className="muted small">Reviewer {d.reviewer || 'not set'}{d.self_submitted_at ? ` · Self review sent ${formatDate(d.self_submitted_at)}` : ''}{d.manager_submitted_at ? ` · Completed ${formatDate(d.manager_submitted_at)}` : ''}</p>

          <section>
            <h3>Goals</h3>
            {form.goals.length === 0 ? <p className="muted">No goals in this period. Add goals on the person’s Goals tab and they show here to rate.</p> : form.goals.map((g: any) => (
              <div key={g.id} className="card" style={{ marginBottom: 8 }}>
                <strong>{g.title}</strong>
                <div className={s.progress} aria-label={`${Math.round(g.progress)}% done`}><span style={{ width: `${g.progress}%` }} /></div>
                <div className="muted small">{Math.round(g.progress)}% · {g.current_value ?? '—'} of {g.target_value ?? '—'} {g.unit || ''}{g.due_date ? ` · due ${formatDate(g.due_date)}` : ''}{g.weight ? ` · weight ${g.weight}` : ''}</div>
                <div className="form-grid">
                  <Rating label="Self rating" value={g.self_rating} disabled={!canSelf} onChange={(v) => setGoal(g.id, 'self_rating', v)} />
                  {(canManager || g.manager_rating) && <Rating label="Manager rating" value={g.manager_rating} disabled={!canManager} onChange={(v) => setGoal(g.id, 'manager_rating', v)} />}
                  {(canManager || g.comment) && <label style={{ gridColumn: '1 / -1' }}>Manager comment<input maxLength={1000} disabled={!canManager} value={g.comment || ''} onChange={(e) => setGoal(g.id, 'comment', e.target.value)} /></label>}
                </div>
              </div>
            ))}
          </section>

          <section>
            <h3>Self review</h3>
            {d.role === 'manager' && !d.self_submitted_at ? <p className="muted">Shows here once {d.employee} sends it.</p> : (
              <div className="form-grid">
                <Rating label="Overall self rating" value={form.self_rating} disabled={!canSelf} onChange={(v) => setForm({ ...form, self_rating: v })} />
                <label style={{ gridColumn: '1 / -1' }}>Summary<textarea rows={4} maxLength={5000} disabled={!canSelf} placeholder="What went well, what was hard, what you want next" value={form.self_summary} onChange={(e) => setForm({ ...form, self_summary: e.target.value })} /></label>
              </div>
            )}
            {canSelf && <div className="actions"><button disabled={busy} onClick={() => saveSelf(false)}>Save draft</button><button className="primary" disabled={busy} onClick={() => saveSelf(true)}>Send to manager</button></div>}
          </section>

          <section>
            <h3>Manager review</h3>
            {d.role === 'self' && d.status !== 'completed' ? <p className="muted">Shows here once your manager completes it.</p> : (
              <div className="form-grid">
                <Rating label="Overall rating" value={form.manager_rating} disabled={!canManager} onChange={(v) => setForm({ ...form, manager_rating: v })} />
                <label style={{ gridColumn: '1 / -1' }}>Summary<textarea rows={3} maxLength={5000} disabled={!canManager} value={form.manager_summary} onChange={(e) => setForm({ ...form, manager_summary: e.target.value })} /></label>
                <label>Strengths<textarea rows={2} maxLength={3000} disabled={!canManager} value={form.strengths} onChange={(e) => setForm({ ...form, strengths: e.target.value })} /></label>
                <label>To work on<textarea rows={2} maxLength={3000} disabled={!canManager} value={form.improvements} onChange={(e) => setForm({ ...form, improvements: e.target.value })} /></label>
              </div>
            )}
            {canManager && <div className="actions"><button disabled={busy} onClick={() => saveManager(false)}>Save draft</button><button className="primary" disabled={busy} onClick={() => saveManager(true)}>Complete appraisal</button></div>}
          </section>

          <section>
            <h3>1:1 meetings</h3>
            {canNote && (
              <form onSubmit={addNote} className="form-grid">
                <label>Met on<input type="date" required max={today()} value={note.met_on} onChange={(e) => setNote({ ...note, met_on: e.target.value })} /></label>
                <label style={{ gridColumn: '1 / -1' }}>What you talked about<textarea required rows={3} maxLength={5000} value={note.notes} onChange={(e) => setNote({ ...note, notes: e.target.value })} /></label>
                <label style={{ gridColumn: '1 / -1' }}>Actions agreed<input maxLength={3000} value={note.actions} onChange={(e) => setNote({ ...note, actions: e.target.value })} /></label>
                <div className="actions"><button className="primary" disabled={busy}>Add 1:1 notes</button></div>
              </form>
            )}
            {d.one_on_ones.length === 0 ? <p className="muted">No 1:1 notes yet.</p> : (
              <ul className="stack" style={{ listStyle: 'none', padding: 0 }}>
                {d.one_on_ones.map((o: any) => (
                  <li key={o.id} className="card">
                    <div className="muted small">{formatDate(o.met_on)}{o.by ? ` · ${o.by}` : ''}</div>
                    <p style={{ whiteSpace: 'pre-wrap', margin: '4px 0' }}>{o.notes}</p>
                    {o.actions && <p className="small" style={{ margin: 0 }}><b>Actions:</b> {o.actions}</p>}
                  </li>
                ))}
              </ul>
            )}
          </section>
        </div>
      )}
    </Drawer>
  );
}

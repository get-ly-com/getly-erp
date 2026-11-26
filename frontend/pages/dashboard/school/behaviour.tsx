import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import SchoolNav from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import st from '@/styles/school.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Behaviour log: merits and incidents with a category, points and what was done. Parents can be told,
// and term totals show on the report card.
export default function Behaviour() {
  return <AppShell><BehaviourApp /></AppShell>;
}

type Entry = { id: string; contact_id: string; name: string; class_id: string | null; class: string | null; kind: 'merit' | 'incident'; category: string;
  points: number; happened_on: string; details: string | null; action_taken: string | null; share_with_parents: boolean; notified_at: string | null;
  notified: string | null; by: string | null; can_edit: boolean };
type Total = { contact_id: string; name: string; merits: number; merit_points: number; incidents: number; incident_points: number; net: number };
type Data = { can_admin: boolean; classes: { id: string; name: string }[]; students: { contact_id: string; name: string; class_id: string; roll_no: string | null }[];
  entries: Entry[]; totals: Total[]; categories: { kind: string; category: string }[] };

const MERITS = ['Effort', 'Kindness', 'Achievement', 'Helping others', 'Leadership', 'Good homework', 'Attendance'];
const INCIDENTS = ['Disruption', 'Lateness', 'Homework not done', 'Uniform', 'Unkind words', 'Bullying', 'Fighting', 'Damage to property', 'Phone use'];
const daysAgo = (n: number) => { const d = new Date(); d.setDate(d.getDate() - n); return d.toISOString().slice(0, 10); };
type Form = { id?: string; contact_id: string; kind: 'merit' | 'incident'; category: string; points: string; happened_on: string; details: string;
  action_taken: string; share_with_parents: boolean; notify: boolean; notified_at?: string | null };
const blank = (kind: 'merit' | 'incident' = 'merit'): Form => ({ contact_id: '', kind, category: '', points: '1', happened_on: today(), details: '', action_taken: '',
  share_with_parents: false, notify: false });

function BehaviourApp() {
  const [classId, setClassId] = useState('');
  const [range, setRange] = useState({ from: daysAgo(30), to: today() });
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<Form | null>(null);
  const [view, setView] = useState<'log' | 'totals'>('log');
  const { busy, run } = useSubmit();

  const load = () => rpc<Data>('learning', 'school_behaviour', { p_class: classId || null, p_from: range.from, p_to: range.to })
    .then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, [classId, range.from, range.to]);

  const suggestions = (kind: string) => Array.from(new Set([...(kind === 'merit' ? MERITS : INCIDENTS),
    ...(data?.categories || []).filter((c) => c.kind === kind).map((c) => c.category)]));

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    run(async () => {
      try {
        const r = await rpc<{ id: string; notified: string | null }>('learning', 'school_behaviour_save', { p_data: { ...form, points: Number(form.points) } });
        toast.success(form.kind === 'merit' ? 'Merit saved' : 'Incident saved',
          r.notified ? { detail: r.notified === 'nobody to send to' ? 'No parent email or text on file, so nobody was told.' : `Parents told: ${r.notified}.` } : undefined);
        setForm(null);
        await load();
      } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
    });
  };

  const remove = (e: Entry) => run(async () => {
    if (!(await confirmDialog(`Delete this ${e.kind} for ${e.name}?`))) return;
    try { await rpc('learning', 'school_behaviour_delete', { p_id: e.id }); toast.success('Deleted'); setForm(null); await load(); }
    catch (err: any) { toast.error('Could not delete', { detail: err.message }); }
  });

  const edit = (e: Entry) => setForm({ id: e.id, contact_id: e.contact_id, kind: e.kind, category: e.category, points: String(e.points), happened_on: e.happened_on,
    details: e.details || '', action_taken: e.action_taken || '', share_with_parents: e.share_with_parents, notify: false, notified_at: e.notified_at });

  const merits = (data?.entries || []).filter((e) => e.kind === 'merit');
  const incidents = (data?.entries || []).filter((e) => e.kind === 'incident');

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div>
          <h1>Behaviour</h1>
          <p className="muted">Record merits and incidents, what was done about them, and tell parents when it matters. Term totals show on the report card.</p>
        </div>
        <div className="actions">
          <button className="primary" disabled={!data?.students.length} onClick={() => setForm(blank('merit'))}>Add merit</button>
          <button disabled={!data?.students.length} onClick={() => setForm(blank('incident'))}>Record incident</button>
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}

      <div className="card form-grid">
        <label>Class
          <select value={classId} onChange={(e) => setClassId(e.target.value)}>
            <option value="">All classes</option>
            {(data?.classes || []).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
          </select>
        </label>
        <label>From<input type="date" value={range.from} max={range.to} onChange={(e) => setRange({ ...range, from: e.target.value })} /></label>
        <label>To<input type="date" value={range.to} min={range.from} onChange={(e) => setRange({ ...range, to: e.target.value })} /></label>
      </div>

      {!data ? (error ? null : <SkeletonTable rows={6} columns={5} />) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Merits</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{merits.length}</strong><span className="muted small">{merits.reduce((s, e) => s + e.points, 0)} points</span></div>
            <div className="card"><span className="muted small">Incidents</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{incidents.length}</strong><span className="muted small">{incidents.reduce((s, e) => s + e.points, 0)} points</span></div>
            <div className="card"><span className="muted small">Students with an entry</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{data.totals.length}</strong></div>
          </div>

          <div className="actions" role="tablist" aria-label="View">
            <button role="tab" aria-selected={view === 'log'} className={view === 'log' ? 'primary' : 'ghost'} onClick={() => setView('log')}>Log</button>
            <button role="tab" aria-selected={view === 'totals'} className={view === 'totals' ? 'primary' : 'ghost'} onClick={() => setView('totals')}>Totals by student</button>
          </div>

          {view === 'log' ? (
            data.entries.length === 0 ? (
              <div className="card"><EmptyState icon="docs" title="Nothing recorded in this period" line="Add a merit when a student does well, or record an incident and what you did about it." /></div>
            ) : (
              <div className="card table-wrap">
                <table>
                  <thead><tr><th>Date</th><th>Student</th><th>Type</th><th className="num">Points</th><th className={st.wide}>What happened</th><th className={st.wide}>Parents</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>{data.entries.map((e) => (
                    <tr key={e.id}>
                      <td className="small">{formatDate(e.happened_on)}</td>
                      <td><strong>{e.name}</strong>{e.class && <div className="muted small">{e.class}</div>}</td>
                      <td><span className={`badge ${e.kind === 'merit' ? 'paid' : 'overdue'}`}>{e.kind === 'merit' ? 'Merit' : 'Incident'}</span><div className="small">{e.category}</div></td>
                      <td className="num">{e.kind === 'merit' ? `+${e.points}` : `-${e.points}`}</td>
                      <td className={`small ${st.wide}`}>{e.details || ''}{e.action_taken && <div className="muted">Action: {e.action_taken}</div>}{e.by && <div className="muted">By {e.by}</div>}</td>
                      <td className={`small ${st.wide}`}>{e.notified_at ? `Told (${e.notified})` : e.share_with_parents ? 'On parent link' : <span className="muted">Not shared</span>}</td>
                      <td>{e.can_edit && <button className="ghost" aria-label={`Edit ${e.kind} for ${e.name}`} onClick={() => edit(e)}>Edit</button>}</td>
                    </tr>
                  ))}</tbody>
                </table>
              </div>
            )
          ) : (
            data.totals.length === 0 ? <div className="card"><p className="muted">No entries in this period.</p></div> : (
              <div className="card table-wrap">
                <table>
                  <thead><tr><th>Student</th><th className="num">Merits</th><th className="num">Merit points</th><th className="num">Incidents</th><th className="num">Incident points</th><th className="num">Net</th></tr></thead>
                  <tbody>{data.totals.map((t) => (
                    <tr key={t.contact_id}><td><strong>{t.name}</strong></td><td className="num">{t.merits}</td><td className="num">{t.merit_points}</td><td className="num">{t.incidents}</td><td className="num">{t.incident_points}</td>
                      <td className="num">{t.net < 0 ? <span className="badge overdue">{t.net}</span> : t.net}</td></tr>
                  ))}</tbody>
                </table>
              </div>
            )
          )}
        </>
      )}

      {form && data && (
        <Modal title={form.id ? 'Edit entry' : form.kind === 'merit' ? 'Add merit' : 'Record incident'} onClose={() => setForm(null)}>
          <form className="stack" onSubmit={save}>
            <div className="form-grid">
              <label>Student
                <select required disabled={!!form.id} value={form.contact_id} onChange={(e) => setForm({ ...form, contact_id: e.target.value })}>
                  <option value="">Choose</option>
                  {(form.id && !data.students.some((s) => s.contact_id === form.contact_id))
                    ? <option value={form.contact_id}>{data.entries.find((e) => e.id === form.id)?.name}</option> : null}
                  {data.students.filter((s, i, all) => all.findIndex((x) => x.contact_id === s.contact_id) === i)
                    .map((s) => <option key={s.contact_id} value={s.contact_id}>{s.name}{s.roll_no ? ` (${s.roll_no})` : ''}</option>)}
                </select>
              </label>
              <label>Type
                <select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value as Form['kind'], category: '' })}>
                  <option value="merit">Merit</option>
                  <option value="incident">Incident</option>
                </select>
              </label>
              <label>Category
                <input required list="behaviour-categories" maxLength={80} value={form.category} onChange={(e) => setForm({ ...form, category: e.target.value })} />
                <datalist id="behaviour-categories">{suggestions(form.kind).map((c) => <option key={c} value={c} />)}</datalist>
              </label>
              <label>Points<input type="number" min="0" max="100" required value={form.points} onChange={(e) => setForm({ ...form, points: e.target.value })} /></label>
              <label>Date<input type="date" required max={today()} value={form.happened_on} onChange={(e) => setForm({ ...form, happened_on: e.target.value })} /></label>
            </div>
            <label>What happened<textarea rows={3} maxLength={4000} value={form.details} onChange={(e) => setForm({ ...form, details: e.target.value })} /></label>
            <label>Action taken<textarea rows={2} maxLength={2000} value={form.action_taken} onChange={(e) => setForm({ ...form, action_taken: e.target.value })}
              placeholder={form.kind === 'incident' ? 'Spoke with the student, lunchtime detention' : 'Certificate in assembly'} /></label>
            <label className="check"><input type="checkbox" checked={form.share_with_parents || form.notify || !!form.notified_at} disabled={form.notify || !!form.notified_at}
              onChange={(e) => setForm({ ...form, share_with_parents: e.target.checked })} /> Show on the parent link</label>
            {form.notified_at ? <p className="muted small">Parents were told on {formatDate(form.notified_at)}.</p> : (
              <label className="check"><input type="checkbox" checked={form.notify} onChange={(e) => setForm({ ...form, notify: e.target.checked })} /> Tell parents now by email and text</label>
            )}
            <div className="actions">
              {form.id && <button type="button" className="danger" disabled={busy} onClick={() => { const e = data.entries.find((x) => x.id === form.id); if (e) remove(e); }}>Delete</button>}
              <button type="button" onClick={() => setForm(null)}>Cancel</button>
              <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}

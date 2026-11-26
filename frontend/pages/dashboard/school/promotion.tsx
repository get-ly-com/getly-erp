import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import SchoolNav from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import st from '@/styles/school.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// End of year: move every class up to its next class in one go, graduate the final year, and handle the
// exceptions (repeat the year, leave, or a different class). Preview first; every run is recorded and the latest can be undone.
export default function Promotion() {
  return <AppShell><PromotionApp /></AppShell>;
}

type Klass = { id: string; name: string; year_label: string | null; is_active: boolean; students: number };
type Run = { id: string; label: string | null; promoted: number; repeated: number; graduated: number; left: number; by: string | null; created_at: string;
  undone_at: string | null; undone_by: string | null };
type Data = { can_admin: boolean; classes: Klass[]; runs: Run[];
  leavers: { contact_id: string; name: string; reason: string; left_on: string; last_class: string | null }[] };
type Action = 'promote' | 'repeat' | 'graduate' | 'leave';
type PreviewRow = { contact_id: string; name: string; roll_no: string | null; from_class_id: string; from_class: string; action: Action; to_class_id: string | null; to_class: string | null };
type Preview = { rows: PreviewRow[]; counts: Record<Action, number>; missing_class: number; targets: { class_id: string; class: string; joining: number; staying: number }[] };
type Exception = { contact_id: string; from: string; action: Action; to?: string };

const ACTIONS: Record<Action, string> = { promote: 'Move up', repeat: 'Repeat the year', graduate: 'Graduate', leave: 'Leaving' };
const BADGE: Record<Action, string> = { promote: 'paid', repeat: 'pending', graduate: 'sent', leave: 'overdue' };

function PromotionApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [label, setLabel] = useState(() => { const y = new Date().getFullYear(); return `${y} to ${y + 1}`; });
  // class id -> next class id, 'graduate', or '' (leave as it is)
  const [map, setMap] = useState<Record<string, string>>({});
  const [exceptions, setExceptions] = useState<Record<string, Exception>>({});
  const [preview, setPreview] = useState<Preview | null>(null);
  const [audit, setAudit] = useState<{ run: Run; rows: any[] } | null>(null);
  const { busy, run } = useSubmit();

  const load = () => rpc<Data>('learning', 'school_promotions').then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const plan = (ex = exceptions) => ({
    label,
    classes: Object.entries(map).filter(([, to]) => to).map(([from, to]) => (to === 'graduate' ? { from, graduate: true } : { from, to })),
    exceptions: Object.values(ex),
  });

  const showPreview = (ex = exceptions) => run(async () => {
    try { setPreview(await rpc<Preview>('learning', 'school_promotion_preview', { p_plan: plan(ex) })); }
    catch (err: any) { toast.error('Could not build the preview', { detail: err.message }); }
  });

  const setException = (r: PreviewRow, action: Action, to?: string) => {
    const key = `${r.contact_id}:${r.from_class_id}`;
    const next = { ...exceptions, [key]: { contact_id: r.contact_id, from: r.from_class_id, action, ...(to ? { to } : {}) } };
    setExceptions(next);
    showPreview(next);
  };

  const apply = () => run(async () => {
    if (!preview) return;
    const c = preview.counts;
    if (!(await confirmDialog(`Confirm the end of year: ${c.promote} move up, ${c.repeat} repeat, ${c.graduate} graduate, ${c.leave} leave. Students change class now. You can undo this run afterwards.`))) return;
    try {
      const r = await rpc<{ promoted: number; repeated: number; graduated: number; left: number }>('learning', 'school_promotion_apply', { p_plan: plan(), p_confirm: true });
      toast.success('End of year done', { detail: `${r.promoted} moved up, ${r.repeated} repeating, ${r.graduated} graduated, ${r.left} left.` });
      setPreview(null); setExceptions({}); setMap({});
      await load();
    } catch (err: any) { toast.error('Could not finish the end of year', { detail: err.message }); }
  });

  const undo = (r: Run) => run(async () => {
    if (!(await confirmDialog('Undo this run? Students go back to the classes they were in before it, and its graduates and leavers are taken off the list.'))) return;
    try { const x = await rpc<{ restored: number }>('learning', 'school_promotion_undo', { p_run: r.id }); toast.success('Run undone', { detail: `${x.restored} class places restored.` }); await load(); }
    catch (err: any) { toast.error('Could not undo', { detail: err.message }); }
  });

  const openAudit = (r: Run) => rpc<any[]>('learning', 'school_promotion_run', { p_run: r.id }).then((rows) => setAudit({ run: r, rows })).catch((err) => toast.error('Could not open the run', { detail: err.message }));

  const active = (data?.classes || []).filter((c) => c.is_active);
  const latestOpen = data?.runs.find((r) => !r.undone_at);
  const mapped = Object.values(map).filter(Boolean).length;

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div>
          <h1>End of year</h1>
          <p className="muted">Move each class up to its next class, graduate the final year, and mark anyone repeating or leaving. Check the preview, then confirm.</p>
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!data ? (error ? null : <SkeletonTable rows={6} columns={3} />) : (
        <>
          {!data.can_admin && <p className="notice">Only owners and admins can run the end of year. You can see past runs below.</p>}
          {data.can_admin && (
            <section className="card stack">
              <h2>1. Where each class goes</h2>
              <p className="muted small">Pick the next class for each class. Year 1 to Year 2 and Year 2 to Year 3 can run together: everyone moves at the same time. Leave a class blank to keep it as it is.</p>
              <label>Name for this run<input maxLength={120} value={label} onChange={(e) => setLabel(e.target.value)} /></label>
              {active.length === 0 ? <p className="muted">No active classes.</p> : (
                <div className="table-wrap">
                  <table>
                    <thead><tr><th>Class</th><th className="num">Students</th><th>Goes to</th></tr></thead>
                    <tbody>{active.map((c) => (
                      <tr key={c.id}>
                        <td><strong>{c.name}</strong>{c.year_label && <div className="muted small">{c.year_label}</div>}</td>
                        <td className="num">{c.students}</td>
                        <td>
                          <select aria-label={`Next class for ${c.name}`} value={map[c.id] || ''} onChange={(e) => { setMap({ ...map, [c.id]: e.target.value }); setPreview(null); }}>
                            <option value="">Keep as it is</option>
                            <option value="graduate">Graduate (final year)</option>
                            {data.classes.filter((t) => t.id !== c.id).map((t) => <option key={t.id} value={t.id}>{t.name}{t.is_active ? '' : ' (inactive)'}</option>)}
                          </select>
                        </td>
                      </tr>
                    ))}</tbody>
                  </table>
                </div>
              )}
              <div className="actions"><button className="primary" disabled={busy || !mapped} onClick={() => showPreview()}>Preview</button></div>
            </section>
          )}

          {preview && (
            <section className="card stack">
              <h2>2. Check the preview</h2>
              <p role="status" aria-live="polite">
                <strong>{preview.counts.promote}</strong> move up, <strong>{preview.counts.repeat}</strong> repeat, <strong>{preview.counts.graduate}</strong> graduate, <strong>{preview.counts.leave}</strong> leave.
              </p>
              {preview.targets.some((t) => t.staying > 0) && (
                <p className="notice">{preview.targets.filter((t) => t.staying > 0).map((t) => `${t.class} already has ${t.staying} students staying; ${t.joining} join them`).join('. ')}.</p>
              )}
              {preview.missing_class > 0 && <p className="notice">{preview.missing_class} students have no next class. Choose one, or mark them as repeating, graduating or leaving.</p>}
              <p className="muted small">Change a student&rsquo;s choice to make an exception. Nothing changes until you confirm.</p>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Student</th><th className={st.wide}>Now in</th><th>Choice</th><th>Goes to</th></tr></thead>
                  <tbody>{preview.rows.map((r) => (
                    <tr key={`${r.contact_id}-${r.from_class_id}`}>
                      <td><strong>{r.name}</strong>{r.roll_no && <span className="muted small"> ({r.roll_no})</span>}</td>
                      <td className={st.wide}>{r.from_class}</td>
                      <td>
                        <select aria-label={`Choice for ${r.name}`} value={r.action} disabled={busy}
                          onChange={(e) => setException(r, e.target.value as Action, e.target.value === 'promote' ? (r.to_class_id || (map[r.from_class_id] !== 'graduate' ? map[r.from_class_id] : undefined)) : undefined)}>
                          {(Object.keys(ACTIONS) as Action[]).map((a) => <option key={a} value={a}>{ACTIONS[a]}</option>)}
                        </select>
                      </td>
                      <td>
                        {r.action === 'promote' ? (
                          <select aria-label={`Next class for ${r.name}`} value={r.to_class_id || ''} disabled={busy} onChange={(e) => setException(r, 'promote', e.target.value)}>
                            <option value="">Choose</option>
                            {data.classes.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
                          </select>
                        ) : <span className={`badge ${BADGE[r.action]}`}>{r.action === 'repeat' ? `Stays in ${r.from_class}` : ACTIONS[r.action]}</span>}
                      </td>
                    </tr>
                  ))}</tbody>
                </table>
              </div>
              <div className="actions">
                <button onClick={() => { setPreview(null); setExceptions({}); }}>Start again</button>
                <button className="primary" disabled={busy || preview.rows.length === 0 || preview.missing_class > 0} onClick={apply}>{busy ? 'Working…' : 'Confirm end of year'}</button>
              </div>
            </section>
          )}

          <section className="card stack">
            <h2>Past runs</h2>
            {data.runs.length === 0 ? <p className="muted">No runs yet.</p> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Run</th><th className="num">Moved up</th><th className="num">Repeating</th><th className="num">Graduated</th><th className="num">Left</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>{data.runs.map((r) => (
                    <tr key={r.id}>
                      <td><strong>{r.label || 'End of year'}</strong><div className="muted small">{formatDate(r.created_at)}{r.by ? ` by ${r.by}` : ''}</div>
                        {r.undone_at && <span className="badge pending">Undone {formatDate(r.undone_at)}{r.undone_by ? ` by ${r.undone_by}` : ''}</span>}</td>
                      <td className="num">{r.promoted}</td><td className="num">{r.repeated}</td><td className="num">{r.graduated}</td><td className="num">{r.left}</td>
                      <td><div className="row-actions">
                        <button className="ghost" onClick={() => openAudit(r)}>Who moved</button>
                        {data.can_admin && latestOpen?.id === r.id && <button className="ghost" disabled={busy} onClick={() => undo(r)}>Undo</button>}
                      </div></td>
                    </tr>
                  ))}</tbody>
                </table>
              </div>
            )}
          </section>

          {data.leavers.length > 0 && (
            <section className="card stack">
              <h2>Graduates and leavers</h2>
              <p className="muted small">Their attendance, marks and report cards are kept.</p>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Student</th><th>Reason</th><th className={st.wide}>Last class</th><th>Date</th></tr></thead>
                  <tbody>{data.leavers.map((l) => (
                    <tr key={l.contact_id}><td>{l.name}</td><td>{l.reason === 'graduated' ? 'Graduated' : 'Left'}</td><td className={st.wide}>{l.last_class || ''}</td><td>{formatDate(l.left_on)}</td></tr>
                  ))}</tbody>
                </table>
              </div>
            </section>
          )}
        </>
      )}

      {audit && (
        <Modal title={`Who moved: ${audit.run.label || 'End of year'}`} onClose={() => setAudit(null)}>
          <div className="stack">
            <div className="table-wrap"><table>
              <thead><tr><th>Student</th><th>From</th><th>Change</th></tr></thead>
              <tbody>{audit.rows.map((m) => (
                <tr key={`${m.contact_id}-${m.from_class}`}><td>{m.name}</td><td>{m.from_class}</td>
                  <td>{m.action === 'promote' ? `To ${m.to_class}` : ACTIONS[m.action as Action]}</td></tr>
              ))}</tbody>
            </table></div>
            <div className="actions"><button onClick={() => setAudit(null)}>Close</button></div>
          </div>
        </Modal>
      )}
    </div>
  );
}

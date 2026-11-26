import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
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

// Student health records: allergies, conditions, medication, emergency information and nurse visits.
// Private: only the school nurse and admins can open this page. Parents see their own child's record on the parent link.
export default function Health() {
  return <AppShell><HealthApp /></AppShell>;
}

type Row = { contact_id: string; name: string; classes: string[]; allergies: string | null; allergy_severity: string | null; conditions: string | null;
  has_record: boolean; medications: number; visits_30: number };
type Overview = { can_admin: boolean; students: Row[];
  recent_visits: { id: string; contact_id: string; name: string; visited_at: string; reason: string; outcome: string; parent_informed: boolean }[];
  nurses: { user_id: string; name: string }[]; members: { user_id: string; name: string; role: string }[] };
type HealthRecord = { allergies: string | null; allergy_severity: string | null; conditions: string | null; dietary: string | null; blood_group: string | null;
  doctor: string | null; emergency_contact: string | null; emergency_phone: string | null; emergency_plan: string | null; updated_at: string; updated_by: string | null };
type Med = { id: string; name: string; dose: string; schedule: string | null; instructions: string | null; kept_at: string | null; starts_on: string | null; ends_on: string | null };
type Visit = { id: string; visited_at: string; reason: string; treatment: string | null; medication_given: string | null; outcome: string; parent_informed: boolean; seen_by: string | null };
type Detail = { contact_id: string; name: string; record: HealthRecord | null; medications: Med[]; visits: Visit[] };

const OUTCOMES: Record<string, string> = { back_to_class: 'Back to class', rested: 'Rested, then back', sent_home: 'Sent home', hospital: 'Hospital', other: 'Other' };
const RECORD_FIELDS = ['allergies', 'allergy_severity', 'conditions', 'dietary', 'blood_group', 'doctor', 'emergency_contact', 'emergency_phone', 'emergency_plan'] as const;
const nowLocal = () => { const d = new Date(); d.setMinutes(d.getMinutes() - d.getTimezoneOffset()); return d.toISOString().slice(0, 16); };
const timeText = (v: string) => new Date(v).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });

function HealthApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [onlyFlags, setOnlyFlags] = useState(false);
  const [open, setOpen] = useState<Detail | null>(null);
  const [record, setRecord] = useState<Record<string, string>>({});
  const [med, setMed] = useState<Record<string, string> | null>(null);
  const [visit, setVisit] = useState<Record<string, any> | null>(null);
  const [nurse, setNurse] = useState('');
  const { busy, run } = useSubmit();

  const load = () => rpc<Overview>('learning', 'school_health_overview').then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const openStudent = async (contactId: string) => {
    try {
      const d = await rpc<Detail>('learning', 'school_health_get', { p_contact: contactId });
      setOpen(d);
      setRecord(Object.fromEntries(RECORD_FIELDS.map((k) => [k, (d.record?.[k] as string | null) || ''])));
    } catch (err: any) { toast.error('Could not open the record', { detail: err.message }); }
  };
  const refresh = async () => { if (open) await openStudent(open.contact_id); await load(); };

  const act = (task: () => Promise<unknown>, done: string, fail: string, after?: () => void) => run(async () => {
    try { await task(); toast.success(done); after?.(); await refresh(); } catch (err: any) { toast.error(fail, { detail: err.message }); }
  });

  const saveRecord = (event: FormEvent) => {
    event.preventDefault();
    act(() => rpc('learning', 'school_health_save', { p_contact: open!.contact_id, p_data: record }), 'Health record saved', 'Could not save the record');
  };
  const saveMed = (event: FormEvent) => {
    event.preventDefault();
    act(() => rpc('learning', 'school_medication_save', { p_data: { ...med, contact_id: open!.contact_id } }), 'Medication saved', 'Could not save the medication', () => setMed(null));
  };
  const saveVisit = (event: FormEvent) => {
    event.preventDefault();
    const at = visit?.visited_at ? new Date(visit.visited_at).toISOString() : null;
    act(() => rpc('learning', 'school_nurse_visit_save', { p_data: { ...visit, visited_at: at, contact_id: visit?.contact_id || open!.contact_id } }),
      'Visit recorded', 'Could not save the visit', () => setVisit(null));
  };
  const removeAll = async () => {
    if (!open || !(await confirmDialog(`Delete ${open.name}'s whole health record, medication and visits? This cannot be undone.`))) return;
    act(() => rpc('learning', 'school_health_delete', { p_contact: open.contact_id }), 'Health record deleted', 'Could not delete', () => setOpen(null));
  };

  const rows = (data?.students || []).filter((s) => (!onlyFlags || s.allergies || s.conditions || s.medications > 0)
    && `${s.name} ${s.classes.join(' ')}`.toLowerCase().includes(q.trim().toLowerCase()));
  const flagged = (data?.students || []).filter((s) => s.allergies);

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div>
          <h1>Health</h1>
          <p className="muted">Allergies, conditions, medication and nurse visits. Private: only the school nurse and admins can see this page. Teachers see only &ldquo;has allergy: see nurse&rdquo; on the class list.</p>
        </div>
      </div>
      {error && <ErrorNotice title="Health records are private" message={error} />}

      {data && (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Students with an allergy</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{flagged.length}</strong><span className="muted small">{flagged.filter((s) => s.allergy_severity === 'severe').length} severe</span></div>
            <div className="card"><span className="muted small">On medication</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{data.students.filter((s) => s.medications > 0).length}</strong></div>
            <div className="card"><span className="muted small">Nurse visits, last 14 days</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{data.recent_visits.length}</strong></div>
          </div>

          <div className="card stack">
            <div className="form-grid">
              <label>Find a student<input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Name or class" /></label>
              <label className="check"><input type="checkbox" checked={onlyFlags} onChange={(e) => setOnlyFlags(e.target.checked)} /> Only students with allergies, conditions or medication</label>
            </div>
            {data.students.length === 0 ? <EmptyState icon="contact" title="No students yet" line="Students in your classes show here." compact /> : rows.length === 0 ? <p className="muted">No students match.</p> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Student</th><th className={st.wide}>Class</th><th>Allergies</th><th className={st.wide}>Conditions</th><th className="num">Medication</th><th className={`num ${st.wide}`}>Visits (30 days)</th><th><span className="sr-only">Open</span></th></tr></thead>
                  <tbody>{rows.map((s) => (
                    <tr key={s.contact_id}>
                      <td><strong>{s.name}</strong></td>
                      <td className={`small ${st.wide}`}>{s.classes.join(', ')}</td>
                      <td>{s.allergies ? <><span className={`badge ${s.allergy_severity === 'severe' ? 'overdue' : 'pending'}`}>{s.allergy_severity || 'Allergy'}</span> <span className="small">{s.allergies}</span></> : <span className="muted">None recorded</span>}</td>
                      <td className={`small ${st.wide}`}>{s.conditions || ''}</td>
                      <td className="num">{s.medications || ''}</td>
                      <td className={`num ${st.wide}`}>{s.visits_30 || ''}</td>
                      <td><button className="ghost" aria-label={`Open the health record for ${s.name}`} onClick={() => openStudent(s.contact_id)}>Open</button></td>
                    </tr>
                  ))}</tbody>
                </table>
              </div>
            )}
          </div>

          <section className="card stack">
            <h2>Recent nurse visits</h2>
            {data.recent_visits.length === 0 ? <p className="muted">No visits in the last 14 days.</p> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>When</th><th>Student</th><th>Reason</th><th>Outcome</th><th className={st.wide}>Parent told</th></tr></thead>
                  <tbody>{data.recent_visits.map((v) => (
                    <tr key={v.id}><td className="small">{timeText(v.visited_at)}</td><td><button className="ghost" onClick={() => openStudent(v.contact_id)}>{v.name}</button></td>
                      <td className="small">{v.reason}</td><td>{OUTCOMES[v.outcome] || v.outcome}</td><td className={st.wide}>{v.parent_informed ? 'Yes' : 'No'}</td></tr>
                  ))}</tbody>
                </table>
              </div>
            )}
          </section>

          {data.can_admin && (
            <section className="card stack">
              <h2>School nurses</h2>
              <p className="muted small">Owners and admins can always see health records. Add the members who work as school nurse; nobody else can open them.</p>
              {data.nurses.length > 0 && (
                <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
                  {data.nurses.map((n) => (
                    <li key={n.user_id} className="actions"><span>{n.name}</span>
                      <button className="ghost" disabled={busy} onClick={() => act(() => rpc('learning', 'school_nurse_set', { p_user: n.user_id, p_on: false }), 'Nurse access removed', 'Could not change access')}>Remove</button></li>
                  ))}
                </ul>
              )}
              <form className="form-grid" onSubmit={(e) => { e.preventDefault(); if (nurse) act(() => rpc('learning', 'school_nurse_set', { p_user: nurse, p_on: true }), 'Nurse added', 'Could not add', () => setNurse('')); }}>
                <label>Member
                  <select value={nurse} onChange={(e) => setNurse(e.target.value)}>
                    <option value="">Choose</option>
                    {data.members.filter((m) => !data.nurses.some((n) => n.user_id === m.user_id)).map((m) => <option key={m.user_id} value={m.user_id}>{m.name}</option>)}
                  </select>
                </label>
                <div className="actions"><button disabled={busy || !nurse}>Add as nurse</button></div>
              </form>
            </section>
          )}
        </>
      )}
      {!data && !error && <SkeletonTable rows={6} columns={5} />}

      {open && (
        <Modal title={`Health record: ${open.name}`} onClose={() => { setOpen(null); setMed(null); setVisit(null); }}>
          <div className="stack">
            <form className="stack" onSubmit={saveRecord}>
              <div className="form-grid">
                <label>Allergies<input maxLength={2000} value={record.allergies} onChange={(e) => setRecord({ ...record, allergies: e.target.value })} placeholder="Peanuts, penicillin" /></label>
                <label>How serious
                  <select value={record.allergy_severity} disabled={!record.allergies} onChange={(e) => setRecord({ ...record, allergy_severity: e.target.value })}>
                    <option value="">Not set</option><option value="mild">Mild</option><option value="moderate">Moderate</option><option value="severe">Severe</option>
                  </select>
                </label>
                <label>Conditions<input maxLength={2000} value={record.conditions} onChange={(e) => setRecord({ ...record, conditions: e.target.value })} placeholder="Asthma" /></label>
                <label>Diet<input maxLength={1000} value={record.dietary} onChange={(e) => setRecord({ ...record, dietary: e.target.value })} placeholder="No dairy" /></label>
                <label>Blood group<input maxLength={10} value={record.blood_group} onChange={(e) => setRecord({ ...record, blood_group: e.target.value })} /></label>
                <label>Doctor<input maxLength={300} value={record.doctor} onChange={(e) => setRecord({ ...record, doctor: e.target.value })} /></label>
                <label>Emergency contact<input maxLength={300} value={record.emergency_contact} onChange={(e) => setRecord({ ...record, emergency_contact: e.target.value })} /></label>
                <label>Emergency phone<input type="tel" maxLength={40} value={record.emergency_phone} onChange={(e) => setRecord({ ...record, emergency_phone: e.target.value })} /></label>
              </div>
              <label>In an emergency<textarea rows={2} maxLength={2000} value={record.emergency_plan} onChange={(e) => setRecord({ ...record, emergency_plan: e.target.value })} placeholder="EpiPen in the office. Call an ambulance, then the parents." /></label>
              {open.record && <p className="muted small">Last changed {formatDate(open.record.updated_at)}{open.record.updated_by ? ` by ${open.record.updated_by}` : ''}.</p>}
              <div className="actions">
                {(open.record || open.medications.length > 0 || open.visits.length > 0) && <button type="button" className="danger" disabled={busy} onClick={removeAll}>Delete record</button>}
                <button className="primary" disabled={busy}>Save</button>
              </div>
            </form>

            <h3>Medication</h3>
            {open.medications.length === 0 ? <p className="muted">None recorded.</p> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Medicine</th><th>Dose</th><th>When</th><th className={st.wide}>Kept</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>{open.medications.map((m) => (
                  <tr key={m.id}><td><strong>{m.name}</strong>{m.instructions && <div className="muted small">{m.instructions}</div>}{m.ends_on && <div className="muted small">Until {formatDate(m.ends_on)}</div>}</td>
                    <td>{m.dose}</td><td>{m.schedule || ''}</td><td className={st.wide}>{m.kept_at || ''}</td>
                    <td><div className="row-actions">
                      <button className="ghost" onClick={() => setMed(Object.fromEntries(Object.entries(m).map(([k, v]) => [k, v ?? ''])) as Record<string, string>)}>Edit</button>
                      <button className="ghost" disabled={busy} onClick={async () => { if ((await confirmDialog(`Remove ${m.name}?`))) act(() => rpc('learning', 'school_medication_delete', { p_id: m.id }), 'Medication removed', 'Could not remove'); }}>Remove</button>
                    </div></td></tr>
                ))}</tbody>
              </table></div>
            )}
            {med ? (
              <form className="stack" onSubmit={saveMed}>
                <div className="form-grid">
                  <label>Medicine<input required maxLength={200} value={med.name || ''} onChange={(e) => setMed({ ...med, name: e.target.value })} /></label>
                  <label>Dose<input required maxLength={200} value={med.dose || ''} onChange={(e) => setMed({ ...med, dose: e.target.value })} placeholder="5 ml" /></label>
                  <label>When<input maxLength={200} value={med.schedule || ''} onChange={(e) => setMed({ ...med, schedule: e.target.value })} placeholder="12:30 daily, or when needed" /></label>
                  <label>Kept<input maxLength={200} value={med.kept_at || ''} onChange={(e) => setMed({ ...med, kept_at: e.target.value })} placeholder="Nurse office, locked cabinet" /></label>
                  <label>From<input type="date" value={med.starts_on || ''} onChange={(e) => setMed({ ...med, starts_on: e.target.value })} /></label>
                  <label>Until<input type="date" value={med.ends_on || ''} min={med.starts_on || undefined} onChange={(e) => setMed({ ...med, ends_on: e.target.value })} /></label>
                </div>
                <label>Instructions<input maxLength={1000} value={med.instructions || ''} onChange={(e) => setMed({ ...med, instructions: e.target.value })} /></label>
                <div className="actions"><button type="button" onClick={() => setMed(null)}>Cancel</button><button className="primary" disabled={busy}>Save medication</button></div>
              </form>
            ) : <div className="actions"><button onClick={() => setMed({})}>Add medication</button></div>}

            <h3>Nurse visits</h3>
            {open.visits.length === 0 ? <p className="muted">No visits yet.</p> : (
              <div className="table-wrap"><table>
                <thead><tr><th>When</th><th>Reason</th><th className={st.wide}>Treatment</th><th>Outcome</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>{open.visits.map((v) => (
                  <tr key={v.id}><td className="small">{timeText(v.visited_at)}{v.seen_by && <div className="muted">{v.seen_by}</div>}</td><td className="small">{v.reason}</td>
                    <td className={`small ${st.wide}`}>{v.treatment || ''}{v.medication_given && <div className="muted">Given: {v.medication_given}</div>}</td>
                    <td>{OUTCOMES[v.outcome] || v.outcome}{v.parent_informed && <div className="muted small">Parent told</div>}</td>
                    <td><button className="ghost" disabled={busy} onClick={async () => { if ((await confirmDialog('Delete this visit?'))) act(() => rpc('learning', 'school_nurse_visit_delete', { p_id: v.id }), 'Visit deleted', 'Could not delete'); }}>Delete</button></td></tr>
                ))}</tbody>
              </table></div>
            )}
            {visit ? (
              <form className="stack" onSubmit={saveVisit}>
                <div className="form-grid">
                  <label>When<input type="datetime-local" required value={visit.visited_at} max={nowLocal()} onChange={(e) => setVisit({ ...visit, visited_at: e.target.value })} /></label>
                  <label>Outcome
                    <select value={visit.outcome} onChange={(e) => setVisit({ ...visit, outcome: e.target.value })}>
                      {Object.entries(OUTCOMES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                    </select>
                  </label>
                </div>
                <label>Reason<input required maxLength={1000} value={visit.reason || ''} onChange={(e) => setVisit({ ...visit, reason: e.target.value })} placeholder="Headache after PE" /></label>
                <label>Treatment<input maxLength={2000} value={visit.treatment || ''} onChange={(e) => setVisit({ ...visit, treatment: e.target.value })} /></label>
                <label>Medication given<input maxLength={500} value={visit.medication_given || ''} onChange={(e) => setVisit({ ...visit, medication_given: e.target.value })} placeholder="Paracetamol 250 mg at 11:15" /></label>
                <label className="check"><input type="checkbox" checked={!!visit.parent_informed} onChange={(e) => setVisit({ ...visit, parent_informed: e.target.checked })} /> Parent told</label>
                <div className="actions"><button type="button" onClick={() => setVisit(null)}>Cancel</button><button className="primary" disabled={busy}>Save visit</button></div>
              </form>
            ) : <div className="actions"><button onClick={() => setVisit({ visited_at: nowLocal(), outcome: 'back_to_class', parent_informed: false })}>Record a visit</button></div>}
          </div>
        </Modal>
      )}
    </div>
  );
}

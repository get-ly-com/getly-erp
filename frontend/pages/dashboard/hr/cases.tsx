import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { ListFilter, Pill, Stat, confirmDelete, day, hasText, openRow, when } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// Grievance and disciplinary cases, run as a fair process (as in the ACAS code): an investigator and a different
// hearing manager, written invitations with reasonable notice, a companion at the hearing, a written outcome and
// a right of appeal. Only HR and the people on the case see it; an employee sees their own grievances, simply.
export default function Cases() {
  return <AppShell><CasesApp /></AppShell>;
}

type Role = 'admin' | 'panel' | 'staff';
type Person = { id: string; name: string; job_title: string | null; employee_number: number; has_login: boolean; is_me: boolean; active: boolean };
type Case = {
  id: string; number: number; case_type: string; employee_id: string; employee: string; job_title?: string | null;
  allegation: string; category: string | null; raised_on: string; self_raised: boolean;
  investigator_id?: string | null; investigator?: string | null; hearing_manager_id?: string | null; hearing_manager?: string | null;
  suspended?: boolean; suspended_from?: string | null; suspended_to?: string | null; hearing_on: string | null;
  outcome: string | null; outcome_on: string | null; outcome_summary: string | null; warning_expires_on?: string | null;
  appeal_deadline: string | null; appeal_of: string | null; appeal_of_number: number | null;
  status: 'open' | 'closed'; closed_on: string | null; stage: string | null; appealed: boolean; my_role: 'admin' | 'panel' | 'self';
};
type Stage = {
  id: string; stage: string; stage_on: string; hearing_on: string | null; companion_attended: boolean | null; companion_name: string | null;
  short_notice_agreed: boolean | null; notes: string | null; by: string | null; created_at: string;
};
type Detail = Case & {
  stages: Stage[];
  notes: { id: string; body: string; by: string | null; mine: boolean; created_at: string }[];
  can: { edit: boolean; delete: boolean; stage: boolean; note: boolean; outcome: boolean; appeal: boolean };
};
type Overview = { role: Role; me: string | null; today: string; min_notice_days: number; cases: Case[]; people: Person[] };
type Saved = { id: string; number?: number; warnings: string[] };

const TYPE: Record<string, string> = {
  grievance: 'Grievance', disciplinary: 'Disciplinary', capability: 'Capability', absence: 'Absence', appeal: 'Appeal'
};
const STAGE: Record<string, string> = {
  raised: 'Raised', investigation: 'Investigation', invitation: 'Invitation sent', hearing: 'Hearing', outcome: 'Outcome', appeal: 'Appeal'
};
const OUTCOME: Record<string, string> = {
  no_action: 'No action', informal_warning: 'Informal warning', first_written: 'First written warning', final_written: 'Final written warning',
  dismissal: 'Dismissal', upheld: 'Upheld', partly_upheld: 'Partly upheld', not_upheld: 'Not upheld'
};
const DISCIPLINE_OUTCOMES = ['no_action', 'informal_warning', 'first_written', 'final_written', 'dismissal'];
const GRIEVANCE_OUTCOMES = ['upheld', 'partly_upheld', 'not_upheld'];
const outcomesFor = (type: string) => type === 'grievance' ? GRIEVANCE_OUTCOMES : type === 'appeal' ? [...GRIEVANCE_OUTCOMES, ...DISCIPLINE_OUTCOMES] : DISCIPLINE_OUTCOMES;
const CATEGORIES = ['Misconduct', 'Gross misconduct', 'Lateness or attendance', 'Performance', 'Bullying or harassment', 'Discrimination',
  'Pay and benefits', 'Working conditions', 'Workload', 'Health and safety', 'Management', 'Other'];

type View = 'open' | 'hearings' | 'appeals' | 'warnings' | 'closed' | 'all';
const TITLE = 'Cases';
const LINE = 'Grievances, disciplinary, capability and absence cases, run fairly from start to appeal. Only HR and the people on a case can see it.';

const iso = (d: Date) => new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
const addDays = (v: string, n: number) => { const d = new Date(`${v}T00:00:00`); d.setDate(d.getDate() + n); return iso(d); };
const addMonths = (v: string, n: number) => { const d = new Date(`${v}T00:00:00`); d.setMonth(d.getMonth() + n); return iso(d); };
const addWorkingDays = (v: string, n: number) => {
  const d = new Date(`${v}T00:00:00`);
  let left = n;
  while (left > 0) { d.setDate(d.getDate() + 1); if (d.getDay() !== 0 && d.getDay() !== 6) left -= 1; }
  return iso(d);
};

const hearingSoon = (c: Case, today: string) => c.status === 'open' && !!c.hearing_on && c.hearing_on >= today && c.hearing_on <= addDays(today, 14);
const appealDue = (c: Case, today: string) => !!c.outcome && !!c.appeal_deadline && c.appeal_deadline >= today && !c.appealed;
const liveWarning = (c: Case, today: string) => (c.outcome === 'first_written' || c.outcome === 'final_written') && !!c.warning_expires_on && c.warning_expires_on >= today;

const showWarnings = (title: string, warnings: string[] | undefined, detail?: string) => {
  if (warnings && warnings.length) toast.info(title, { detail: warnings.join(' ') });
  else toast.success(title, detail ? { detail } : undefined);
};

function Page({ actions, children }: { actions?: ReactNode; children: ReactNode }) {
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>{TITLE}</h1>
          <p className="muted">{LINE}</p>
        </div>
        {actions && <div className={g.actions}>{actions}</div>}
      </div>
      {children}
    </div>
  );
}

function CasesApp() {
  const router = useRouter();
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [openId, setOpenId] = useState<string | null>(null);
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('open');
  const [type, setType] = useState('');
  const [editing, setEditing] = useState<Case | 'new' | null>(null);
  const [raising, setRaising] = useState<{ appealOf?: Case } | null>(null);
  const [version, setVersion] = useState(0);

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('hr', 'cases_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    if (typeof router.query.id === 'string') setOpenId(router.query.id);
  }, [router.query.id]);
  const reload = () => { load(); setVersion((v) => v + 1); };

  if (!data) {
    return (
      <Page>
        {error
          ? <ErrorNotice title="Cases didn’t load" message={error} onRetry={load} />
          : <div className="stack" role="status" aria-label="Loading cases"><SkeletonStats count={4} /><SkeletonTable rows={5} columns={6} /></div>}
      </Page>
    );
  }

  const { role, today } = data;
  const canRaise = !!data.me;
  const raiseButton = canRaise ? <button className={role === 'admin' ? '' : 'primary always'} onClick={() => setRaising({})}>Raise a grievance</button> : null;
  const open = data.cases.find((c) => c.id === openId) || null;
  const closeDrawer = () => { setOpenId(null); if (router.query.id) router.replace('/dashboard/hr/cases', undefined, { shallow: true }); };
  const drawer = (
    <Drawer open={!!open} width={680} onClose={closeDrawer}
      title={open ? `${TYPE[open.case_type]} case ${open.number}` : ''}
      subtitle={open ? (open.my_role === 'self' ? `Raised ${day(open.raised_on)}` : `${open.employee}${open.job_title ? `, ${open.job_title}` : ''}`) : ''}
      footer={open && open.my_role === 'admin' ? <button onClick={() => setEditing(open)}>Edit case</button> : undefined}>
      {open && <CaseDetail key={`${open.id}-${version}`} item={open} today={today} onChanged={reload} onAppeal={(c) => setRaising({ appealOf: c })} />}
    </Drawer>
  );
  const raiseModal = raising && (
    <GrievanceForm appealOf={raising.appealOf} onClose={() => setRaising(null)}
      onSaved={(id) => { setRaising(null); reload(); setOpenId(id); }} />
  );

  // An employee with no HR role sees only their own grievances, in a simple list
  if (role === 'staff') {
    return (
      <Page actions={raiseButton}>
        {!canRaise && <p className="muted">You need an employee record in HR to raise a grievance. Ask HR to add you.</p>}
        <div className="card table-wrap">
          <h2 style={{ marginTop: 0 }}>Your grievances</h2>
          {data.cases.length === 0 ? (
            <EmptyState icon="hr" title="No grievances" line="If something at work is wrong and talking it through has not helped, you can raise a grievance. HR will look into it in confidence."
              action={canRaise ? { label: 'Raise a grievance', onClick: () => setRaising({}) } : undefined} />
          ) : (
            <table>
              <thead><tr><th>Case</th><th>About</th><th>Raised</th><th>Where it is</th><th>Outcome</th></tr></thead>
              <tbody>
                {data.cases.map((c) => (
                  <tr key={c.id} {...openRow(() => setOpenId(c.id))}>
                    <td><strong>{c.number}</strong><div className="muted small">{TYPE[c.case_type]}</div></td>
                    <td className="wrap">{c.category && <div className="muted small">{c.category}</div>}{c.allegation.slice(0, 120)}{c.allegation.length > 120 ? '…' : ''}</td>
                    <td>{day(c.raised_on)}</td>
                    <td>{c.status === 'closed' ? <Pill tone="muted">Closed</Pill> : <Pill tone="info">{STAGE[c.stage || 'raised']}</Pill>}</td>
                    <td>{c.outcome ? OUTCOME[c.outcome] : <span className="muted">Not yet</span>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
          <p className="muted small">Only HR and the people handling your grievance see it. You can bring a colleague or a trade union representative to any meeting about it.</p>
        </div>
        {drawer}
        {raiseModal}
      </Page>
    );
  }

  const openCases = data.cases.filter((c) => c.status === 'open');
  const hearings = data.cases.filter((c) => hearingSoon(c, today));
  const appeals = data.cases.filter((c) => appealDue(c, today));
  const warnings = data.cases.filter((c) => liveWarning(c, today));
  const inView = (c: Case, v: View) => v === 'all' || (v === 'open' ? c.status === 'open' : v === 'closed' ? c.status === 'closed'
    : v === 'hearings' ? hearingSoon(c, today) : v === 'appeals' ? appealDue(c, today) : liveWarning(c, today));
  const matching = data.cases.filter((c) => (!type || c.case_type === type)
    && hasText(q, c.number, c.employee, c.category, c.allegation, c.investigator, c.hearing_manager, TYPE[c.case_type]));
  const shown = matching.filter((c) => inView(c, view));
  const count = (v: View) => matching.filter((c) => inView(c, v)).length;

  return (
    <Page actions={<>{raiseButton}{role === 'admin' && <button className="primary" onClick={() => setEditing('new')}>New case</button>}</>}>
      <div className="stats">
        <Stat label="Open cases" value={openCases.length} note={`${openCases.filter((c) => c.case_type === 'grievance').length} grievances, ${openCases.filter((c) => c.suspended).length} with a suspension`} />
        <Stat label="Hearings in 14 days" value={hearings.length} tone={hearings.length ? 'warn' : undefined} note={hearings[0] ? `Next ${day(hearings.map((c) => c.hearing_on!).sort()[0])}` : 'None booked'} />
        <Stat label="Appeals due" value={appeals.length} tone={appeals.length ? 'warn' : undefined} note="Outcome given, appeal window still open" />
        <Stat label="Live warnings" value={warnings.length} note="Written warnings not yet expired" />
      </div>

      <div className="card table-wrap">
        {data.cases.length === 0 ? (
          <EmptyState icon="hr" title={role === 'admin' ? 'No cases yet' : 'No cases for you'}
            line={role === 'admin' ? 'Open a case when a grievance is raised or a conduct, capability or absence issue needs a formal process.' : 'Cases where you are the investigator or hearing manager show up here.'}
            action={role === 'admin' ? { label: 'New case', onClick: () => setEditing('new') } : undefined} />
        ) : (
          <>
            <div style={{ display: 'flex', flexWrap: 'wrap', gap: 'var(--s-3)', alignItems: 'center' }}>
              <div style={{ flex: '1 1 320px', minWidth: 0 }}>
                <ListFilter<View> q={q} onQ={setQ} placeholder="Search cases" value={view} onChange={setView} shown={shown.length} noun="cases"
                  options={[{ value: 'open', label: `Open (${count('open')})` }, { value: 'hearings', label: `Hearings (${count('hearings')})` },
                    { value: 'appeals', label: `Appeals due (${count('appeals')})` }, { value: 'warnings', label: `Live warnings (${count('warnings')})` },
                    { value: 'closed', label: `Closed (${count('closed')})` }, { value: 'all', label: `All (${count('all')})` }]} />
              </div>
              <select aria-label="Case type" value={type} onChange={(e) => setType(e.target.value)}>
                <option value="">All types</option>
                {Object.entries(TYPE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </div>
            {shown.length === 0 ? (
              <EmptyState compact icon="hr" title="No cases match" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); setType(''); } }} />
            ) : (
              <table>
                <thead><tr><th>Case</th><th>Employee</th><th>Allegation or complaint</th><th>Stage</th><th>Hearing</th><th>Outcome</th><th>Status</th></tr></thead>
                <tbody>
                  {shown.map((c) => (
                    <tr key={c.id} {...openRow(() => setOpenId(c.id))}>
                      <td><strong>{c.number}</strong><div className="muted small">{TYPE[c.case_type]}{c.appeal_of_number ? ` of ${c.appeal_of_number}` : ''}</div></td>
                      <td className="wrap">{c.employee}{c.suspended && <div><Pill tone="warn">Suspended</Pill></div>}</td>
                      <td className="wrap">{c.category && <div className="muted small">{c.category}</div>}{c.allegation.slice(0, 90)}{c.allegation.length > 90 ? '…' : ''}</td>
                      <td>{STAGE[c.stage || 'raised']}<div className="muted small">Raised {day(c.raised_on)}</div></td>
                      <td>{c.hearing_on ? <span className={hearingSoon(c, today) ? g.warn : ''}>{day(c.hearing_on)}</span> : '-'}</td>
                      <td>{c.outcome ? OUTCOME[c.outcome] : '-'}
                        {liveWarning(c, today) && <div className="muted small">Expires {day(c.warning_expires_on)}</div>}
                        {appealDue(c, today) && <div className="muted small">Appeal by {day(c.appeal_deadline)}</div>}
                      </td>
                      <td><Pill tone={c.status === 'open' ? 'info' : 'muted'}>{c.status === 'open' ? 'Open' : 'Closed'}</Pill></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </>
        )}
        <p className="muted small">{role === 'admin' ? 'HR managers and admins see every case. Investigators and hearing managers see only their own cases. Employees see their own grievances, without internal notes.' : 'You see the cases where you are the investigator or the hearing manager.'}</p>
      </div>

      {drawer}
      {raiseModal}
      {editing && data.role === 'admin' && (
        <CaseForm item={editing === 'new' ? null : editing} people={data.people} cases={data.cases} onClose={() => setEditing(null)}
          onSaved={(id) => { setEditing(null); reload(); setOpenId(id); }}
          onDeleted={() => { setEditing(null); setOpenId(null); reload(); }} />
      )}
    </Page>
  );
}

function CaseDetail({ item, today, onChanged, onAppeal }: { item: Case; today: string; onChanged: () => void; onAppeal: (c: Case) => void }) {
  const [data, setData] = useState<Detail | null>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [deciding, setDeciding] = useState(false);
  const [note, setNote] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Detail>('hr', 'get_case', { p_case: item.id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [item.id]);
  useEffect(() => { load(); }, [load]);
  const refresh = () => { load(); onChanged(); };

  const addNote = (e: FormEvent) => {
    e.preventDefault();
    if (!note.trim()) return;
    run(async () => {
      try { await rpc('hr', 'add_case_note', { p_case: item.id, p_body: note }); setNote(''); toast.success('Note added'); refresh(); }
      catch (err: any) { toast.error('Couldn’t add the note', { detail: err.message }); }
    });
  };
  const removeStage = (s: Stage) => {
    if (!confirmDelete(`the ${STAGE[s.stage].toLowerCase()} stage of ${day(s.stage_on)}${s.stage === 'outcome' ? ' and the outcome it records' : ''}`)) return;
    run(async () => {
      try { await rpc('hr', 'delete_case_stage', { p_id: s.id }); toast.success('Stage removed'); refresh(); }
      catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
    });
  };

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!data) return <div role="status" aria-label="Loading"><SkeletonText lines={6} /></div>;
  const self = data.my_role === 'self';

  return (
    <div>
      <div className={g.section}>
        <h4>{self ? 'Your grievance' : 'Allegation or complaint'}{data.category && <span className="muted small">{data.category}</span>}</h4>
        <p style={{ margin: 0, whiteSpace: 'pre-wrap' }}>{data.allegation}</p>
      </div>

      <div className={g.section}>
        <dl className={g.kv}>
          <div><dt>Status</dt><dd>{data.status === 'open' ? 'Open' : `Closed ${day(data.closed_on)}`}</dd></div>
          <div><dt>Where it is</dt><dd>{STAGE[data.stage || 'raised']}</dd></div>
          <div><dt>Raised</dt><dd>{day(data.raised_on)}{data.self_raised ? ' by the employee' : ''}</dd></div>
          {data.appeal_of_number && <div><dt>Appeal of</dt><dd>Case {data.appeal_of_number}</dd></div>}
          {!self && <div><dt>Investigator</dt><dd>{data.investigator || <span className="muted">Not set</span>}</dd></div>}
          {!self && <div><dt>Hearing manager</dt><dd>{data.hearing_manager || <span className="muted">Not set</span>}</dd></div>}
          {!self && data.investigator_id && data.investigator_id === data.hearing_manager_id && (
            <div><dt>Fairness</dt><dd className={g.bad}>Same person investigates and hears</dd></div>
          )}
          {!self && <div><dt>Suspension</dt><dd>{data.suspended ? `From ${day(data.suspended_from)}${data.suspended_to ? ` to ${day(data.suspended_to)}` : ', no end date'}` : 'No'}</dd></div>}
          <div><dt>Hearing</dt><dd>{data.hearing_on ? <span className={hearingSoon(data, today) ? g.warn : ''}>{day(data.hearing_on)}</span> : '-'}</dd></div>
          {data.outcome && <div><dt>Outcome</dt><dd>{OUTCOME[data.outcome]}, {day(data.outcome_on)}</dd></div>}
          {!self && data.warning_expires_on && <div><dt>Warning expires</dt><dd className={data.warning_expires_on >= today ? '' : 'muted'}>{day(data.warning_expires_on)}{data.warning_expires_on < today ? ' (expired)' : ''}</dd></div>}
          {data.appeal_deadline && <div><dt>Appeal by</dt><dd>{day(data.appeal_deadline)}{data.appealed ? ', appealed' : data.appeal_deadline < today ? ', window closed' : ''}</dd></div>}
        </dl>
        {data.outcome_summary && <p className="muted small" style={{ whiteSpace: 'pre-wrap' }}>{data.outcome_summary}</p>}
        {data.can.appeal && (
          <div className={g.actions}>
            <span className="muted small">{data.appeal_deadline && data.appeal_deadline >= today ? `You can appeal until ${day(data.appeal_deadline)}.` : 'The appeal window has passed, but you can still ask.'}</span>
            <button className="primary small" onClick={() => onAppeal(data)}>Appeal the outcome</button>
          </div>
        )}
      </div>

      <div className={g.section}>
        <h4>Stages
          {(data.can.stage || data.can.outcome) && (
            <span className={g.actions}>
              {data.can.stage && <button className="small" onClick={() => setAdding(true)}><Icon name="plus" size={14} /> Add stage</button>}
              {data.can.outcome && <button className="small primary" onClick={() => setDeciding(true)}>{data.outcome ? 'Change outcome' : 'Record outcome'}</button>}
            </span>
          )}
        </h4>
        <ol className={g.list} aria-label="Stage timeline">
          {data.stages.map((s) => (
            <li key={s.id}>
              <div className={g.grow}>
                <strong>{STAGE[s.stage]}<span className="muted small"> · {day(s.stage_on)}</span></strong>
                {s.stage === 'invitation' && s.hearing_on && <span className="small">Hearing on {day(s.hearing_on)}{s.short_notice_agreed ? ', shorter notice agreed' : ''}</span>}
                {s.stage === 'hearing' && s.companion_attended !== null && <span className="small">{s.companion_attended ? `Companion attended${s.companion_name ? `: ${s.companion_name}` : ''}` : 'No companion'}</span>}
                {s.notes && <span className="muted small" style={{ whiteSpace: 'pre-wrap' }}>{s.notes}</span>}
                {s.by && <span className="muted small">Added by {s.by}</span>}
              </div>
              {data.can.delete && s.stage !== 'raised' && <button className="small danger" disabled={busy} onClick={() => removeStage(s)} aria-label={`Remove ${STAGE[s.stage]} stage`}>Remove</button>}
            </li>
          ))}
        </ol>
      </div>

      {!self && (
        <div className={g.section}>
          <h4>Confidential notes<span className="muted small">Never shown to the employee</span></h4>
          {data.notes.length === 0 ? <p className="muted small" style={{ margin: 0 }}>No notes yet.</p> : (
            <ul className={g.list}>
              {data.notes.map((n) => (
                <li key={n.id}><div className={g.grow}><span style={{ whiteSpace: 'pre-wrap' }}>{n.body}</span><span className="muted small">{n.by || 'Someone'}, {when(n.created_at)}</span></div></li>
              ))}
            </ul>
          )}
          {data.can.note && (
            <form onSubmit={addNote} className={g.fields}>
              <label>Add a note<textarea maxLength={10000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Interview notes, evidence received, advice taken" /></label>
              <div className="form-actions"><button className="primary small" disabled={busy || !note.trim()}>Add note</button></div>
            </form>
          )}
        </div>
      )}

      {adding && <StageForm item={data} onClose={() => setAdding(false)} onSaved={() => { setAdding(false); refresh(); }} />}
      {deciding && <OutcomeForm item={data} onClose={() => setDeciding(false)} onSaved={() => { setDeciding(false); refresh(); }} />}
    </div>
  );
}

function StageForm({ item, onClose, onSaved }: { item: Detail; onClose: () => void; onSaved: () => void }) {
  const today = iso(new Date());
  const has = (stage: string) => item.stages.some((s) => s.stage === stage);
  const first = item.outcome ? 'appeal' : !has('investigation') && item.case_type !== 'grievance' ? 'investigation' : !has('invitation') ? 'invitation' : 'hearing';
  const [form, setForm] = useState({
    stage: first, stage_on: today, hearing_on: addWorkingDays(today, 5), short_notice_agreed: false,
    companion_attended: '' as '' | 'yes' | 'no', companion_name: '', notes: ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: any) => setForm((now) => ({ ...now, [k]: v }));
  const minHearing = addWorkingDays(form.stage_on || today, 2);
  const short = form.stage === 'invitation' && !!form.hearing_on && form.hearing_on < minHearing;

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const result = await rpc<Saved>('hr', 'add_case_stage', {
          p_case: item.id,
          p_data: {
            stage: form.stage, stage_on: form.stage_on, notes: form.notes,
            hearing_on: form.stage === 'invitation' ? form.hearing_on : null,
            short_notice_agreed: form.stage === 'invitation' && form.short_notice_agreed,
            companion_attended: form.stage === 'hearing' ? (form.companion_attended === '' ? null : form.companion_attended === 'yes') : null,
            companion_name: form.stage === 'hearing' && form.companion_attended === 'yes' ? form.companion_name : null
          }
        });
        showWarnings(`${STAGE[form.stage]} added`, result.warnings);
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title="Add stage" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Stage
            <select value={form.stage} onChange={(e) => set('stage', e.target.value)}>
              <option value="investigation">Investigation</option>
              <option value="invitation">Invitation sent</option>
              <option value="hearing">{item.case_type === 'grievance' ? 'Hearing or grievance meeting' : 'Hearing'}</option>
              {item.outcome && <option value="appeal">Appeal</option>}
            </select>
          </label>
          <label>{form.stage === 'invitation' ? 'Date sent' : 'Date'}<input type="date" required min={item.raised_on} value={form.stage_on} onChange={(e) => set('stage_on', e.target.value)} /></label>
          {form.stage === 'invitation' && (
            <label>Hearing date<input type="date" required min={addDays(form.stage_on || today, 1)} value={form.hearing_on} onChange={(e) => set('hearing_on', e.target.value)} /></label>
          )}
          {form.stage === 'hearing' && (
            <label>Companion attended
              <select required value={form.companion_attended} onChange={(e) => set('companion_attended', e.target.value)}>
                <option value="">Choose</option><option value="yes">Yes</option><option value="no">No</option>
              </select>
            </label>
          )}
          {form.stage === 'hearing' && form.companion_attended === 'yes' && (
            <label>Companion<input maxLength={200} value={form.companion_name} onChange={(e) => set('companion_name', e.target.value)} placeholder="Name, colleague or union rep" /></label>
          )}
        </div>
        {form.stage === 'invitation' && (
          <p className="muted small" style={{ margin: 0 }}>
            Give reasonable notice: at least 2 working days, so the hearing is on or after {day(minHearing)}. Say what the hearing is about, include the evidence, and tell the employee they may bring a companion.
          </p>
        )}
        {short && (
          <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}><input type="checkbox" checked={form.short_notice_agreed} onChange={(e) => set('short_notice_agreed', e.target.checked)} /> The employee agreed to a shorter notice</label>
        )}
        {form.stage === 'appeal' && item.appeal_deadline && form.stage_on > item.appeal_deadline && <p className={`small ${g.warn}`} style={{ margin: 0 }}>This is after the appeal deadline of {day(item.appeal_deadline)}.</p>}
        <label>Notes<textarea maxLength={10000} value={form.notes} onChange={(e) => set('notes', e.target.value)}
          placeholder={form.stage === 'investigation' ? 'Who was interviewed, what evidence was gathered' : form.stage === 'hearing' ? 'Who attended, what was said, any adjournment' : ''} /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || (short && !form.short_notice_agreed)}>Add stage</button></div>
      </form>
    </Modal>
  );
}

function OutcomeForm({ item, onClose, onSaved }: { item: Detail; onClose: () => void; onSaved: () => void }) {
  const today = iso(new Date());
  const options = outcomesFor(item.case_type);
  const [form, setForm] = useState({
    outcome: item.outcome && options.includes(item.outcome) ? item.outcome : options[0], outcome_on: item.outcome_on || today,
    outcome_summary: item.outcome_summary || '', warning_expires_on: item.warning_expires_on || '', appeal_deadline: item.appeal_deadline || '',
    close: false
  });
  const [touched, setTouched] = useState({ expiry: !!item.warning_expires_on, deadline: !!item.appeal_deadline });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const warning = form.outcome === 'first_written' || form.outcome === 'final_written';
  const defaultExpiry = form.outcome_on ? addMonths(form.outcome_on, form.outcome === 'final_written' ? 12 : 6) : '';
  const defaultDeadline = form.outcome_on ? addWorkingDays(form.outcome_on, 5) : '';
  const expiry = touched.expiry ? form.warning_expires_on : defaultExpiry;
  const deadline = touched.deadline ? form.appeal_deadline : defaultDeadline;
  const set = (k: keyof typeof form, v: any) => setForm((now) => ({ ...now, [k]: v }));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const result = await rpc<{ warnings: string[] }>('hr', 'record_case_outcome', {
          p_case: item.id,
          p_data: { outcome: form.outcome, outcome_on: form.outcome_on, outcome_summary: form.outcome_summary,
            warning_expires_on: warning ? expiry : null, appeal_deadline: form.outcome === 'no_action' ? null : deadline, close: form.close }
        });
        showWarnings('Outcome recorded', result.warnings, 'Send the employee the outcome in writing, with their right to appeal.');
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={item.outcome ? 'Change outcome' : 'Record outcome'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Outcome<select value={form.outcome} onChange={(e) => { set('outcome', e.target.value); setTouched((t) => ({ ...t, expiry: false })); }}>
            {options.map((o) => <option key={o} value={o}>{OUTCOME[o]}</option>)}
          </select></label>
          <label>Decided on<input type="date" required min={item.raised_on} max={today} value={form.outcome_on} onChange={(e) => set('outcome_on', e.target.value)} /></label>
          {warning && (
            <label>Warning expires<input type="date" required min={addDays(form.outcome_on || today, 1)} value={expiry}
              onChange={(e) => { setTouched((t) => ({ ...t, expiry: true })); set('warning_expires_on', e.target.value); }} /></label>
          )}
          {form.outcome !== 'no_action' && (
            <label>Appeal by<input type="date" required min={form.outcome_on} value={deadline}
              onChange={(e) => { setTouched((t) => ({ ...t, deadline: true })); set('appeal_deadline', e.target.value); }} /></label>
          )}
        </div>
        <p className="muted small" style={{ margin: 0 }}>
          {warning ? `A ${form.outcome === 'final_written' ? 'final written warning lasts 12 months' : 'first written warning lasts 6 months'} unless you set another date. ` : ''}
          {form.outcome !== 'no_action' ? 'The employee has 5 working days to appeal unless you set another date.' : ''}
        </p>
        <label>Reasons<textarea maxLength={10000} value={form.outcome_summary} onChange={(e) => set('outcome_summary', e.target.value)}
          placeholder="What was found, why this outcome, and what has to change" /></label>
        <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}><input type="checkbox" checked={form.close} onChange={(e) => set('close', e.target.checked)} /> Close the case now</label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save outcome</button></div>
      </form>
    </Modal>
  );
}

function GrievanceForm({ appealOf, onClose, onSaved }: { appealOf?: Case; onClose: () => void; onSaved: (id: string) => void }) {
  const [form, setForm] = useState({ allegation: '', category: appealOf?.category || '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const result = await rpc<Saved>('hr', 'raise_grievance', { p_data: { ...form, appeal_of: appealOf?.id || null } });
        showWarnings(appealOf ? 'Appeal sent to HR' : 'Grievance sent to HR', result.warnings, 'HR will be in touch to arrange a meeting.');
        onSaved(result.id);
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={appealOf ? `Appeal case ${appealOf.number}` : 'Raise a grievance'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <p className="muted small" style={{ margin: 0 }}>
          {appealOf ? 'Say why you think the outcome was wrong, for example new evidence or the process was unfair. Someone not involved before will hear your appeal.'
            : 'Only HR and the people who handle it will see this. You can bring a colleague or a trade union representative to any meeting about it.'}
        </p>
        {!appealOf && (
          <label>What it is about
            <select value={form.category} onChange={(e) => setForm({ ...form, category: e.target.value })}>
              <option value="">Choose</option>
              {['Bullying or harassment', 'Discrimination', 'Pay and benefits', 'Working conditions', 'Workload', 'Health and safety', 'Management', 'Other'].map((c) => <option key={c} value={c}>{c}</option>)}
            </select>
          </label>
        )}
        <label>{appealOf ? 'Grounds for appeal' : 'Your grievance'}
          <textarea required maxLength={10000} style={{ minHeight: 160 }} value={form.allegation} onChange={(e) => setForm({ ...form, allegation: e.target.value })}
            placeholder={appealOf ? '' : 'What happened, when, who was involved, and what you would like to happen'} />
        </label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || !form.allegation.trim()}>{appealOf ? 'Send appeal' : 'Send to HR'}</button></div>
      </form>
    </Modal>
  );
}

function CaseForm({ item, people, cases, onClose, onSaved, onDeleted }: {
  item: Case | null; people: Person[]; cases: Case[]; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void;
}) {
  const [form, setForm] = useState({
    case_type: item?.case_type || 'disciplinary', employee_id: item?.employee_id || '', category: item?.category || '',
    raised_on: item?.raised_on || iso(new Date()), allegation: item?.allegation || '',
    investigator_id: item?.investigator_id || '', hearing_manager_id: item?.hearing_manager_id || '',
    suspended: item?.suspended || false, suspended_from: item?.suspended_from || '', suspended_to: item?.suspended_to || '',
    status: item?.status || 'open', appeal_of: item?.appeal_of || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: any) => setForm((now) => ({ ...now, [k]: v }));
  const samePerson = !!form.investigator_id && form.investigator_id === form.hearing_manager_id;
  const panelIsSubject = !!form.employee_id && [form.investigator_id, form.hearing_manager_id].includes(form.employee_id);
  const noLogin = [form.investigator_id, form.hearing_manager_id].filter((id, i, all) => id && all.indexOf(id) === i)
    .map((id) => people.find((p) => p.id === id)).filter((p) => p && !p.has_login) as Person[];
  const appealable = cases.filter((c) => c.employee_id === form.employee_id && c.id !== item?.id && c.case_type !== 'appeal');
  const choosable = people.filter((p) => p.active || [form.employee_id, form.investigator_id, form.hearing_manager_id].includes(p.id));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const result = await rpc<Saved>('hr', 'case_save', { p_id: item?.id || null, p_data: { ...form, appeal_of: form.case_type === 'appeal' ? form.appeal_of : null } });
        showWarnings(item ? 'Case saved' : `Case ${result.number} opened`, result.warnings);
        onSaved(result.id);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!item || !confirmDelete(`case ${item.number} with all its stages and notes`)) return;
    run(async () => {
      try { await rpc('hr', 'delete_case', { p_id: item.id }); toast.success('Case deleted'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };
  const personSelect = (label: string, key: 'employee_id' | 'investigator_id' | 'hearing_manager_id', required = false) => (
    <label>{label}
      <select required={required} value={form[key]} onChange={(e) => set(key, e.target.value)}>
        <option value="">{required ? 'Choose' : 'No one yet'}</option>
        {choosable.map((p) => <option key={p.id} value={p.id}>{p.name}{p.job_title ? `, ${p.job_title}` : ''}{p.is_me ? ' (you)' : ''}{!p.active ? ' (left)' : ''}</option>)}
      </select>
    </label>
  );

  return (
    <Modal title={item ? `Edit case ${item.number}` : 'New case'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Case type<select value={form.case_type} onChange={(e) => set('case_type', e.target.value)}>{Object.entries(TYPE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          {personSelect('Employee', 'employee_id', true)}
          <label>Category
            <input list="case-categories" maxLength={120} value={form.category} onChange={(e) => set('category', e.target.value)} />
            <datalist id="case-categories">{CATEGORIES.map((c) => <option key={c} value={c} />)}</datalist>
          </label>
          <label>Date raised<input type="date" required max={iso(new Date())} value={form.raised_on} onChange={(e) => set('raised_on', e.target.value)} /></label>
          {form.case_type === 'appeal' && (
            <label>Appeal of
              <select value={form.appeal_of} onChange={(e) => set('appeal_of', e.target.value)}>
                <option value="">Not linked</option>
                {appealable.map((c) => <option key={c.id} value={c.id}>Case {c.number}, {TYPE[c.case_type]}{c.outcome ? `, ${OUTCOME[c.outcome]}` : ''}</option>)}
              </select>
            </label>
          )}
        </div>
        <label>{form.case_type === 'grievance' ? 'Complaint' : 'Allegation'}
          <textarea required maxLength={10000} style={{ minHeight: 120 }} value={form.allegation} onChange={(e) => set('allegation', e.target.value)}
            placeholder={form.case_type === 'grievance' ? 'What the employee is complaining about' : 'What is alleged, with dates and examples'} />
        </label>
        <div className="form-grid">
          {personSelect('Investigator', 'investigator_id')}
          {personSelect('Hearing manager', 'hearing_manager_id')}
        </div>
        {(samePerson || panelIsSubject || noLogin.length > 0) && (
          <ul className={`small ${g.warn}`} style={{ margin: 0, paddingLeft: 18 }}>
            {samePerson && <li>The investigator and the hearing manager are the same person. Use different people so the hearing is fair.</li>}
            {panelIsSubject && <li>The employee in the case should not investigate or hear it.</li>}
            {noLogin.map((p) => <li key={p.id}>{p.name} has no login, so they cannot see this case in the app.</li>)}
          </ul>
        )}
        <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}><input type="checkbox" checked={form.suspended} onChange={(e) => set('suspended', e.target.checked)} /> Suspended on full pay while this is looked into</label>
        {form.suspended && (
          <div className="form-grid">
            <label>Suspended from<input type="date" required value={form.suspended_from} onChange={(e) => set('suspended_from', e.target.value)} /></label>
            <label>Suspended until<input type="date" min={form.suspended_from || undefined} value={form.suspended_to} onChange={(e) => set('suspended_to', e.target.value)} /></label>
          </div>
        )}
        {item && <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}><option value="open">Open</option><option value="closed">Closed</option></select></label>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {item && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{item ? 'Save' : 'Open case'}</button>
        </div>
      </form>
    </Modal>
  );
}

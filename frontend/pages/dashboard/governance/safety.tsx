import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { Card, GovPage, ListFilter, Loading, Person, PersonSelect, Pill, Stat, confirmDelete, day, dueText, hasText, openRow, todayIso, useRpc, when } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';
import s from '@/styles/risks.module.css';
import k from '@/styles/safety.module.css';

export default function Safety() {
  return <AppShell><SafetyApp /></AppShell>;
}

type Tone = 'good' | 'warn' | 'bad' | 'info' | 'muted';
type Band = 'low' | 'medium' | 'high' | 'critical';
type Status = 'draft' | 'active' | 'under_review' | 'archived';
type Action = { id: string; title: string; note: string; owner_id: string | null; owner: string | null; due_on: string | null; status: 'open' | 'in_progress' | 'done'; done_at: string | null };
type Hazard = {
  id: string; position: number; hazard: string; harm: string; who: string; existing_controls: string;
  before_likelihood: number; before_severity: number; before_score: number; before_band: Band;
  after_likelihood: number; after_severity: number; after_score: number; after_band: Band; actions: Action[];
};
type Reader = { id: string; user_id: string; name: string; assigned_at: string; acknowledged_at: string | null; acknowledged_version: number | null; current: boolean };
type LinkedIncident = { link_id: string; id: string; code: string; title: string; status: string };
type Assessment = {
  id: string; ref: number; title: string; kind: string; description: string; location: string; department: string;
  assessor_id: string | null; assessor: string | null; assessed_on: string; who_at_risk: string[]; who_note: string; status: Status;
  review_months: number; next_review_on: string; last_reviewed_on: string | null; last_reviewed_by: string | null; last_review_note: string;
  approved_by: string | null; approved_at: string | null; version: number; risk_id: string | null; risk: { id: string; ref: number; title: string } | null;
  substance: string; sds_url: string; exposure_routes: string[]; ppe: string; storage: string; template_key: string | null; updated_at: string;
  hazards: Hazard[]; readers: Reader[]; incidents: LinkedIncident[];
  me: { reader: boolean; acknowledged_at: string | null; current: boolean } | null;
};
type Template = { key: string; kind: string; label: string; title: string; hazards: number };
type Stats = { active: number; drafts: number; overdue: number; high_residual: number; open_actions: number; late_actions: number; acks_outstanding: number; readers: number };
type Data = {
  assessments: Assessment[]; stats: Stats | null; templates: Template[]; people: Person[]; can_manage: boolean; company: string;
  risks: { id: string; ref: number; title: string; status: string }[]; incidents: { id: string; code: string; title: string; status: string }[];
};

const KIND: Record<string, string> = {
  general: 'General workplace', task: 'Task or activity', manual_handling: 'Manual handling', coshh: 'Hazardous substances (COSHH)',
  dse: 'Display screen equipment (DSE)', fire: 'Fire', lone_working: 'Lone working', new_mother: 'New or expectant mother',
  young_person: 'Young person', other: 'Other'
};
const WHO: Record<string, string> = { employees: 'Employees', contractors: 'Contractors', visitors: 'Visitors', public: 'Members of the public', vulnerable: 'Vulnerable people' };
const ROUTES: Record<string, string> = { inhalation: 'Breathing in', skin: 'Skin contact', eyes: 'Eyes', ingestion: 'Swallowing', injection: 'Through cuts or needles' };
const STATUS: Record<Status, { label: string; tone: Tone }> = {
  draft: { label: 'Draft', tone: 'muted' }, active: { label: 'Active', tone: 'good' },
  under_review: { label: 'Under review', tone: 'warn' }, archived: { label: 'Archived', tone: 'muted' }
};
const LIKELIHOOD = ['', 'Rare', 'Unlikely', 'Possible', 'Likely', 'Almost certain'];
const SEVERITY = ['', 'Negligible', 'Minor injury', 'Lost time injury', 'Major injury', 'Fatal'];
const BAND: Record<Band, { label: string }> = { low: { label: 'Low' }, medium: { label: 'Medium' }, high: { label: 'High' }, critical: { label: 'Critical' } };
const MONTHS: Record<number, string> = { 1: 'Every month', 3: 'Every 3 months', 6: 'Every 6 months', 12: 'Every year', 24: 'Every 2 years' };
const ACTION_STATUS: Record<Action['status'], { label: string; tone: 'good' | 'warn' | 'info' }> = {
  open: { label: 'Open', tone: 'warn' }, in_progress: { label: 'In progress', tone: 'info' }, done: { label: 'Done', tone: 'good' }
};
const bandOf = (score: number): Band => (score >= 15 ? 'critical' : score >= 10 ? 'high' : score >= 5 ? 'medium' : 'low');
const code = (a: { ref: number }) => `RA-${a.ref}`;
const fail = (what: string) => (err: any) => toast.error(what, { detail: err.message });

function Score({ score, band }: { score: number; band: Band }) {
  return <span className={s.score}><b className={s[band]}>{score}</b><span className="small">{BAND[band].label}</span></span>;
}

const topAfter = (a: Assessment) => a.hazards.reduce((m, h) => Math.max(m, h.after_score), 0);
const openActions = (a: Assessment) => a.hazards.reduce((n, h) => n + h.actions.filter((x) => x.status !== 'done').length, 0);
const toRead = (a: Assessment) => a.status === 'active' && !!a.me && !a.me.current;

type View = 'current' | 'active' | 'overdue' | 'draft' | 'under_review' | 'archived' | 'all';
const TITLE = 'Safety risk assessments';
const LINE = 'Workplace health and safety risk assessments: the hazards, who might be harmed and how, the controls in place, what still needs doing, and who has read each one.';

function SafetyApp() {
  const router = useRouter();
  const account = useAccount();
  const { data, error, reload } = useRpc<Data>('safety_register');
  const [openId, setOpenId] = useState<string | null>(null);
  const [printId, setPrintId] = useState<string | null>(null);
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('current');
  const [kind, setKind] = useState('');
  const [editing, setEditing] = useState<Assessment | 'new' | null>(null);
  const [picking, setPicking] = useState(false);

  useEffect(() => {
    if (typeof router.query.id === 'string') setOpenId(router.query.id);
  }, [router.query.id]);

  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const manage = data.can_manage && account?.canEdit !== false;
  const today = todayIso();
  const overdue = (a: Assessment) => (a.status === 'active' || a.status === 'under_review') && a.next_review_on < today;
  const mine = data.assessments.filter((a) => a.status === 'active' && a.me);
  const pending = mine.filter(toRead);
  const open = data.assessments.find((a) => a.id === openId) || null;
  const printing = data.assessments.find((a) => a.id === printId) || null;

  if (printing) return <PrintView a={printing} company={data.company} showReaders={manage} onBack={() => setPrintId(null)} />;

  const matching = data.assessments.filter((a) => hasText(q, code(a), a.title, a.location, a.department, a.assessor, KIND[a.kind], a.substance) && (!kind || a.kind === kind));
  const inView = (a: Assessment, v: View) => v === 'all' || (v === 'current' ? a.status !== 'archived' : v === 'overdue' ? overdue(a) : a.status === v);
  const shown = matching.filter((a) => inView(a, view));
  const viewCount = (v: View) => matching.filter((a) => inView(a, v)).length;
  const clearFilters = () => { setQ(''); setView('current'); setKind(''); };
  const acknowledge = async (a: Assessment) => {
    try {
      await rpc('grc', 'acknowledge_safety_assessment', { p_id: a.id });
      toast.success('Thanks, that is recorded', { detail: `You confirmed you have read ${code(a)}.` });
      reload();
    } catch (err: any) { toast.error('Couldn’t record it', { detail: err.message }); }
  };
  const st = data.stats;

  return (
    <GovPage title={TITLE} line={LINE} actions={manage ? <>
      <button onClick={() => setPicking(true)}>Start from a template</button>
      <button className="primary" onClick={() => setEditing('new')}>New assessment</button>
    </> : undefined}>
      {st && (
        <div className="stats">
          <Stat label="Active assessments" value={st.active} note={st.drafts ? `${st.drafts} ${st.drafts === 1 ? 'draft' : 'drafts'} waiting for approval` : 'Approved and in use'} />
          <Stat label="Reviews overdue" value={st.overdue} tone={st.overdue ? 'bad' : 'good'} note={st.overdue ? 'Past their review date' : 'Every review is up to date'} />
          <Stat label="High residual hazards" value={st.high_residual} tone={st.high_residual ? 'warn' : 'good'} note="Score 10 or more after controls" />
          <Stat label="Open actions" value={st.open_actions} tone={st.late_actions ? 'bad' : st.open_actions ? 'warn' : 'good'} note={st.late_actions ? `${st.late_actions} past their due date` : 'Further actions still to do'} />
          <Stat label="Still to read" value={st.acks_outstanding} tone={st.acks_outstanding ? 'warn' : 'good'} note={st.readers ? `${st.readers - st.acks_outstanding} of ${st.readers} acknowledged` : 'No one asked to read yet'} />
        </div>
      )}

      {(mine.length > 0 || !manage) && (
        <Card title="Assessments for me to read" aside={pending.length ? `${pending.length} to acknowledge` : mine.length ? 'All read' : undefined}>
          {mine.length === 0 ? (
            <EmptyState compact icon="check" title="Nothing for you to read" line="When a manager asks you to read a risk assessment, it shows here." />
          ) : (
            <ul className={g.list}>
              {mine.map((a) => (
                <li key={a.id}>
                  <div className={g.grow}>
                    <button type="button" className="link" onClick={() => setOpenId(a.id)} style={{ textAlign: 'left', padding: 0, background: 'none', border: 0, font: 'inherit', fontWeight: 600, color: 'var(--text)', cursor: 'pointer' }}>{a.title}</button>
                    <span className="muted small">{code(a)} · {KIND[a.kind]}{a.location ? ` · ${a.location}` : ''}{a.me?.current ? ` · read ${when(a.me.acknowledged_at)}` : a.me?.acknowledged_at ? ' · changed since you last read it' : ''}</span>
                  </div>
                  {toRead(a) ? <button className="primary small" onClick={() => setOpenId(a.id)}>Read and acknowledge</button> : <Pill tone="good">Read</Pill>}
                </li>
              ))}
            </ul>
          )}
        </Card>
      )}

      {manage && (data.assessments.length === 0 ? (
        <div className="card">
          <EmptyState icon="check" title="No risk assessments yet" line="Start with a template for the common ones, such as office workstations, manual handling, cleaning chemicals and fire. Each loads as a draft you can change before you approve it."
            action={{ label: 'Start from a template', onClick: () => setPicking(true) }} />
        </div>
      ) : (
        <div className="card table-wrap">
          <ListFilter<View> q={q} onQ={setQ} placeholder="Search assessments" value={view} onChange={setView} shown={shown.length} noun="assessments"
            options={[{ value: 'current', label: `Current (${viewCount('current')})` }, { value: 'active', label: `Active (${viewCount('active')})` },
              { value: 'overdue', label: `Review overdue (${viewCount('overdue')})` }, { value: 'draft', label: `Drafts (${viewCount('draft')})` },
              { value: 'under_review', label: `Under review (${viewCount('under_review')})` }, { value: 'archived', label: `Archived (${viewCount('archived')})` },
              { value: 'all', label: `All (${viewCount('all')})` }]} />
          <div className="report-filters" style={{ paddingTop: 0 }}>
            <label className="small" style={{ display: 'grid', gap: 4 }}>Type
              <select value={kind} onChange={(e) => setKind(e.target.value)}>
                <option value="">All types</option>
                {Object.entries(KIND).map(([key, v]) => <option key={key} value={key}>{v}</option>)}
              </select>
            </label>
          </div>
          {shown.length === 0 ? <EmptyState compact icon="check" title="No assessments match" line="Try another search, type or filter." action={{ label: 'Clear filters', onClick: clearFilters }} /> : (
            <table>
              <thead><tr><th>Ref</th><th>Assessment</th><th>Assessor</th><th>Hazards</th><th>Highest after controls</th><th>Actions</th><th>Read</th><th>Next review</th><th>Status</th></tr></thead>
              <tbody>
                {shown.map((a) => {
                  const top = topAfter(a);
                  const acts = openActions(a);
                  const read = a.readers.filter((r) => r.current).length;
                  return (
                    <tr key={a.id} {...openRow(() => setOpenId(a.id))}>
                      <td className="muted">{code(a)}</td>
                      <td className="wrap"><strong>{a.title}</strong><div className="muted small">{KIND[a.kind]}{a.location ? ` · ${a.location}` : ''}{a.department ? ` · ${a.department}` : ''}</div></td>
                      <td>{a.assessor || <span className={g.warn}>No assessor</span>}</td>
                      <td>{a.hazards.length}</td>
                      <td>{a.hazards.length ? <Score score={top} band={bandOf(top)} /> : <span className="muted small">None yet</span>}</td>
                      <td>{acts ? <Pill tone="warn">{acts} open</Pill> : <span className="muted small">None open</span>}</td>
                      <td>{a.readers.length ? <Pill tone={read === a.readers.length ? 'good' : 'warn'}>{read} of {a.readers.length}</Pill> : <span className="muted small">No one</span>}</td>
                      <td>{a.status === 'archived' || a.status === 'draft' ? <span className="muted">-</span> : <span className={overdue(a) ? g.bad : ''}>{day(a.next_review_on)}</span>}</td>
                      <td><Pill tone={STATUS[a.status].tone}>{STATUS[a.status].label}</Pill></td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          )}
        </div>
      ))}

      <Drawer open={!!open} title={open ? open.title : ''} width={760}
        subtitle={open ? `${code(open)} · ${KIND[open.kind]} · ${STATUS[open.status].label}${open.version ? ` · version ${open.version}` : ''}` : ''}
        onClose={() => { setOpenId(null); if (router.query.id) router.replace('/dashboard/governance/safety', undefined, { shallow: true }); }}
        footer={open ? <>
          <button onClick={() => setPrintId(open.id)}>Print view</button>
          {manage && <button onClick={() => setEditing(open)}>Edit</button>}
          {toRead(open) && <button className="primary" onClick={() => acknowledge(open)}>I have read and understood this</button>}
        </> : undefined}>
        {open && <Detail a={open} data={data} manage={manage} onChanged={reload} />}
      </Drawer>

      {editing && <AssessmentForm a={editing === 'new' ? null : editing} data={data} onClose={() => setEditing(null)}
        onSaved={(id) => { setEditing(null); reload(); setOpenId(id); }} onDeleted={() => { setEditing(null); setOpenId(null); reload(); }} />}
      {picking && <TemplatePicker templates={data.templates} onClose={() => setPicking(false)} onLoaded={(id) => { setPicking(false); reload(); setOpenId(id); }} />}
    </GovPage>
  );
}

function Detail({ a, data, manage, onChanged }: { a: Assessment; data: Data; manage: boolean; onChanged: () => void }) {
  const { busy, run } = useSubmit();
  const [note, setNote] = useState('');
  const [hazard, setHazard] = useState<Hazard | 'new' | null>(null);
  const [incident, setIncident] = useState('');
  const today = todayIso();
  const due = (a.status === 'active' || a.status === 'under_review') && a.next_review_on < today;

  useEffect(() => { setNote(''); setIncident(''); }, [a.id]);

  const approve = () => run(async () => {
    try {
      const v = await rpc<number>('grc', 'approve_safety_assessment', { p_id: a.id });
      toast.success('Approved', { detail: a.readers.length ? `Version ${v} is active. Everyone on the list is asked to read it.` : `Version ${v} is active. Add the staff who must read it.` });
      onChanged();
    } catch (err: any) { fail('Couldn’t approve it')(err); }
  });
  const reviewed = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const next = await rpc<string>('grc', 'review_safety_assessment', { p_id: a.id, p_note: note || null });
        toast.success('Marked as reviewed', { detail: `Next review ${day(next)}.` });
        setNote('');
        onChanged();
      } catch (err: any) { fail('Couldn’t mark it reviewed')(err); }
    });
  };
  const link = (e: FormEvent) => {
    e.preventDefault();
    if (!incident) return;
    run(async () => {
      try { await rpc('grc', 'link_safety_incident', { p_assessment: a.id, p_incident: incident }); toast.success('Incident linked'); setIncident(''); onChanged(); } catch (err: any) { fail('Couldn’t link it')(err); }
    });
  };
  const unlink = (i: LinkedIncident) => run(async () => {
    try { await rpc('grc', 'delete_safety_record', { p_kind: 'incident_link', p_id: i.link_id }); toast.success('Incident unlinked'); onChanged(); } catch (err: any) { fail('Couldn’t unlink it')(err); }
  });
  const linked = new Set(a.incidents.map((i) => i.id));
  const incidents = data.incidents.filter((i) => !linked.has(i.id));

  return (
    <div>
      {a.status === 'draft' && manage && (
        <div className={g.section}><p className="notice" style={{ margin: 0 }}>This is a draft. Check the hazards and scores, then approve it to make it active and ask staff to read it.</p></div>
      )}
      {due && <div className={g.section}><p className="notice" style={{ margin: 0 }}>This assessment was due for review on {day(a.next_review_on)}. Walk the area again, check each hazard and its controls, then mark it reviewed.</p></div>}
      {!manage && a.me && !a.me.current && a.status === 'active' && (
        <div className={g.section}><p className="notice" style={{ margin: 0 }}>Read the hazards and controls below, then confirm at the bottom that you have read and understood them.</p></div>
      )}

      <div className={g.section}>
        <dl className={g.kv}>
          <div><dt>Type</dt><dd>{KIND[a.kind]}</dd></div>
          {a.location && <div><dt>Location</dt><dd>{a.location}</dd></div>}
          {a.department && <div><dt>Department</dt><dd>{a.department}</dd></div>}
          <div><dt>Assessor</dt><dd>{a.assessor || <span className={g.warn}>No assessor</span>}</dd></div>
          <div><dt>Assessed</dt><dd>{day(a.assessed_on)}</dd></div>
          <div><dt>Approved</dt><dd>{a.approved_at ? `${a.approved_by || 'A manager'}, ${day(a.approved_at)}` : <span className={g.warn}>Not yet</span>}</dd></div>
          {a.risk && <div><dt>Risk register</dt><dd><Link href={`/dashboard/governance/risks?id=${a.risk.id}`}>R-{a.risk.ref} {a.risk.title}</Link></dd></div>}
        </dl>
        <h4>Who might be harmed</h4>
        <div className={k.who}>{a.who_at_risk.map((w) => <Pill key={w} tone="info">{WHO[w] || w}</Pill>)}</div>
        {a.who_note && <p className={g.text}>{a.who_note}</p>}
        {a.description && <><h4>What this covers</h4><p className={g.text}>{a.description}</p></>}
      </div>

      {a.kind === 'coshh' && (
        <div className={g.section}>
          <h4>Hazardous substance</h4>
          <dl className={g.kv}>
            <div><dt>Substance</dt><dd>{a.substance || '-'}</dd></div>
            <div><dt>Safety data sheet</dt><dd>{a.sds_url ? <a href={a.sds_url} target="_blank" rel="noopener noreferrer">Open the data sheet</a> : <span className={g.warn}>No link yet</span>}</dd></div>
            <div><dt>Exposure routes</dt><dd>{a.exposure_routes.length ? a.exposure_routes.map((r) => ROUTES[r] || r).join(', ') : '-'}</dd></div>
          </dl>
          {a.ppe && <><span className="small"><strong>PPE</strong></span><p className={g.text}>{a.ppe}</p></>}
          {a.storage && <><span className="small"><strong>Storage</strong></span><p className={g.text}>{a.storage}</p></>}
        </div>
      )}

      <div className={g.section}>
        <h4>Hazards<span className="muted small">{a.hazards.length}</span></h4>
        {a.hazards.length === 0 ? <span className="muted small">No hazards yet. Add each thing that could cause harm, how, and what already keeps people safe.</span> : (
          <div className="table-wrap">
            <table className={k.hazards}>
              <thead><tr><th>#</th><th>Hazard and harm</th><th>Existing controls</th><th>Before</th><th>After</th><th>Further actions</th></tr></thead>
              <tbody>
                {a.hazards.map((h, i) => {
                  const rowProps = manage ? openRow(() => setHazard(h)) : {};
                  return (
                    <tr key={h.id} {...rowProps}>
                      <td className={k.hazardNo}>{i + 1}</td>
                      <td className="wrap"><strong>{h.hazard}</strong>{h.harm && <span className="muted small">{h.harm}</span>}{h.who && <span className="muted small">Who: {h.who}</span>}</td>
                      <td className="wrap small">{h.existing_controls || <span className="muted">None recorded</span>}</td>
                      <td><Score score={h.before_score} band={h.before_band} /><span className="muted small">{h.before_likelihood} x {h.before_severity}</span></td>
                      <td><Score score={h.after_score} band={h.after_band} /><span className="muted small">{h.after_likelihood} x {h.after_severity}</span></td>
                      <td className="wrap small">
                        {h.actions.length === 0 ? <span className="muted">None</span> : h.actions.map((x) => (
                          <span key={x.id} className="small" style={{ display: 'block', textDecoration: x.status === 'done' ? 'line-through' : undefined }}>
                            {x.title}<span className="muted"> · {x.owner || 'No owner'}{x.status !== 'done' && x.due_on ? `, ${dueText(x.due_on).toLowerCase()}` : ''}</span>
                          </span>
                        ))}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
        {manage && <div className="form-actions" style={{ justifyContent: 'flex-start' }}><button className="small" onClick={() => setHazard('new')}>Add a hazard</button>{a.hazards.length > 0 && <span className="muted small">Choose a hazard to edit it and its actions.</span>}</div>}
        <p className="muted small" style={{ margin: 0 }}>Score is likelihood times severity, each from 1 to 5. Before is without the controls listed; after is with them.</p>
      </div>

      {manage && (
        <div className={g.section}>
          <h4>Approval and review<span className="muted small">{MONTHS[a.review_months] || `Every ${a.review_months} months`}</span></h4>
          <dl className={g.kv}>
            <div><dt>Last reviewed</dt><dd>{a.last_reviewed_on ? `${day(a.last_reviewed_on)}${a.last_reviewed_by ? ` by ${a.last_reviewed_by}` : ''}` : 'Not yet'}</dd></div>
            {a.status !== 'archived' && <div><dt>Next review</dt><dd className={due ? g.bad : ''}>{day(a.next_review_on)} ({dueText(a.next_review_on).toLowerCase()})</dd></div>}
          </dl>
          {a.last_review_note && <span className="muted small">Last review: {a.last_review_note}</span>}
          {a.status !== 'archived' && (
            <div className="form-actions" style={{ justifyContent: 'flex-start' }}>
              <button className={a.status === 'active' ? 'small' : 'primary small'} disabled={busy || a.hazards.length === 0} onClick={approve}>
                {a.status === 'active' ? 'Approve changes and ask staff to read again' : 'Approve and make active'}
              </button>
              {a.hazards.length === 0 && <span className="muted small">Add a hazard first.</span>}
            </div>
          )}
          {a.approved_at && (a.status === 'active' || a.status === 'under_review') && (
            <form onSubmit={reviewed} className={g.fields}>
              <label>Review note (optional)<input maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="For example: walked the area, no changes needed" /></label>
              <div className="form-actions" style={{ justifyContent: 'flex-start' }}><button className="small" disabled={busy}>Mark reviewed, no changes</button></div>
            </form>
          )}
        </div>
      )}

      {manage && <Readers a={a} people={data.people} onChanged={onChanged} />}

      {manage && (
        <div className={g.section}>
          <h4>Incidents<span className="muted small">{a.incidents.length}</span></h4>
          {a.incidents.length === 0 ? <span className="muted small">No incidents linked. Link any accident or near miss this assessment covers, so the review takes it into account.</span> : (
            <ul className={g.list}>
              {a.incidents.map((i) => (
                <li key={i.link_id}>
                  <div className={g.grow}><Link href={`/dashboard/governance/incidents?incident=${i.id}`}>{i.title}</Link><span className="muted small">{i.code} · {i.status}</span></div>
                  <button className="small" disabled={busy} onClick={() => unlink(i)} aria-label={`Unlink ${i.code}`}>Unlink</button>
                </li>
              ))}
            </ul>
          )}
          {incidents.length > 0 && (
            <form onSubmit={link} className={g.row}>
              <label style={{ display: 'grid', gap: 6, fontSize: 'var(--text-sm)' }}>Link an incident
                <select value={incident} onChange={(e) => setIncident(e.target.value)}>
                  <option value="">Choose an incident</option>
                  {incidents.map((i) => <option key={i.id} value={i.id}>{i.code} {i.title}</option>)}
                </select>
              </label>
              <button className="small" disabled={busy || !incident}>Link</button>
            </form>
          )}
        </div>
      )}

      {hazard && <HazardForm a={a} hazard={hazard === 'new' ? null : hazard} people={data.people} onClose={() => setHazard(null)} onChanged={onChanged} />}
    </div>
  );
}

function Readers({ a, people, onChanged }: { a: Assessment; people: Person[]; onChanged: () => void }) {
  const { busy, run } = useSubmit();
  const [adding, setAdding] = useState(false);
  const [pick, setPick] = useState<string[]>([]);
  const on = new Set(a.readers.map((r) => r.user_id));
  const left = people.filter((p) => !on.has(p.id));
  const read = a.readers.filter((r) => r.current).length;

  const add = (ids: string[]) => run(async () => {
    try {
      const n = await rpc<number>('grc', 'add_safety_readers', { p_assessment: a.id, p_users: ids });
      toast.success(n === 1 ? '1 person added' : `${n} people added`, { detail: a.status === 'active' ? 'They see it under assessments for me to read.' : 'They see it once it is approved.' });
      setPick([]); setAdding(false); onChanged();
    } catch (err: any) { fail('Couldn’t add them')(err); }
  });
  const remove = (r: Reader) => run(async () => {
    try { await rpc('grc', 'delete_safety_record', { p_kind: 'reader', p_id: r.id }); toast.success(`${r.name} removed`); onChanged(); } catch (err: any) { fail('Couldn’t remove them')(err); }
  });

  return (
    <div className={g.section}>
      <h4>Must read<span className="muted small">{a.readers.length ? `${read} of ${a.readers.length} acknowledged` : 'No one yet'}</span></h4>
      {a.readers.length > 0 && (
        <ul className={g.list}>
          {a.readers.map((r) => (
            <li key={r.id}>
              <div className={g.grow}>
                <strong>{r.name}</strong>
                <span className="muted small">{r.current ? `Read ${when(r.acknowledged_at)}` : r.acknowledged_at ? `Read version ${r.acknowledged_version} on ${day(r.acknowledged_at)}, not this one` : a.status === 'active' ? `Asked ${day(r.assigned_at)}` : 'Asked once it is approved'}</span>
              </div>
              <Pill tone={r.current ? 'good' : a.status === 'active' ? 'warn' : 'muted'}>{r.current ? 'Read' : 'Not read'}</Pill>
              <button className="small" disabled={busy} onClick={() => remove(r)} aria-label={`Remove ${r.name}`}>Remove</button>
            </li>
          ))}
        </ul>
      )}
      {left.length > 0 && (adding ? (
        <div className={g.fields}>
          <div className={g.checks} role="group" aria-label="Staff who must read it">
            {left.map((p) => (
              <label key={p.id}><input type="checkbox" checked={pick.includes(p.id)} onChange={(e) => setPick(e.target.checked ? [...pick, p.id] : pick.filter((x) => x !== p.id))} />{p.name}{p.is_me ? ' (you)' : ''}</label>
            ))}
          </div>
          <div className="form-actions" style={{ justifyContent: 'flex-start' }}>
            <button type="button" onClick={() => setAdding(false)}>Cancel</button>
            <button type="button" disabled={busy} onClick={() => add(left.map((p) => p.id))}>Add everyone ({left.length})</button>
            <button type="button" className="primary" disabled={busy || pick.length === 0} onClick={() => add(pick)}>Add {pick.length || ''} selected</button>
          </div>
        </div>
      ) : <div className="form-actions" style={{ justifyContent: 'flex-start' }}><button className="small" onClick={() => setAdding(true)}>Add staff who must read it</button></div>)}
    </div>
  );
}

function LevelSelect({ label, value, onChange, names }: { label: string; value: string; onChange: (v: string) => void; names: string[] }) {
  return (
    <label>{label}
      <select value={value} onChange={(e) => onChange(e.target.value)}>
        {[1, 2, 3, 4, 5].map((n) => <option key={n} value={n}>{n} {names[n]}</option>)}
      </select>
    </label>
  );
}

function HazardForm({ a, hazard, people, onClose, onChanged }: { a: Assessment; hazard: Hazard | null; people: Person[]; onClose: () => void; onChanged: () => void }) {
  const [form, setForm] = useState({
    hazard: hazard?.hazard || '', harm: hazard?.harm || '', who: hazard?.who || '', existing_controls: hazard?.existing_controls || '',
    before_likelihood: String(hazard?.before_likelihood ?? 3), before_severity: String(hazard?.before_severity ?? 3),
    after_likelihood: String(hazard?.after_likelihood ?? 2), after_severity: String(hazard?.after_severity ?? 3)
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: keyof typeof form, v: string) => setForm((now) => ({ ...now, [key]: v }));
  const before = Number(form.before_likelihood) * Number(form.before_severity);
  const after = Number(form.after_likelihood) * Number(form.after_severity);
  const tooHigh = after > before;

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'save_safety_hazard', { p_id: hazard?.id || null, p_data: { assessment_id: a.id, ...form } });
        toast.success(hazard ? 'Hazard saved' : 'Hazard added', { detail: hazard ? undefined : 'Add any further actions needed to bring it down.' });
        onChanged();
        if (!hazard) onClose();
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!hazard || !confirmDelete(`the hazard "${hazard.hazard}" and its actions`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_safety_record', { p_kind: 'hazard', p_id: hazard.id }); toast.success('Hazard deleted'); onChanged(); onClose(); } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={hazard ? 'Edit hazard' : 'Add a hazard'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Hazard<input required maxLength={300} value={form.hazard} onChange={(e) => set('hazard', e.target.value)} placeholder="For example: forklift trucks in the loading bay" /></label>
        <label>How someone could be harmed<textarea maxLength={2000} value={form.harm} onChange={(e) => set('harm', e.target.value)} placeholder="For example: struck or crushed by a moving truck" /></label>
        <label>Who might be harmed<input maxLength={300} value={form.who} onChange={(e) => set('who', e.target.value)} placeholder="For example: warehouse staff and delivery drivers" /></label>
        <label>Existing controls<textarea maxLength={4000} value={form.existing_controls} onChange={(e) => set('existing_controls', e.target.value)} placeholder="What already keeps people safe, such as training, guards, signs or PPE" /></label>
        <div className={s.levels}>
          <strong>Before controls<Score score={before} band={bandOf(before)} /></strong>
          <LevelSelect label="Likelihood" value={form.before_likelihood} onChange={(v) => set('before_likelihood', v)} names={LIKELIHOOD} />
          <LevelSelect label="Severity" value={form.before_severity} onChange={(v) => set('before_severity', v)} names={SEVERITY} />
        </div>
        <div className={s.levels}>
          <strong>With the controls in place<Score score={after} band={bandOf(after)} /></strong>
          <LevelSelect label="Likelihood" value={form.after_likelihood} onChange={(v) => set('after_likelihood', v)} names={LIKELIHOOD} />
          <LevelSelect label="Severity" value={form.after_severity} onChange={(v) => set('after_severity', v)} names={SEVERITY} />
        </div>
        {tooHigh && <span className={`small ${g.bad}`} role="alert">The score with controls can’t be higher than the score before them.</span>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {hazard && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>{hazard ? 'Close' : 'Cancel'}</button><button className="primary" disabled={busy || tooHigh}>{hazard ? 'Save hazard' : 'Add hazard'}</button>
        </div>
      </form>
      {hazard && <HazardActions hazard={hazard} people={people} onChanged={onChanged} />}
    </Modal>
  );
}

function HazardActions({ hazard, people, onChanged }: { hazard: Hazard; people: Person[]; onChanged: () => void }) {
  const blank = { title: '', owner_id: '', due_on: '' };
  const [form, setForm] = useState(blank);
  const [editing, setEditing] = useState<Action | null>(null);
  const { busy, run } = useSubmit();
  const today = todayIso();
  const save = (x: Partial<Action> & { id?: string }, done: string) => run(async () => {
    try {
      await rpc('grc', 'save_safety_action', { p_id: x.id || null, p_data: { hazard_id: hazard.id, ...x } });
      toast.success(done); setForm(blank); setEditing(null); onChanged();
    } catch (err: any) { fail('Couldn’t save the action')(err); }
  });
  const remove = (x: Action) => {
    if (!confirmDelete(`the action "${x.title}"`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_safety_record', { p_kind: 'action', p_id: x.id }); toast.success('Action deleted'); setEditing(null); onChanged(); } catch (err: any) { fail('Couldn’t delete it')(err); }
    });
  };
  const next = (v: Action['status']): Action['status'] => (v === 'open' ? 'in_progress' : v === 'in_progress' ? 'done' : 'open');
  const nextLabel = (v: Action['status']) => (v === 'open' ? 'Start' : v === 'in_progress' ? 'Done' : 'Reopen');

  return (
    <div className={g.section} style={{ marginTop: 'var(--s-4)' }}>
      <h4>Further actions<span className="muted small">{hazard.actions.filter((x) => x.status !== 'done').length} open of {hazard.actions.length}</span></h4>
      {hazard.actions.length > 0 && (
        <ul className={g.list}>
          {hazard.actions.map((x) => editing?.id === x.id ? (
            <li key={x.id}>
              <form className={`${g.fields} ${g.grow}`} onSubmit={(e) => { e.preventDefault(); save({ id: x.id, title: editing.title, note: editing.note, owner_id: editing.owner_id || null, due_on: editing.due_on || null, status: editing.status }, 'Saved'); }}>
                <label>Action<input required maxLength={300} value={editing.title} onChange={(e) => setEditing({ ...editing, title: e.target.value })} /></label>
                <div className="form-grid">
                  <PersonSelect people={people} value={editing.owner_id || ''} onChange={(v) => setEditing({ ...editing, owner_id: v })} />
                  <label>Due<input type="date" value={editing.due_on || ''} onChange={(e) => setEditing({ ...editing, due_on: e.target.value })} /></label>
                  <label>Status<select value={editing.status} onChange={(e) => setEditing({ ...editing, status: e.target.value as Action['status'] })}>
                    {Object.entries(ACTION_STATUS).map(([key, v]) => <option key={key} value={key}>{v.label}</option>)}</select></label>
                </div>
                <label>Note<textarea maxLength={2000} value={editing.note} onChange={(e) => setEditing({ ...editing, note: e.target.value })} /></label>
                <div className="form-actions"><button type="button" className="danger" disabled={busy} onClick={() => remove(x)} style={{ marginRight: 'auto' }}>Delete</button><button type="button" onClick={() => setEditing(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
              </form>
            </li>
          ) : (
            <li key={x.id}>
              <div className={g.grow}>
                <strong style={x.status === 'done' ? { textDecoration: 'line-through', fontWeight: 400 } : undefined}>{x.title}</strong>
                <span className="muted small">
                  {x.owner || 'No owner'}
                  {x.status === 'done' ? ` · done ${day(x.done_at)}` : x.due_on ? <> · <span className={x.due_on < today ? g.bad : ''}>{dueText(x.due_on).toLowerCase()}</span></> : ''}
                  {x.note ? ` · ${x.note}` : ''}
                </span>
              </div>
              <Pill tone={x.status !== 'done' && x.due_on && x.due_on < today ? 'bad' : ACTION_STATUS[x.status].tone}>{ACTION_STATUS[x.status].label}</Pill>
              <span className={g.actions}>
                <button type="button" className="small" disabled={busy} onClick={() => setEditing(x)}>Edit</button>
                <button type="button" className="small" disabled={busy} onClick={() => save({ id: x.id, title: x.title, owner_id: x.owner_id, due_on: x.due_on, status: next(x.status) }, x.status === 'in_progress' ? 'Marked done' : x.status === 'done' ? 'Reopened' : 'Started')}>{nextLabel(x.status)}</button>
              </span>
            </li>
          ))}
        </ul>
      )}
      <form onSubmit={(e) => { e.preventDefault(); save({ title: form.title, owner_id: form.owner_id || null, due_on: form.due_on || null, status: 'open' }, 'Action added'); }} className={g.fields}>
        <label>New action<input required maxLength={300} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} placeholder="For example: mark pedestrian walkways in yellow" /></label>
        <div className="form-grid">
          <PersonSelect people={people} value={form.owner_id} onChange={(v) => setForm({ ...form, owner_id: v })} />
          <label>Due<input type="date" value={form.due_on} onChange={(e) => setForm({ ...form, due_on: e.target.value })} /></label>
        </div>
        <div className="form-actions"><button className="primary small" disabled={busy || !form.title.trim()}>Add action</button></div>
      </form>
    </div>
  );
}

function AssessmentForm({ a, data, onClose, onSaved, onDeleted }: { a: Assessment | null; data: Data; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void }) {
  const [form, setForm] = useState({
    title: a?.title || '', kind: a?.kind || 'general', description: a?.description || '', location: a?.location || '', department: a?.department || '',
    assessor_id: a?.assessor_id || data.people.find((p) => p.is_me)?.id || '', assessed_on: a?.assessed_on || todayIso(),
    who_note: a?.who_note || '', status: a?.status || 'draft', review_months: String(a?.review_months ?? 12), next_review_on: a?.next_review_on || '',
    risk_id: a?.risk_id || '', substance: a?.substance || '', sds_url: a?.sds_url || '', ppe: a?.ppe || '', storage: a?.storage || ''
  });
  const [who, setWho] = useState<string[]>(a?.who_at_risk || ['employees']);
  const [routes, setRoutes] = useState<string[]>(a?.exposure_routes || []);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: keyof typeof form, v: string) => setForm((now) => ({ ...now, [key]: v }));
  const toggle = (list: string[], v: string, on: boolean) => (on ? [...list, v] : list.filter((x) => x !== v));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('grc', 'save_safety_assessment', { p_id: a?.id || null, p_data: { ...form, who_at_risk: who, exposure_routes: routes } });
        toast.success(a ? 'Saved' : 'Assessment added', { detail: a ? undefined : 'Now add the hazards, then approve it.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!a || !confirmDelete(`${code(a)} ${a.title}, its hazards, actions and read receipts. To keep the record, archive it instead`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_safety_record', { p_kind: 'assessment', p_id: a.id }); toast.success('Assessment deleted'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };
  const statuses: Status[] = a?.approved_at ? ['draft', 'active', 'under_review', 'archived'] : ['draft', 'under_review', 'archived'];

  return (
    <Modal title={a ? `Edit ${code(a)}` : 'New risk assessment'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Title<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="For example: Loading bay deliveries" /></label>
        <div className="form-grid">
          <label>Type<select value={form.kind} onChange={(e) => set('kind', e.target.value)}>{Object.entries(KIND).map(([key, v]) => <option key={key} value={key}>{v}</option>)}</select></label>
          <PersonSelect people={data.people} value={form.assessor_id} onChange={(v) => set('assessor_id', v)} label="Assessor" />
          <label>Location<input maxLength={200} value={form.location} onChange={(e) => set('location', e.target.value)} placeholder="Site, building or room" /></label>
          <label>Department<input maxLength={200} value={form.department} onChange={(e) => set('department', e.target.value)} /></label>
          <label>Date assessed<input type="date" max={todayIso()} value={form.assessed_on} onChange={(e) => set('assessed_on', e.target.value)} /></label>
        </div>
        <label>What this covers<textarea maxLength={4000} value={form.description} onChange={(e) => set('description', e.target.value)} placeholder="The activity, area or person this assessment is for" /></label>
        <fieldset style={{ border: 0, padding: 0, margin: 0, display: 'grid', gap: 6 }}>
          <legend className="small" style={{ marginBottom: 6 }}>Who might be harmed</legend>
          <div className={k.checkRow}>
            {Object.entries(WHO).map(([key, v]) => <label key={key}><input type="checkbox" checked={who.includes(key)} onChange={(e) => setWho(toggle(who, key, e.target.checked))} />{v}</label>)}
          </div>
          {who.length === 0 && <span className={`small ${g.bad}`}>Choose at least one group.</span>}
        </fieldset>
        <label>More about who and how (optional)<input maxLength={1000} value={form.who_note} onChange={(e) => set('who_note', e.target.value)} placeholder="For example: night shift cleaners, staff with a disability" /></label>

        {form.kind === 'coshh' && (
          <div className={k.coshh}>
            <strong>Hazardous substance</strong>
            <label>Substance<input required maxLength={300} value={form.substance} onChange={(e) => set('substance', e.target.value)} placeholder="Product name and the hazardous ingredient" /></label>
            <label>Safety data sheet link<input type="url" maxLength={1000} value={form.sds_url} onChange={(e) => set('sds_url', e.target.value)} placeholder="https://" /></label>
            <fieldset style={{ border: 0, padding: 0, margin: 0 }}>
              <legend className="small" style={{ marginBottom: 6 }}>Exposure routes</legend>
              <div className={k.checkRow}>
                {Object.entries(ROUTES).map(([key, v]) => <label key={key}><input type="checkbox" checked={routes.includes(key)} onChange={(e) => setRoutes(toggle(routes, key, e.target.checked))} />{v}</label>)}
              </div>
            </fieldset>
            <label>PPE<textarea maxLength={1000} value={form.ppe} onChange={(e) => set('ppe', e.target.value)} placeholder="Gloves, eye protection, masks" /></label>
            <label>Storage<textarea maxLength={1000} value={form.storage} onChange={(e) => set('storage', e.target.value)} placeholder="Where and how it is kept" /></label>
          </div>
        )}

        <div className="form-grid">
          <label>Review<select value={form.review_months} onChange={(e) => set('review_months', e.target.value)}>{Object.entries(MONTHS).map(([key, v]) => <option key={key} value={key}>{v}</option>)}</select></label>
          <label>Next review<input type="date" value={form.next_review_on} onChange={(e) => set('next_review_on', e.target.value)} /></label>
          {a && <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}>{statuses.map((v) => <option key={v} value={v}>{STATUS[v].label}</option>)}</select></label>}
          <label>Risk register (optional)<select value={form.risk_id} onChange={(e) => set('risk_id', e.target.value)}>
            <option value="">Not linked</option>
            {data.risks.map((r) => <option key={r.id} value={r.id}>R-{r.ref} {r.title}{r.status === 'closed' ? ' (closed)' : ''}</option>)}
          </select></label>
        </div>
        {!a && <span className="muted small" style={{ marginTop: -4 }}>It starts as a draft. Leave next review empty to set it from the review frequency.</span>}
        {a && !a.approved_at && <span className="muted small" style={{ marginTop: -4 }}>To make it active, approve it from the assessment.</span>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {a && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || who.length === 0}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function TemplatePicker({ templates, onClose, onLoaded }: { templates: Template[]; onClose: () => void; onLoaded: (id: string) => void }) {
  const { busy, run } = useSubmit();
  const load = (t: Template) => run(async () => {
    try {
      const id = await rpc<string>('grc', 'load_safety_template', { p_key: t.key });
      toast.success('Draft created', { detail: 'Change anything that doesn’t match your workplace, then approve it.' });
      onLoaded(id);
    } catch (err: any) { fail('Couldn’t load the template')(err); }
  });
  return (
    <Modal title="Start from a template" onClose={onClose}>
      <div className={g.fields}>
        <p className="muted small" style={{ margin: 0 }}>Each template loads as a draft with common hazards, controls and scores. Check them against your own workplace before you approve it.</p>
        <div className={k.templates}>
          {templates.map((t) => (
            <button key={t.key} type="button" className={k.template} disabled={busy} onClick={() => load(t)}>
              <strong>{t.label}</strong>
              <span className="muted small">{KIND[t.kind]} · {t.hazards} hazards</span>
            </button>
          ))}
        </div>
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button></div>
      </div>
    </Modal>
  );
}

function PrintView({ a, company, showReaders, onBack }: { a: Assessment; company: string; showReaders: boolean; onBack: () => void }) {
  const score = (l: number, sv: number) => `${l} x ${sv} = ${l * sv} ${BAND[bandOf(l * sv)].label}`;
  return (
    <div className="stack">
      <div className={`${k.sheetBar} ${k.noPrint}`}>
        <button onClick={onBack}>Back to assessments</button>
        <button className="primary always" onClick={() => window.print()}>Print or save as PDF</button>
      </div>
      <div className={`card ${k.sheet}`}>
        <div className={k.sheetHead}>
          <div>
            <span className="muted small">{company}</span>
            <h2>Risk assessment: {a.title}</h2>
          </div>
          <span className="small">{code(a)}{a.version ? `, version ${a.version}` : ''} · {STATUS[a.status].label}</span>
        </div>

        <div className={k.sheetWrap}>
          <table className={k.form}>
            <tbody>
              <tr><th>Type</th><td>{KIND[a.kind]}</td><th>Date assessed</th><td>{day(a.assessed_on)}</td></tr>
              <tr><th>Location</th><td>{a.location || '-'}</td><th>Department</th><td>{a.department || '-'}</td></tr>
              <tr><th>Assessor</th><td>{a.assessor || '-'}</td><th>Next review</th><td>{day(a.next_review_on)}</td></tr>
              <tr><th>Who might be harmed</th><td colSpan={3}>{a.who_at_risk.map((w) => WHO[w] || w).join(', ')}{a.who_note ? `. ${a.who_note}` : ''}</td></tr>
              {a.description && <tr><th>What this covers</th><td colSpan={3} className={k.pre}>{a.description}</td></tr>}
            </tbody>
          </table>
        </div>

        {a.kind === 'coshh' && (
          <div className={k.sheetWrap}>
            <table className={k.form}>
              <tbody>
                <tr><th>Substance</th><td colSpan={3}>{a.substance || '-'}</td></tr>
                <tr><th>Safety data sheet</th><td colSpan={3}>{a.sds_url || '-'}</td></tr>
                <tr><th>Exposure routes</th><td colSpan={3}>{a.exposure_routes.map((r) => ROUTES[r] || r).join(', ') || '-'}</td></tr>
                <tr><th>PPE</th><td colSpan={3} className={k.pre}>{a.ppe || '-'}</td></tr>
                <tr><th>Storage</th><td colSpan={3} className={k.pre}>{a.storage || '-'}</td></tr>
              </tbody>
            </table>
          </div>
        )}

        <div className={k.sheetWrap}>
          <table className={k.form}>
            <thead>
              <tr><th>#</th><th>What are the hazards?</th><th>Who might be harmed and how?</th><th>What are you already doing?</th><th>Risk before</th><th>What further action is needed?</th><th>Who, by when</th><th>Risk after</th></tr>
            </thead>
            <tbody>
              {a.hazards.length === 0 ? <tr><td colSpan={8} className="muted">No hazards recorded.</td></tr> : a.hazards.map((h, i) => (
                <tr key={h.id}>
                  <td>{i + 1}</td>
                  <td><strong>{h.hazard}</strong></td>
                  <td className={k.pre}>{[h.who, h.harm].filter(Boolean).join(': ') || '-'}</td>
                  <td className={k.pre}>{h.existing_controls || '-'}</td>
                  <td className={k.score}>{score(h.before_likelihood, h.before_severity)}</td>
                  <td>{h.actions.length ? h.actions.map((x) => <div key={x.id}>{x.title}{x.status === 'done' ? ' (done)' : ''}</div>) : 'None'}</td>
                  <td>{h.actions.map((x) => <div key={x.id}>{x.owner || 'No owner'}{x.due_on ? `, ${day(x.due_on)}` : ''}</div>)}</td>
                  <td className={k.score}>{score(h.after_likelihood, h.after_severity)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <p className="small muted" style={{ margin: 0 }}>Risk = likelihood (1 rare to 5 almost certain) x severity (1 negligible to 5 fatal). Low 1 to 4, medium 5 to 9, high 10 to 14, critical 15 to 25.</p>

        <div className={k.signoff}>
          <div>Assessed by: {a.assessor || ''}<br />Date: {day(a.assessed_on)}</div>
          <div>Approved by: {a.approved_by || ''}<br />Date: {a.approved_at ? day(a.approved_at) : ''}</div>
          <div>Last reviewed: {a.last_reviewed_on ? day(a.last_reviewed_on) : ''}<br />Next review: {day(a.next_review_on)}</div>
        </div>

        {showReaders && a.readers.length > 0 && (
          <div className={k.sheetWrap}>
            <table className={k.form}>
              <thead><tr><th>Read and understood by</th><th>Acknowledged</th></tr></thead>
              <tbody>
                {a.readers.map((r) => <tr key={r.id}><td>{r.name}</td><td>{r.current ? when(r.acknowledged_at) : 'Not yet'}</td></tr>)}
              </tbody>
            </table>
          </div>
        )}
      </div>
    </div>
  );
}

import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { GovPage, Loading, Person, PersonSelect, Pill, Stat, confirmDelete, day, useRpc, when, openRow, ListFilter, hasText } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Incidents() {
  return <AppShell><IncidentsApp /></AppShell>;
}

type Tone = 'good' | 'warn' | 'bad' | 'info' | 'muted';
type RegState = 'not_required' | 'notified' | 'overdue' | 'due' | 'no_deadline';
type Incident = {
  id: string; ref: number; code: string; title: string; kind: string; severity: number; status: string; personal_data: boolean;
  occurred_at: string | null; detected_at: string; reported_at: string; reported_by: string | null; reporter: string | null;
  owner_id: string | null; owner: string | null; description: string; immediate_actions: string; impact: string; root_cause: string;
  lessons_learned: string; closure_note: string; risk_id: string | null; risk: string | null;
  regulator_required: boolean; regulator_name: string; regulator_due_at: string | null; regulator_notified_at: string | null; regulator_ref: string;
  regulator_state: RegState; resolved_at: string | null; closed_at: string | null; updated_at: string;
  mine: boolean; owned: boolean; can_edit: boolean; updates: number;
};
type Entry = { id: string; kind: 'note' | 'action' | 'status'; body: string; to_status: string | null; due_on: string | null; done_at: string | null; by: string | null; mine: boolean; created_at: string };
type Risk = { id: string; ref: number; title: string; status: string };
type Stats = { open: number; serious_open: number; regulator_due: number; regulator_overdue: number; resolved_12m: number; avg_resolve_hours: number | null };
type Data = { can_manage: boolean; incidents: Incident[]; stats: Stats; people: Person[]; risks: Risk[] };
type Detail = { incident: Incident; events: Entry[] };

const KIND: Record<string, string> = {
  data_breach: 'Data breach', it_outage: 'IT outage', injury: 'Injury', fraud: 'Fraud', customer_harm: 'Customer harm',
  environmental: 'Environmental', other: 'Other', security: 'Security', safety: 'Health and safety'
};
const NEW_KINDS = ['data_breach', 'it_outage', 'injury', 'fraud', 'customer_harm', 'environmental', 'other'];
const SEVERITY: Record<number, { label: string; hint: string; tone: Tone }> = {
  1: { label: '1 Critical', hint: 'Serious harm, major breach or the business stops', tone: 'bad' },
  2: { label: '2 High', hint: 'Real harm or loss, many people or customers affected', tone: 'bad' },
  3: { label: '3 Medium', hint: 'Contained harm, a few people affected', tone: 'warn' },
  4: { label: '4 Low', hint: 'Near miss or minor, no lasting harm', tone: 'muted' }
};
const STATUS: Record<string, { label: string; tone: Tone }> = {
  open: { label: 'Open', tone: 'warn' },
  investigating: { label: 'Investigating', tone: 'info' },
  contained: { label: 'Contained', tone: 'info' },
  resolved: { label: 'Resolved', tone: 'good' },
  closed: { label: 'Closed', tone: 'muted' }
};
const REG: Record<RegState, { label: string; tone: Tone }> = {
  not_required: { label: 'Not required', tone: 'muted' },
  notified: { label: 'Regulator told', tone: 'good' },
  overdue: { label: 'Regulator notice late', tone: 'bad' },
  due: { label: 'Regulator notice due', tone: 'warn' },
  no_deadline: { label: 'Regulator notice, no deadline', tone: 'warn' }
};
const TITLE = 'Incident log';
const LINE = 'Report anything that went wrong: a data breach, an outage, an injury, fraud or harm to a customer. Managers investigate and close each one.';
const ACTIVE = ['open', 'investigating', 'contained'];

// datetime-local works in local time; the database keeps UTC
const toLocal = (v?: string | null) => {
  if (!v) return '';
  const d = new Date(v);
  return new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
};
const nowLocal = () => toLocal(new Date().toISOString());
const fromLocal = (v: string) => (v ? new Date(v).toISOString() : null);

const hoursText = (h: number | null) => {
  if (h === null || h === undefined) return '-';
  if (h < 48) return `${Math.round(h * 10) / 10} h`;
  return `${Math.round((h / 24) * 10) / 10} days`;
};
const timeLeft = (v: string | null) => {
  if (!v) return 'No deadline set';
  const h = (new Date(v).getTime() - Date.now()) / 3600000;
  if (h < 0) return `${Math.round(-h)} h late`;
  return h < 48 ? `${Math.round(h)} h left` : `${Math.round(h / 24)} days left`;
};

type View = 'active' | 'serious' | 'regulator' | 'mine' | 'done' | 'all';

function IncidentsApp() {
  const router = useRouter();
  const { data, error, reload } = useRpc<Data>('incident_log');
  const [openId, setOpenId] = useState<string | null>(null);
  const [reporting, setReporting] = useState(false);
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('active');
  const [kind, setKind] = useState('');

  useEffect(() => {
    if (typeof router.query.incident === 'string') setOpenId(router.query.incident);
    if (router.query.report === '1') setReporting(true);
  }, [router.query.incident, router.query.report]);

  const open = (id: string | null) => {
    setOpenId(id);
    router.replace({ pathname: '/dashboard/governance/incidents', query: id ? { incident: id } : {} }, undefined, { shallow: true });
  };

  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const list = data.incidents;
  const s = data.stats;
  const inView = (i: Incident, v: View) => v === 'all' ? true
    : v === 'active' ? ACTIVE.includes(i.status)
    : v === 'serious' ? ACTIVE.includes(i.status) && i.severity <= 2
    : v === 'regulator' ? ['due', 'overdue', 'no_deadline'].includes(i.regulator_state)
    : v === 'mine' ? i.mine || i.owned
    : !ACTIVE.includes(i.status);
  const matching = list.filter((i) => (!kind || i.kind === kind) && hasText(q, i.code, i.title, i.description, i.reporter, i.owner, KIND[i.kind]));
  const shown = matching.filter((i) => inView(i, view));
  const viewCount = (v: View) => matching.filter((i) => inView(i, v)).length;
  const current = list.find((i) => i.id === openId) || null;
  const kindsUsed = Array.from(new Set([...NEW_KINDS, ...list.map((i) => i.kind)]));

  return (
    <GovPage title={TITLE} line={LINE} actions={<button className="primary" onClick={() => setReporting(true)}>Report an incident</button>}>
      <div className="stats">
        <Stat label="Open incidents" value={s.open} tone={s.open ? 'warn' : 'good'} note={data.can_manage ? 'Open, investigating or contained' : 'That you reported or own'} />
        <Stat label="Severity 1 or 2 open" value={s.serious_open} tone={s.serious_open ? 'bad' : 'good'} note="Critical and high" />
        <Stat label="Regulator notices due" value={s.regulator_due} tone={s.regulator_overdue ? 'bad' : s.regulator_due ? 'warn' : 'good'}
          note={s.regulator_overdue ? `${s.regulator_overdue} late` : 'Data breaches: 72 hours from detection'} />
        <Stat label="Average time to resolve" value={hoursText(s.avg_resolve_hours)} note={`From detection, ${s.resolved_12m} resolved in 12 months`} />
      </div>

      <div className="card table-wrap">
        {list.length === 0 ? (
          <EmptyState icon="warn" title="No incidents reported" line="When something goes wrong, report it here straight away. A manager is told and the clock for any regulator notice starts."
            action={{ label: 'Report an incident', onClick: () => setReporting(true) }} />
        ) : (
          <>
            <ListFilter<View> q={q} onQ={setQ} placeholder="Search by reference, title or person" value={view} onChange={setView} shown={shown.length} noun="incidents"
              options={[
                { value: 'active', label: `Active (${viewCount('active')})` },
                { value: 'serious', label: `Severity 1-2 (${viewCount('serious')})` },
                { value: 'regulator', label: `Regulator (${viewCount('regulator')})` },
                ...(data.can_manage ? [{ value: 'mine' as View, label: `Mine (${viewCount('mine')})` }] : []),
                { value: 'done', label: `Resolved (${viewCount('done')})` },
                { value: 'all', label: `All (${viewCount('all')})` }
              ]} />
            <div className="report-filters">
              <label className="sr-only" htmlFor="incident-kind">Kind</label>
              <select id="incident-kind" value={kind} onChange={(e) => setKind(e.target.value)}>
                <option value="">Every kind</option>
                {kindsUsed.map((k) => <option key={k} value={k}>{KIND[k] || k}</option>)}
              </select>
            </div>
            {shown.length === 0 ? (
              <EmptyState compact icon="warn" title="No incidents match" line="Try another search or filter."
                action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); setKind(''); } }} />
            ) : (
              <table>
                <thead><tr><th>Ref</th><th>Incident</th><th>Severity</th><th>Detected</th><th>Owner</th><th>Regulator</th><th>Status</th></tr></thead>
                <tbody>
                  {shown.map((i) => (
                    <tr key={i.id} {...openRow(() => open(i.id))}>
                      <td><span className={g.chipRef}>{i.code}</span></td>
                      <td className="wrap"><strong>{i.title}</strong><div className="muted small">{KIND[i.kind] || i.kind}{i.reporter ? ` · reported by ${i.reporter}` : ''}</div></td>
                      <td><Pill tone={SEVERITY[i.severity].tone}>{SEVERITY[i.severity].label}</Pill></td>
                      <td>{day(i.detected_at)}</td>
                      <td>{i.owner || <span className="muted">No one yet</span>}</td>
                      <td>{i.regulator_state === 'not_required' ? <span className="muted">-</span>
                        : <><Pill tone={REG[i.regulator_state].tone}>{REG[i.regulator_state].label}</Pill>
                          {(i.regulator_state === 'due' || i.regulator_state === 'overdue') && <div className="muted small">{timeLeft(i.regulator_due_at)}</div>}</>}</td>
                      <td><Pill tone={STATUS[i.status].tone}>{STATUS[i.status].label}</Pill></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </>
        )}
      </div>

      <Drawer open={!!openId} width={640} onClose={() => open(null)}
        title={current ? `${current.code}: ${current.title}` : 'Incident'}
        subtitle={current ? `${KIND[current.kind] || current.kind} · severity ${current.severity} · detected ${when(current.detected_at)}` : ''}>
        {openId && <IncidentDetail id={openId} data={data} onChanged={reload} onDeleted={() => { open(null); reload(); }} />}
      </Drawer>

      {reporting && <ReportForm onClose={() => setReporting(false)} onSaved={(id) => { setReporting(false); reload(); open(id); }} />}
    </GovPage>
  );
}

// ============================================================ detail, timeline and add update
function IncidentDetail({ id, data, onChanged, onDeleted }: { id: string; data: Data; onChanged: () => void; onDeleted: () => void }) {
  const [detail, setDetail] = useState<Detail | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setDetail(await rpc<Detail>('grc', 'incident_detail', { p_id: id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { setDetail(null); load(); }, [load]);

  if (error) return <ErrorNotice title="This incident didn’t load" message={error} onRetry={load} />;
  if (!detail) return <p className="muted" role="status">Loading…</p>;
  const i = detail.incident;
  const changed = () => { load(); onChanged(); };
  const canUpdate = data.can_manage || ((i.mine || i.owned) && i.status !== 'closed');
  const canAct = data.can_manage || i.owned;

  const toggle = (e: Entry) => run(async () => {
    try { await rpc('grc', 'set_incident_action_done', { p_event: e.id, p_done: !e.done_at }); changed(); } catch (err: any) { toast.error('Couldn’t update the action', { detail: err.message }); }
  });
  const removeEvent = (e: Entry) => {
    if (!confirmDelete('this timeline entry')) return;
    run(async () => {
      try { await rpc('grc', 'delete_incident_record', { p_kind: 'event', p_id: e.id }); toast.success('Entry deleted'); changed(); } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };

  return (
    <div>
      <div className={g.section}>
        <h4>What happened<span className={g.actions}><Pill tone={SEVERITY[i.severity].tone}>{SEVERITY[i.severity].label}</Pill><Pill tone={STATUS[i.status].tone}>{STATUS[i.status].label}</Pill></span></h4>
        <p className={g.text}>{i.description}</p>
        {i.immediate_actions && <><strong className="small">Immediate actions</strong><p className={g.text}>{i.immediate_actions}</p></>}
        <dl className={g.kv}>
          <div><dt>Occurred</dt><dd>{i.occurred_at ? when(i.occurred_at) : 'Not known'}</dd></div>
          <div><dt>Detected</dt><dd>{when(i.detected_at)}</dd></div>
          <div><dt>Reported</dt><dd>{when(i.reported_at)}{i.reporter ? `, ${i.reporter}` : ''}</dd></div>
          <div><dt>Owner</dt><dd>{i.owner || 'No one yet'}</dd></div>
          <div><dt>Personal data involved</dt><dd>{i.personal_data ? 'Yes' : 'No'}</dd></div>
          {i.risk && <div><dt>Linked risk</dt><dd><Link href="/dashboard/governance/risks">{i.risk}</Link></dd></div>}
          {i.resolved_at && <div><dt>Resolved</dt><dd>{when(i.resolved_at)}</dd></div>}
          {i.closed_at && <div><dt>Closed</dt><dd>{when(i.closed_at)}</dd></div>}
        </dl>
        {i.can_edit && <div className="form-actions"><button className="small" onClick={() => setEditing(true)}>{data.can_manage ? 'Edit and manage' : 'Edit my report'}</button></div>}
      </div>

      {(i.regulator_required || data.can_manage) && (
        <div className={g.section}>
          <h4>Regulator notification<Pill tone={REG[i.regulator_state].tone}>{REG[i.regulator_state].label}</Pill></h4>
          {i.regulator_required ? (
            <dl className={g.kv}>
              {i.regulator_name && <div><dt>Regulator</dt><dd>{i.regulator_name}</dd></div>}
              <div><dt>Deadline</dt><dd>{i.regulator_due_at ? `${when(i.regulator_due_at)}${i.regulator_state === 'due' || i.regulator_state === 'overdue' ? ` (${timeLeft(i.regulator_due_at)})` : ''}` : 'Not set'}</dd></div>
              <div><dt>Notified</dt><dd>{i.regulator_notified_at ? when(i.regulator_notified_at) : 'Not yet'}</dd></div>
              {i.regulator_ref && <div><dt>Their reference</dt><dd>{i.regulator_ref}</dd></div>}
            </dl>
          ) : <span className="muted small">Not needed for this incident. Turn it on under Edit and manage if a regulator must be told.</span>}
          {i.kind === 'data_breach' && i.regulator_required && !i.regulator_notified_at && (
            <span className="muted small">Under GDPR a personal data breach goes to the supervisory authority within 72 hours of becoming aware of it, unless it is unlikely to put anyone at risk.</span>
          )}
        </div>
      )}

      {(data.can_manage || i.root_cause || i.lessons_learned || i.impact) && (
        <div className={g.section}>
          <h4>Investigation</h4>
          <dl className={g.kv}>
            <div><dt>Impact</dt><dd>{i.impact || '-'}</dd></div>
          </dl>
          <strong className="small">Root cause</strong>
          <p className={g.text}>{i.root_cause || 'Not written yet'}</p>
          <strong className="small">Lessons learned</strong>
          <p className={g.text}>{i.lessons_learned || 'Not written yet'}</p>
          {i.closure_note && <><strong className="small">Closing note</strong><p className={g.text}>{i.closure_note}</p></>}
        </div>
      )}

      <div className={g.section}>
        <h4>Timeline<span className="muted small">{detail.events.length} {detail.events.length === 1 ? 'entry' : 'entries'}</span></h4>
        {canUpdate && <AddUpdate incident={i} canManage={data.can_manage} canAct={canAct} onAdded={changed} />}
        {detail.events.length === 0 ? <span className="muted small">Nothing yet.</span> : (
          <ul className={g.list}>
            {detail.events.map((e) => (
              <li key={e.id}>
                <div className={g.grow}>
                  <span>
                    {e.kind === 'status' ? <Pill tone={e.to_status ? STATUS[e.to_status].tone : 'muted'}>{e.to_status ? STATUS[e.to_status].label : 'Status'}</Pill>
                      : e.kind === 'action' ? <Pill tone={e.done_at ? 'good' : 'warn'}>{e.done_at ? 'Action done' : 'Action'}</Pill> : <Pill tone="muted">Note</Pill>}{' '}
                    <span style={{ whiteSpace: 'pre-wrap' }}>{e.body}</span>
                  </span>
                  <span className="muted small">{e.by || 'Someone'}, {when(e.created_at)}{e.due_on ? ` · due ${day(e.due_on)}` : ''}{e.done_at ? ` · done ${day(e.done_at)}` : ''}</span>
                </div>
                <span className={g.actions}>
                  {e.kind === 'action' && canAct && <button className="small" disabled={busy} onClick={() => toggle(e)}>{e.done_at ? 'Not done' : 'Mark done'}</button>}
                  {data.can_manage && <button className="small" disabled={busy} onClick={() => removeEvent(e)} aria-label="Delete this entry">Delete</button>}
                </span>
              </li>
            ))}
          </ul>
        )}
      </div>

      {editing && <IncidentForm i={i} data={data} onClose={() => setEditing(false)} onSaved={() => { setEditing(false); changed(); }} onDeleted={() => { setEditing(false); onDeleted(); }} />}
    </div>
  );
}

function AddUpdate({ incident, canManage, canAct, onAdded }: { incident: Incident; canManage: boolean; canAct: boolean; onAdded: () => void }) {
  const [kind, setKind] = useState<'note' | 'action'>('note');
  const [body, setBody] = useState('');
  const [due, setDue] = useState('');
  const [status, setStatus] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => { setStatus(''); }, [incident.status]);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'add_incident_event', { p_id: incident.id, p_data: { kind, body, due_on: kind === 'action' ? due || null : null, status: status || null } });
        toast.success(status ? `Update added, now ${STATUS[status].label.toLowerCase()}` : kind === 'action' ? 'Action added' : 'Update added');
        setBody(''); setDue(''); setStatus(''); setError('');
        onAdded();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <form onSubmit={submit} className={g.fields} aria-label="Add update">
      <label>Add update
        <textarea required maxLength={2000} value={body} onChange={(e) => setBody(e.target.value)}
          placeholder={kind === 'action' ? 'For example: email every affected customer with what to do next' : 'What has happened since, what you found, who you spoke to'} />
      </label>
      {(canAct || canManage) && (
        <div className="form-grid">
          <label>Type
            <select value={kind} onChange={(e) => setKind(e.target.value as 'note' | 'action')}>
              <option value="note">Note</option>
              <option value="action">Action to do</option>
            </select>
          </label>
          {kind === 'action' && <label>Due by<input type="date" value={due} onChange={(e) => setDue(e.target.value)} /></label>}
          {canManage && (
            <label>Move status to
              <select value={status} onChange={(e) => setStatus(e.target.value)}>
                <option value="">Keep {STATUS[incident.status].label.toLowerCase()}</option>
                {Object.entries(STATUS).filter(([k]) => k !== incident.status).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}
              </select>
            </label>
          )}
        </div>
      )}
      {status === 'closed' && <span className="muted small">Closing needs a root cause, lessons learned and, if a regulator must be told, the date they were told.</span>}
      {error && <ErrorNotice message={error} />}
      <div className="form-actions"><button className="primary" disabled={busy}>Add update</button></div>
    </form>
  );
}

// ============================================================ report (anyone)
function ReportForm({ onClose, onSaved }: { onClose: () => void; onSaved: (id: string) => void }) {
  const [title, setTitle] = useState('');
  const [kind, setKind] = useState('other');
  const [severity, setSeverity] = useState(3);
  const [occurred, setOccurred] = useState('');
  const [detected, setDetected] = useState(nowLocal());
  const [description, setDescription] = useState('');
  const [actions, setActions] = useState('');
  const [personal, setPersonal] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const breach = kind === 'data_breach' || personal;

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('grc', 'report_incident', { p_data: {
          title, kind, severity, occurred_at: fromLocal(occurred), detected_at: fromLocal(detected), description, immediate_actions: actions, personal_data: personal
        } });
        toast.success('Incident reported', { detail: 'A manager has been told.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title="Report an incident" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Short title<input required maxLength={200} value={title} onChange={(e) => setTitle(e.target.value)} placeholder="For example: laptop with customer data stolen" /></label>
        <div className="form-grid">
          <label>Kind<select value={kind} onChange={(e) => setKind(e.target.value)}>{NEW_KINDS.map((k) => <option key={k} value={k}>{KIND[k]}</option>)}</select></label>
          <label>Severity
            <select value={severity} onChange={(e) => setSeverity(Number(e.target.value))}>
              {[1, 2, 3, 4].map((n) => <option key={n} value={n}>{SEVERITY[n].label}</option>)}
            </select>
            <span className="muted small">{SEVERITY[severity].hint}</span>
          </label>
          <label>When it happened<input type="datetime-local" max={nowLocal()} value={occurred} onChange={(e) => setOccurred(e.target.value)} />
            <span className="muted small">Leave empty if you don’t know</span></label>
          <label>When it was noticed<input type="datetime-local" required max={nowLocal()} value={detected} onChange={(e) => setDetected(e.target.value)} /></label>
        </div>
        <label>What happened<textarea required maxLength={4000} value={description} onChange={(e) => setDescription(e.target.value)}
          placeholder="What, where, who was affected and how you found out" /></label>
        <label>What has been done so far<textarea maxLength={4000} value={actions} onChange={(e) => setActions(e.target.value)}
          placeholder="For example: first aid given, area closed off, passwords reset" /></label>
        {kind !== 'data_breach' && <label className={g.check}><input type="checkbox" checked={personal} onChange={(e) => setPersonal(e.target.checked)} /> Personal data about customers or staff may have been exposed</label>}
        {breach && <span className="muted small">Personal data is involved, so a regulator may need to be told within 72 hours of it being noticed. A manager decides.</span>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Report</button></div>
      </form>
    </Modal>
  );
}

// ============================================================ edit (reporter while open, managers always)
function IncidentForm({ i, data, onClose, onSaved, onDeleted }: { i: Incident; data: Data; onClose: () => void; onSaved: () => void; onDeleted: () => void }) {
  const m = data.can_manage;
  const [f, setF] = useState({
    title: i.title, kind: i.kind, severity: i.severity, occurred: toLocal(i.occurred_at), detected: toLocal(i.detected_at),
    description: i.description, immediate_actions: i.immediate_actions, personal_data: i.personal_data,
    owner_id: i.owner_id || '', risk_id: i.risk_id || '', status: i.status, impact: i.impact, root_cause: i.root_cause,
    lessons_learned: i.lessons_learned, closure_note: i.closure_note, regulator_required: i.regulator_required,
    regulator_name: i.regulator_name, regulator_due: toLocal(i.regulator_due_at), regulator_notified: toLocal(i.regulator_notified_at), regulator_ref: i.regulator_ref
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = <K extends keyof typeof f>(k: K, v: (typeof f)[K]) => setF((x) => ({ ...x, [k]: v }));
  const canDelete = m || (i.mine && i.status === 'open' && !i.owner_id);
  const kinds = NEW_KINDS.includes(i.kind) ? NEW_KINDS : [i.kind, ...NEW_KINDS];

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const base = { title: f.title, kind: f.kind, severity: f.severity, occurred_at: fromLocal(f.occurred), detected_at: fromLocal(f.detected),
          description: f.description, immediate_actions: f.immediate_actions, personal_data: f.personal_data };
        const extra = m ? {
          owner_id: f.owner_id || null, risk_id: f.risk_id || null, status: f.status, impact: f.impact, root_cause: f.root_cause,
          lessons_learned: f.lessons_learned, closure_note: f.closure_note, regulator_required: f.regulator_required, regulator_name: f.regulator_name,
          regulator_due_at: fromLocal(f.regulator_due), regulator_notified_at: fromLocal(f.regulator_notified), regulator_ref: f.regulator_ref
        } : {};
        await rpc('grc', 'save_incident', { p_id: i.id, p_data: { ...base, ...extra } });
        toast.success('Saved');
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!confirmDelete(`${i.code} and its timeline`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_incident_record', { p_kind: 'incident', p_id: i.id }); toast.success('Incident deleted'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={`${m ? 'Manage' : 'Edit'} ${i.code}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Short title<input required maxLength={200} value={f.title} onChange={(e) => set('title', e.target.value)} /></label>
        <div className="form-grid">
          <label>Kind<select value={f.kind} onChange={(e) => set('kind', e.target.value)}>{kinds.map((k) => <option key={k} value={k}>{KIND[k] || k}</option>)}</select></label>
          <label>Severity<select value={f.severity} onChange={(e) => set('severity', Number(e.target.value))}>{[1, 2, 3, 4].map((n) => <option key={n} value={n}>{SEVERITY[n].label}</option>)}</select></label>
          <label>When it happened<input type="datetime-local" value={f.occurred} onChange={(e) => set('occurred', e.target.value)} /></label>
          <label>When it was noticed<input type="datetime-local" required value={f.detected} onChange={(e) => set('detected', e.target.value)} /></label>
        </div>
        <label>What happened<textarea required maxLength={4000} value={f.description} onChange={(e) => set('description', e.target.value)} /></label>
        <label>Immediate actions<textarea maxLength={4000} value={f.immediate_actions} onChange={(e) => set('immediate_actions', e.target.value)} /></label>
        <label className={g.check}><input type="checkbox" checked={f.personal_data} onChange={(e) => set('personal_data', e.target.checked)} /> Personal data involved</label>

        {m && (
          <>
            <div className="form-grid">
              <label>Status<select value={f.status} onChange={(e) => set('status', e.target.value)}>{Object.entries(STATUS).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}</select></label>
              <PersonSelect people={data.people} value={f.owner_id} onChange={(v) => set('owner_id', v)} />
              <label>Linked risk
                <select value={f.risk_id} onChange={(e) => set('risk_id', e.target.value)}>
                  <option value="">None</option>
                  {data.risks.map((r) => <option key={r.id} value={r.id}>R-{r.ref} {r.title}</option>)}
                </select>
              </label>
            </div>
            <label>Impact<textarea maxLength={2000} value={f.impact} onChange={(e) => set('impact', e.target.value)} placeholder="Who or what was affected, for how long, and any cost" /></label>
            <label>Root cause<textarea maxLength={2000} value={f.root_cause} onChange={(e) => set('root_cause', e.target.value)} placeholder="Why it happened, not only what happened" /></label>
            <label>Lessons learned<textarea maxLength={4000} value={f.lessons_learned} onChange={(e) => set('lessons_learned', e.target.value)} placeholder="What changes so it doesn’t happen again" /></label>

            <fieldset className={g.fields}>
              <legend>Regulator notification</legend>
              <label className={g.check}><input type="checkbox" checked={f.regulator_required} onChange={(e) => set('regulator_required', e.target.checked)} /> A regulator must be told</label>
              {f.regulator_required && (
                <div className="form-grid">
                  <label>Regulator<input maxLength={200} value={f.regulator_name} onChange={(e) => set('regulator_name', e.target.value)} placeholder="For example: the data protection authority" /></label>
                  <label>Deadline<input type="datetime-local" value={f.regulator_due} onChange={(e) => set('regulator_due', e.target.value)} />
                    {(f.kind === 'data_breach' || f.personal_data) && !f.regulator_due && <span className="muted small">Leave empty for 72 hours from detection</span>}</label>
                  <label>Notified on<input type="datetime-local" max={nowLocal()} value={f.regulator_notified} onChange={(e) => set('regulator_notified', e.target.value)} /></label>
                  <label>Their reference<input maxLength={200} value={f.regulator_ref} onChange={(e) => set('regulator_ref', e.target.value)} /></label>
                </div>
              )}
            </fieldset>
            {f.status === 'closed' && <label>Closing note<textarea maxLength={2000} value={f.closure_note} onChange={(e) => set('closure_note', e.target.value)} /></label>}
          </>
        )}
        {!m && <span className="muted small">You can correct your report until a manager starts on it. After that, add an update instead.</span>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {canDelete && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>{m ? 'Delete' : 'Withdraw report'}</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

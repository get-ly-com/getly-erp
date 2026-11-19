import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, MouseEvent, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { celebrate } from '@/components/Celebrate';
import { openFile } from '@/components/DocsUi';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import EvidenceForm, { EvidencePayload } from '@/components/GovEvidence';
import { Card, GovPage, Loading, Person, PersonSelect, Pill, SEVERITY, Stat, Tabs, confirmDelete, day, dueText, todayIso, useRpc, when, openRow, ListFilter, hasText } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Audits() {
  return <AppShell><AuditsApp /></AppShell>;
}

type AuditRow = {
  id: string; ref: number; title: string; kind: string; auditor: string; lead: string | null; status: string; starts_on: string | null; ends_on: string | null;
  period_start: string | null; period_end: string | null; framework: string | null; requests: number; requests_done: number; requests_late: number; findings_open: number;
};
type ListData = {
  audits: AuditRow[];
  findings: { id: string; audit_id: string; audit: string; ref: number; title: string; severity: string; status: string; owner: string | null; due_on: string | null }[];
  frameworks: { id: string; name: string }[]; people: Person[];
};
type Request = {
  id: string; ref: number; title: string; details: string; owner_id: string | null; owner: string | null; due_on: string | null; status: string;
  control_id: string | null; control: string | null; response: string; auditor_note: string; submitted_at: string | null; accepted_at: string | null;
  files: { id: string; title: string; url: string | null; file_name: string | null; file_path: string | null; evidence_id: string | null; created_at: string }[];
};
type Finding = {
  id: string; ref: number; title: string; detail: string; severity: string; root_cause: string; action_plan: string; owner_id: string | null; owner: string | null;
  due_on: string | null; status: string; control_id: string | null; control: string | null; retest_on: string | null; retest_result: string | null; retest_note: string; closed_at: string | null;
};
type Detail = {
  audit: AuditRow & { framework_id: string | null; lead_id: string | null; scope: string; conclusion: string };
  requests: Request[]; findings: Finding[];
  links: { id: string; label: string; expires_on: string; revoked: boolean; active: boolean; opened: number; last_opened_at: string | null; created_at: string }[];
  controls: { id: string; ref: number; title: string }[];
  evidence: { id: string; title: string; control: string; kind: string; collected_on: string }[];
  people: Person[]; frameworks: { id: string; name: string }[];
};

const STAGE: Record<string, { label: string; tone: 'info' | 'warn' | 'good' | 'muted' }> = {
  planning: { label: 'Planning', tone: 'info' }, fieldwork: { label: 'Fieldwork', tone: 'warn' }, reporting: { label: 'Reporting', tone: 'warn' }, closed: { label: 'Closed', tone: 'muted' }
};
const REQ: Record<string, { label: string; tone: 'info' | 'warn' | 'good' | 'bad' | 'muted' }> = {
  open: { label: 'To do', tone: 'info' }, submitted: { label: 'With the auditor', tone: 'warn' }, accepted: { label: 'Accepted', tone: 'good' }, returned: { label: 'Sent back', tone: 'bad' }
};
const FSTATUS: Record<string, string> = { open: 'Open', in_progress: 'Being fixed', retest: 'Ready for re-test', closed: 'Closed' };
const TITLE = 'Audits';
const LINE = 'Internal and external audits: what the auditor asked for, who is getting it, what they found and how it is being fixed.';

function AuditsApp() {
  const router = useRouter();
  const id = typeof router.query.id === 'string' ? router.query.id : '';
  return id ? <AuditView id={id} /> : <AuditList />;
}

function AuditList() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<ListData>('audits');
  const [creating, setCreating] = useState(false);
  const [q, setQ] = useState('');
  const [view, setView] = useState<'running' | 'closed' | 'all'>('running');
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const matching = data.audits.filter((a) => hasText(q, a.title, a.auditor, a.framework, a.lead));
  const inView = (a: (typeof data.audits)[number], v: string) => v === 'all' || (v === 'closed' ? a.status === 'closed' : a.status !== 'closed');
  const shownAudits = matching.filter((a) => inView(a, view));
  const viewCount = (v: string) => matching.filter((a) => inView(a, v)).length;
  const running = data.audits.filter((a) => a.status !== 'closed');
  const late = data.audits.reduce((n, a) => n + Number(a.requests_late), 0);

  return (
    <GovPage title={TITLE} line={LINE} actions={canEdit ? <button className="primary" onClick={() => setCreating(true)}>New audit</button> : undefined}>
      <div className="stats">
        <Stat label="In progress" value={running.length} note={running[0]?.title || 'No audit running'} />
        <Stat label="Requests late" value={late} tone={late ? 'bad' : 'good'} note="Past the date the auditor asked for" />
        <Stat label="Open findings" value={data.findings.length} tone={data.findings.length ? 'warn' : 'good'} note={`${data.findings.filter((f) => ['high', 'critical'].includes(f.severity)).length} high or critical`} />
        <Stat label="Waiting for re-test" value={data.findings.filter((f) => f.status === 'retest').length} note="Fixed, ready to check again" />
      </div>

      <div className="card table-wrap">
        {data.audits.length === 0 ? (
          <EmptyState icon="check" title="No audits yet" line="Plan an internal audit, or set up the list of requests from your external auditor." action={canEdit ? { label: 'New audit', onClick: () => setCreating(true) } : undefined} />
        ) : (
          <>
          <ListFilter<'running' | 'closed' | 'all'> q={q} onQ={setQ} placeholder="Search audits" value={view} onChange={setView} shown={shownAudits.length} noun="audits"
            options={[{ value: 'running', label: `In progress (${viewCount('running')})` }, { value: 'closed', label: `Closed (${viewCount('closed')})` }, { value: 'all', label: `All (${viewCount('all')})` }]} />
          {shownAudits.length === 0 ? <EmptyState compact icon="search" title="No audits match" line="Try another search or show all audits." action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); } }} /> : (
          <table>
            <thead><tr><th>Audit</th><th className={g.phoneHide}>Auditor</th><th className={g.phoneHide}>Dates</th><th>Requests</th><th className={`num ${g.phoneHide}`}>Findings</th><th>Stage</th></tr></thead>
            <tbody>
              {shownAudits.map((a) => (
                <tr key={a.id} {...openRow(() => router.push(`/saas/governance/audits?id=${a.id}`))}>
                  <td className="wrap"><strong>{a.title}</strong><div className="muted small">{a.kind === 'external' ? 'External' : 'Internal'}{a.framework ? ` · ${a.framework}` : ''}{a.period_start ? ` · covers ${day(a.period_start)} to ${day(a.period_end)}` : ''}</div></td>
                  <td className={g.phoneHide}>{a.auditor || '-'}{a.lead && <div className="muted small">Lead: {a.lead}</div>}</td>
                  <td className={g.phoneHide}>{a.starts_on ? `${day(a.starts_on)} to ${day(a.ends_on)}` : '-'}</td>
                  <td>{a.requests_done} of {a.requests} done{Number(a.requests_late) > 0 && <div className={`small ${g.bad}`}>{a.requests_late} late</div>}</td>
                  <td className={`num ${g.phoneHide}`}>{a.findings_open}</td>
                  <td><Pill tone={STAGE[a.status].tone}>{STAGE[a.status].label}</Pill></td>
                </tr>
              ))}
            </tbody>
          </table>
          )}
          </>
        )}
      </div>

      {data.findings.length > 0 && (
        <Card title="Open findings across audits">
          <ul className={g.list}>
            {data.findings.map((f) => (
              <li key={f.id}>
                <div className={g.grow}><Link href={`/saas/governance/audits?id=${f.audit_id}&tab=findings`}>{f.title}</Link><span className="muted small">{f.audit} · {FSTATUS[f.status]} · {f.owner || 'No owner'} · {dueText(f.due_on)}</span></div>
                <Pill tone={SEVERITY[f.severity].tone}>{SEVERITY[f.severity].label}</Pill>
              </li>
            ))}
          </ul>
        </Card>
      )}

      {creating && <AuditForm audit={null} people={data.people} frameworks={data.frameworks} onClose={() => setCreating(false)} onSaved={(id) => { setCreating(false); router.push(`/saas/governance/audits?id=${id}`); }} />}
    </GovPage>
  );
}

type Tab = 'requests' | 'findings' | 'access';

function AuditView({ id }: { id: string }) {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const isManager = !!account?.isManager;
  const { data, error, reload } = useRpc<Detail>('audit_detail', { p_audit: id }, [id]);
  const [tab, setTab] = useState<Tab>(router.query.tab === 'findings' ? 'findings' : 'requests');
  const [editing, setEditing] = useState(false);
  const [request, setRequest] = useState<Request | 'new' | null>(null);
  const [finding, setFinding] = useState<Finding | 'new' | null>(null);
  const [openReq, setOpenReq] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  if (!data) return <Loading title="Audit" line={LINE} error={error} onRetry={reload} />;
  const a = data.audit;
  const r = data.requests.find((x) => x.id === openReq) || null;
  const removeAudit = () => {
    if (!confirmDelete(`${a.title} with its requests and findings`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_record', { p_kind: 'audit', p_id: a.id }); toast.success('Audit deleted'); router.push('/saas/governance/audits'); } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };

  return (
    <GovPage title={a.title} line={`${a.kind === 'external' ? 'External' : 'Internal'} audit${a.auditor ? ` by ${a.auditor}` : ''}${a.period_start ? `, covering ${day(a.period_start)} to ${day(a.period_end)}` : ''}.`}
      actions={<>
        <Link href="/saas/governance/audits" className="button">All audits</Link>
        {canEdit && <button onClick={() => setEditing(true)}>Edit</button>}
        {isManager && <button className="ghost" disabled={busy} onClick={removeAudit}>Delete</button>}
      </>}>
      <div className="stats">
        <Stat label="Stage" value={STAGE[a.status].label} note={a.starts_on ? `${day(a.starts_on)} to ${day(a.ends_on)}` : 'No dates yet'} />
        <Stat label="Requests" value={`${data.requests.filter((x) => x.status === 'accepted').length} of ${data.requests.length}`} note="Accepted by the auditor" />
        <Stat label="Late" value={data.requests.filter((x) => ['open', 'returned'].includes(x.status) && x.due_on && x.due_on < todayIso()).length} tone={data.requests.some((x) => ['open', 'returned'].includes(x.status) && x.due_on && x.due_on < todayIso()) ? 'bad' : 'good'} note="Requests past their date" />
        <Stat label="Open findings" value={data.findings.filter((f) => f.status !== 'closed').length} note={`${data.findings.filter((f) => f.status === 'closed').length} closed`} />
      </div>

      {(a.scope || a.conclusion) && (
        <div className={g.grid2}>
          {a.scope && <Card title="Scope"><p className={g.text}>{a.scope}</p></Card>}
          {a.conclusion && <Card title="Conclusion"><p className={g.text}>{a.conclusion}</p></Card>}
        </div>
      )}

      <Tabs<Tab> value={tab} onChange={setTab} options={[
        { id: 'requests', label: `Requests (${data.requests.length})` },
        { id: 'findings', label: `Findings (${data.findings.length})` },
        ...(isManager ? [{ id: 'access' as Tab, label: 'Auditor access' }] : [])
      ]} />

      {tab === 'requests' && (
        <div className="card table-wrap">
          <div className="report-filters" style={{ justifyContent: 'space-between' }}>
            <span className="muted small">The list of what the auditor asked for (sometimes called PBC, prepared by client).</span>
            {canEdit && <button className="small primary" onClick={() => setRequest('new')}>Add request</button>}
          </div>
          {data.requests.length === 0 ? <EmptyState compact icon="inbox" title="No requests yet" line="Add each item the auditor asks for, with who will get it and by when." /> : (
            <table>
              <thead><tr><th>#</th><th>Request</th><th>Owner</th><th>Due</th><th className="num">Files</th><th>Status</th></tr></thead>
              <tbody>
                {data.requests.map((x) => {
                  const late = ['open', 'returned'].includes(x.status) && x.due_on && x.due_on < todayIso();
                  return (
                    <tr key={x.id} {...openRow(() => setOpenReq(x.id))}>
                      <td className="num">{x.ref}</td>
                      <td className="wrap"><strong>{x.title}</strong>{x.control && <div className="muted small">Control: {x.control}</div>}</td>
                      <td>{x.owner || <span className="muted">No owner</span>}</td>
                      <td>{x.due_on ? <>{day(x.due_on)}{late && <div className={`small ${g.bad}`}>{dueText(x.due_on)}</div>}</> : '-'}</td>
                      <td className="num">{x.files.length}</td>
                      <td><Pill tone={REQ[x.status].tone}>{REQ[x.status].label}</Pill></td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          )}
        </div>
      )}

      {tab === 'findings' && (
        <div className="card table-wrap">
          <div className="report-filters" style={{ justifyContent: 'flex-end' }}>
            {canEdit && <button className="small primary" onClick={() => setFinding('new')}>Add finding</button>}
          </div>
          {data.findings.length === 0 ? <EmptyState compact tone="done" icon="check" title="No findings" line="Nothing wrong found so far." /> : (
            <table>
              <thead><tr><th>#</th><th>Finding</th><th>Severity</th><th>Owner</th><th>Due</th><th>Status</th></tr></thead>
              <tbody>
                {data.findings.map((f) => (
                  <tr key={f.id} {...openRow(() => setFinding(f))}>
                    <td className="num">{f.ref}</td>
                    <td className="wrap"><strong>{f.title}</strong>{f.action_plan && <div className="muted small">Plan: {f.action_plan}</div>}</td>
                    <td><Pill tone={SEVERITY[f.severity].tone}>{SEVERITY[f.severity].label}</Pill></td>
                    <td>{f.owner || <span className="muted">No owner</span>}</td>
                    <td>{f.status === 'closed' ? '-' : <>{day(f.due_on)}{f.due_on && f.due_on < todayIso() && <div className={`small ${g.bad}`}>{dueText(f.due_on)}</div>}</>}</td>
                    <td><Pill tone={f.status === 'closed' ? 'good' : f.status === 'retest' ? 'info' : 'warn'}>{FSTATUS[f.status]}</Pill>{f.retest_result === 'fail' && f.status !== 'closed' && <div className={`small ${g.bad}`}>Re-test failed</div>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {tab === 'access' && isManager && <GuestLinks audit={a.id} links={data.links} onChanged={reload} />}

      <Drawer open={!!r} title={r ? `${r.ref}. ${r.title}` : ''} subtitle={r ? `${REQ[r.status].label} · ${r.owner || 'No owner'} · due ${day(r.due_on)}` : ''} width={600} onClose={() => setOpenReq(null)}
        footer={r && canEdit ? <button onClick={() => setRequest(r)}>Edit</button> : undefined}>
        {r && <RequestDetail request={r} evidence={data.evidence} canEdit={canEdit} onChanged={reload} />}
      </Drawer>

      {editing && <AuditForm audit={a} people={data.people} frameworks={data.frameworks} onClose={() => setEditing(false)} onSaved={() => { setEditing(false); reload(); }} />}
      {request && <RequestForm audit={a.id} request={request === 'new' ? null : request} people={data.people} controls={data.controls} onClose={() => setRequest(null)} onSaved={() => { setRequest(null); reload(); }} />}
      {finding && <FindingForm audit={a.id} finding={finding === 'new' ? null : finding} people={data.people} controls={data.controls} onClose={() => setFinding(null)} onSaved={() => { setFinding(null); reload(); }} />}
    </GovPage>
  );
}

function RequestDetail({ request, evidence, canEdit, onChanged }: { request: Request; evidence: Detail['evidence']; canEdit: boolean; onChanged: () => void }) {
  const [adding, setAdding] = useState(false);
  const [picking, setPicking] = useState(false);
  const [note, setNote] = useState('');
  const [returning, setReturning] = useState(false);
  const { busy, run } = useSubmit();

  const status = (s: string, n = '') => run(async () => {
    try {
      await rpc('grc', 'set_request_status', { p_id: request.id, p_status: s, p_note: n });
      toast.success(s === 'submitted' ? 'Sent to the auditor' : s === 'accepted' ? 'Marked as accepted' : s === 'returned' ? 'Marked as sent back' : 'Reopened');
      setReturning(false);
      onChanged();
    } catch (err: any) { toast.error('Couldn’t change it', { detail: err.message }); }
  });
  const attach = async (p: EvidencePayload) => {
    await rpc('grc', 'add_request_file', { p_request: request.id, p_data: { title: p.title, url: p.url, document_id: p.document_id } });
    toast.success('Added');
    setAdding(false);
    onChanged();
  };
  const attachEvidence = (id: string) => run(async () => {
    try { await rpc('grc', 'add_request_file', { p_request: request.id, p_data: { evidence_id: id } }); toast.success('Evidence added'); setPicking(false); onChanged(); } catch (err: any) { toast.error('Couldn’t add it', { detail: err.message }); }
  });
  const detach = (id: string) => run(async () => {
    try { await rpc('grc', 'delete_record', { p_kind: 'request_file', p_id: id }); onChanged(); } catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
  });

  return (
    <div>
      {request.details && <div className={g.section}><h4>What they asked for</h4><p className={g.text}>{request.details}</p></div>}
      {request.auditor_note && <div className={g.section}><h4>Auditor’s note</h4><p className={g.text}>{request.auditor_note}</p></div>}
      <div className={g.section}>
        <h4>Our answer</h4>
        <p className={g.text}>{request.response || <span className="muted">No written answer yet.</span>}</p>
      </div>
      <div className={g.section}>
        <h4>Files and links {canEdit && <span className={g.actions}><button className="small" onClick={() => setPicking(true)}>Use existing evidence</button><button className="small primary" onClick={() => setAdding(true)}>Add file or link</button></span>}</h4>
        {request.files.length === 0 ? <span className="muted small">Nothing attached yet.</span> : (
          <ul className={g.list}>
            {request.files.map((f) => (
              <li key={f.id}>
                <div className={g.grow}><strong>{f.title}</strong><span className="muted small">{f.evidence_id ? 'From control evidence' : f.file_name ? 'File in Documents' : 'Link'} · added {day(f.created_at)}</span></div>
                <span className={g.actions}>
                  {f.file_path && <button className="link small always" onClick={() => openFile(f.file_path!, f.file_name || undefined).catch((err) => toast.error(err.message))}>Open</button>}
                  {f.url && <a className="small" href={f.url} target="_blank" rel="noreferrer">Open</a>}
                  {canEdit && <button className="link small" disabled={busy} onClick={() => detach(f.id)}>Remove</button>}
                </span>
              </li>
            ))}
          </ul>
        )}
      </div>
      {canEdit && (
        <div className={g.section}>
          <h4>Status</h4>
          <div className={g.actions}>
            {['open', 'returned'].includes(request.status) && <button className="primary" disabled={busy} onClick={() => status('submitted')}>Send to the auditor</button>}
            {request.status === 'submitted' && <><button className="primary" disabled={busy} onClick={() => status('accepted')}>Auditor accepted it</button><button disabled={busy} onClick={() => setReturning(true)}>Auditor sent it back</button></>}
            {request.status === 'accepted' && <button disabled={busy} onClick={() => status('open')}>Reopen</button>}
          </div>
          {returning && (
            <div className={g.row}>
              <label className="small">What do they still need?<input value={note} maxLength={2000} onChange={(e) => setNote(e.target.value)} /></label>
              <button disabled={busy || !note.trim()} onClick={() => status('returned', note)}>Save</button>
            </div>
          )}
          {request.submitted_at && <span className="muted small">Sent {when(request.submitted_at)}{request.accepted_at ? `, accepted ${when(request.accepted_at)}` : ''}</span>}
        </div>
      )}
      {adding && <EvidenceForm title="Add to this request" kinds={['file', 'link']} dates={false} onClose={() => setAdding(false)} onSubmit={attach} />}
      {picking && (
        <Modal title="Use existing evidence" onClose={() => setPicking(false)}>
          {evidence.length === 0 ? <p className="muted">No evidence on any control yet.</p> : (
            <ul className={g.list}>
              {evidence.map((e) => (
                <li key={e.id}><div className={g.grow}><strong>{e.title}</strong><span className="muted small">{e.control} · {day(e.collected_on)}</span></div><button className="small" disabled={busy} onClick={() => attachEvidence(e.id)}>Add</button></li>
              ))}
            </ul>
          )}
          <div className="form-actions"><button type="button" onClick={() => setPicking(false)}>Close</button></div>
        </Modal>
      )}
    </div>
  );
}

function GuestLinks({ audit, links, onChanged }: { audit: string; links: Detail['links']; onChanged: () => void }) {
  const [label, setLabel] = useState('');
  const [days, setDays] = useState('30');
  const [made, setMade] = useState<string | null>(null);
  const { busy, run } = useSubmit();
  const create = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const res = await rpc<{ token: string }>('grc', 'create_guest_link', { p_audit: audit, p_label: label, p_days: Number(days) });
        setMade(`${window.location.origin}/audit/${res.token}`);
        setLabel('');
        onChanged();
      } catch (err: any) { toast.error('Couldn’t make the link', { detail: err.message }); }
    });
  };
  const revoke = (id: string) => run(async () => {
    try { await rpc('grc', 'revoke_guest_link', { p_id: id }); toast.success('Link turned off', { detail: 'It stops working straight away.' }); onChanged(); } catch (err: any) { toast.error('Couldn’t turn it off', { detail: err.message }); }
  });
  return (
    <div className={g.grid2}>
      <Card title="Give the auditor a link">
        <p className="muted small" style={{ marginTop: 0 }}>The auditor sees this audit’s requests, and the answers and files you have sent. Nothing else, and they can’t change anything. No sign-in needed.</p>
        <form onSubmit={create} className={g.fields}>
          <label>Who it is for<input required maxLength={120} value={label} onChange={(e) => setLabel(e.target.value)} placeholder="e.g. Hartley & Moss audit team" /></label>
          <label>Works for<select value={days} onChange={(e) => setDays(e.target.value)}>{[7, 14, 30, 60, 90].map((d) => <option key={d} value={d}>{d} days</option>)}</select></label>
          <div><button className="primary" disabled={busy}>Make link</button></div>
        </form>
        {made && (
          <div className={g.section}>
            <span className="small"><strong>Copy it now.</strong> For safety it is only shown once.</span>
            <div className={g.token}>
              <input readOnly aria-label="Auditor link" value={made} onFocus={(e) => e.target.select()} />
              <button type="button" className="always" onClick={() => navigator.clipboard?.writeText(made).then(() => toast.success('Link copied'))}>Copy</button>
            </div>
          </div>
        )}
      </Card>
      <Card title="Links">
        {links.length === 0 ? <span className="muted small">No links yet.</span> : (
          <ul className={g.list}>
            {links.map((l) => (
              <li key={l.id}>
                <div className={g.grow}><strong>{l.label}</strong><span className="muted small">{l.active ? `Works until ${day(l.expires_on)}` : l.revoked ? 'Turned off' : 'Expired'} · opened {l.opened} {l.opened === 1 ? 'time' : 'times'}{l.last_opened_at ? `, last ${when(l.last_opened_at)}` : ''}</span></div>
                {l.active ? <button className="small" disabled={busy} onClick={() => revoke(l.id)}>Turn off</button> : <Pill tone="muted">{l.revoked ? 'Off' : 'Expired'}</Pill>}
              </li>
            ))}
          </ul>
        )}
      </Card>
    </div>
  );
}

function AuditForm({ audit, people, frameworks, onClose, onSaved }: { audit: Detail['audit'] | null; people: Person[]; frameworks: { id: string; name: string }[]; onClose: () => void; onSaved: (id: string) => void }) {
  const [form, setForm] = useState({
    title: audit?.title || '', kind: audit?.kind || 'internal', framework_id: audit?.framework_id || '', auditor: audit?.auditor || '',
    lead_id: audit?.lead_id || people.find((p) => p.is_me)?.id || '', scope: audit?.scope || '', period_start: audit?.period_start || '', period_end: audit?.period_end || '',
    starts_on: audit?.starts_on || '', ends_on: audit?.ends_on || '', status: audit?.status || 'planning', conclusion: audit?.conclusion || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('grc', 'save_audit', { p_id: audit?.id || null, p_data: form });
        toast.success(audit ? 'Audit saved' : 'Audit created', { detail: audit ? undefined : 'Add the auditor’s requests next.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={audit ? 'Edit audit' : 'New audit'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Name<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="e.g. SOC 2 Type I readiness review" /></label>
        <div className="form-grid">
          <label>Type<select value={form.kind} onChange={(e) => set('kind', e.target.value)}><option value="internal">Internal</option><option value="external">External</option></select></label>
          <label>Framework<select value={form.framework_id} onChange={(e) => set('framework_id', e.target.value)}><option value="">None</option>{frameworks.map((f) => <option key={f.id} value={f.id}>{f.name}</option>)}</select></label>
          <label>Auditor<input maxLength={200} value={form.auditor} onChange={(e) => set('auditor', e.target.value)} placeholder="Firm or person" /></label>
          <PersonSelect people={people} value={form.lead_id} onChange={(v) => set('lead_id', v)} label="Our lead" />
          <label>Period from<input type="date" value={form.period_start} onChange={(e) => set('period_start', e.target.value)} /></label>
          <label>Period to<input type="date" value={form.period_end} onChange={(e) => set('period_end', e.target.value)} /></label>
          <label>Audit starts<input type="date" value={form.starts_on} onChange={(e) => set('starts_on', e.target.value)} /></label>
          <label>Audit ends<input type="date" value={form.ends_on} onChange={(e) => set('ends_on', e.target.value)} /></label>
          <label>Stage<select value={form.status} onChange={(e) => set('status', e.target.value)}>{Object.entries(STAGE).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}</select></label>
        </div>
        <label>Scope<textarea maxLength={4000} value={form.scope} onChange={(e) => set('scope', e.target.value)} placeholder="What is and isn’t covered" /></label>
        {audit && <label>Conclusion<textarea maxLength={4000} value={form.conclusion} onChange={(e) => set('conclusion', e.target.value)} /></label>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button></div>
      </form>
    </Modal>
  );
}

function RequestForm({ audit, request, people, controls, onClose, onSaved }: { audit: string; request: Request | null; people: Person[]; controls: Detail['controls']; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    title: request?.title || '', details: request?.details || '', owner_id: request?.owner_id || '', due_on: request?.due_on || '',
    control_id: request?.control_id || '', response: request?.response || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'save_request', { p_audit: audit, p_id: request?.id || null, p_data: form }); toast.success(request ? 'Request saved' : 'Request added'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!request || !confirmDelete(`request ${request.ref}`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_record', { p_kind: 'request', p_id: request.id }); toast.success('Request deleted'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={request ? `Request ${request.ref}` : 'Add request'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>What the auditor asked for<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
        <label>Details<textarea maxLength={4000} value={form.details} onChange={(e) => set('details', e.target.value)} /></label>
        <div className="form-grid">
          <PersonSelect people={people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
          <label>Due<input type="date" value={form.due_on} onChange={(e) => set('due_on', e.target.value)} /></label>
          <label>Related control<select value={form.control_id} onChange={(e) => set('control_id', e.target.value)}><option value="">None</option>{controls.map((c) => <option key={c.id} value={c.id}>C-{String(c.ref).padStart(2, '0')} {c.title}</option>)}</select></label>
        </div>
        <label>Our answer<textarea maxLength={4000} value={form.response} onChange={(e) => set('response', e.target.value)} placeholder="What you are sending, and anything the auditor should know" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {request && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}

function FindingForm({ audit, finding, people, controls, onClose, onSaved }: { audit: string; finding: Finding | null; people: Person[]; controls: Detail['controls']; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    title: finding?.title || '', detail: finding?.detail || '', severity: finding?.severity || 'medium', root_cause: finding?.root_cause || '',
    action_plan: finding?.action_plan || '', owner_id: finding?.owner_id || '', due_on: finding?.due_on || '',
    status: finding && finding.status !== 'closed' ? finding.status : 'open', control_id: finding?.control_id || ''
  });
  const [retest, setRetest] = useState({ result: 'pass', note: '', on: todayIso() });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const closed = finding?.status === 'closed';
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'save_finding', { p_audit: audit, p_id: finding?.id || null, p_data: form }); toast.success(finding ? 'Finding saved' : 'Finding added'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  const doRetest = (e: MouseEvent<HTMLButtonElement>) => {
    const from = e.currentTarget;
    run(async () => {
      try {
        await rpc('grc', 'retest_finding', { p_id: finding!.id, p_result: retest.result, p_note: retest.note, p_on: retest.on });
        if (retest.result === 'pass') { celebrate({ from }); toast.success('Finding closed', { detail: 'The fix worked. Nice work.' }); } else toast.info('Re-test failed', { detail: 'The finding is open again with your note.' });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!finding || !confirmDelete(`finding ${finding.ref}`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_record', { p_kind: 'finding', p_id: finding.id }); toast.success('Finding deleted'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={finding ? `Finding ${finding.ref}` : 'Add finding'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <fieldset disabled={closed} className={g.fields} style={{ border: 0, padding: 0, margin: 0 }}>
          <label>What was found<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
          <label>Details<textarea maxLength={4000} value={form.detail} onChange={(e) => set('detail', e.target.value)} /></label>
          <div className="form-grid">
            <label>Severity<select value={form.severity} onChange={(e) => set('severity', e.target.value)}>{Object.entries(SEVERITY).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}</select></label>
            <PersonSelect people={people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
            <label>Fix by<input type="date" value={form.due_on} onChange={(e) => set('due_on', e.target.value)} /></label>
            <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}><option value="open">Open</option><option value="in_progress">Being fixed</option><option value="retest">Ready for re-test</option></select></label>
            <label>Control<select value={form.control_id} onChange={(e) => set('control_id', e.target.value)}><option value="">None</option>{controls.map((c) => <option key={c.id} value={c.id}>C-{String(c.ref).padStart(2, '0')} {c.title}</option>)}</select></label>
          </div>
          <label>Root cause<textarea maxLength={2000} value={form.root_cause} onChange={(e) => set('root_cause', e.target.value)} placeholder="Why it happened" /></label>
          <label>Action plan<textarea maxLength={2000} value={form.action_plan} onChange={(e) => set('action_plan', e.target.value)} placeholder="What will be done, so it doesn’t happen again" /></label>
        </fieldset>
        {finding && finding.retest_on && <p className="muted small" style={{ margin: 0 }}>Last re-test {day(finding.retest_on)}: {finding.retest_result === 'pass' ? 'passed' : 'failed'}{finding.retest_note ? `. ${finding.retest_note}` : ''}</p>}
        {finding && !closed && (
          <div className={g.section}>
            <h4>Re-test the fix</h4>
            <div className="form-grid">
              <label>Result<select value={retest.result} onChange={(e) => setRetest({ ...retest, result: e.target.value })}><option value="pass">Passed, close it</option><option value="fail">Failed, keep it open</option></select></label>
              <label>Re-tested on<input type="date" max={todayIso()} value={retest.on} onChange={(e) => setRetest({ ...retest, on: e.target.value })} /></label>
            </div>
            <label>What you checked<input maxLength={2000} value={retest.note} onChange={(e) => setRetest({ ...retest, note: e.target.value })} /></label>
            <div><button type="button" disabled={busy} onClick={doRetest}>Save re-test</button></div>
          </div>
        )}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {finding && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>{closed ? 'Close' : 'Cancel'}</button>{!closed && <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>}
        </div>
      </form>
    </Modal>
  );
}

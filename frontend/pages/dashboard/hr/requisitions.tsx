import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { ListFilter, Person, PersonSelect, Pill, Stat, confirmDelete, day, hasText, openRow, todayIso } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// Job requisitions: a manager asks to hire before a job is posted, the named approver (or HR) approves or rejects,
// and HR opens the approved job in Recruitment with one click. Server side: hr.requisition_* in migration 922a.
export default function Requisitions() {
  return <AppShell><RequisitionsApp /></AppShell>;
}

type Status = 'draft' | 'submitted' | 'approved' | 'rejected' | 'cancelled';
type Req = {
  id: string; number: number; title: string; department_id: string | null; department: string | null; location: string;
  employment_type: string; work_mode: string; openings: number; reason: string; replacing: string; budget_text: string;
  justification: string; target_start: string | null; hiring_manager_id: string | null; hiring_manager: string | null;
  approver_id: string | null; approver: string | null; requested_by_id: string | null; requested_by: string | null;
  status: Status; submitted_at: string | null; decided_by: string | null; decided_at: string | null; decision_note: string;
  job_id: string | null; job_number: number | null; job_status: string | null; created_at: string;
  can_edit: boolean; can_decide: boolean; can_open_job: boolean; can_delete: boolean; waiting_on_me: boolean;
};
type Data = {
  requisitions: Req[]; departments: { id: string; name: string }[]; people: Person[]; can_manage: boolean;
  stats: { waiting: number; waiting_on_me: number; approved_not_open: number; approved_openings: number; avg_days: number | null };
};

const STATUS: Record<Status, { label: string; tone: 'good' | 'warn' | 'bad' | 'info' | 'muted' }> = {
  draft: { label: 'Draft', tone: 'muted' }, submitted: { label: 'Waiting for approval', tone: 'warn' }, approved: { label: 'Approved', tone: 'good' },
  rejected: { label: 'Rejected', tone: 'bad' }, cancelled: { label: 'Withdrawn', tone: 'muted' }
};
const REASON: Record<string, string> = { new_role: 'New role', replacement: 'Replacement', growth: 'Team growth', temporary: 'Temporary cover' };
const TYPE: Record<string, string> = { full_time: 'Full time', part_time: 'Part time', contractor: 'Contractor' };
const MODE: Record<string, string> = { on_site: 'On site', hybrid: 'Hybrid', remote: 'Remote' };
type View = 'open' | 'mine' | 'approved' | 'all';
const TITLE = 'Job requisitions';
const LINE = 'Ask to hire before a job is posted. The approver says yes or no, and HR opens the approved job in Recruitment.';

function Page({ actions, children }: { actions?: ReactNode; children: ReactNode }) {
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div><h1>{TITLE}</h1><p className="muted">{LINE}</p></div>
        {actions && <div className={g.actions}>{actions}</div>}
      </div>
      {children}
    </div>
  );
}

function RequisitionsApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('open');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<Req | 'new' | null>(null);

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('hr', 'requisitions_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => { if (typeof router.query.id === 'string') setOpenId(router.query.id); }, [router.query.id]);

  if (!data) {
    return <Page>{error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={3} /><SkeletonTable rows={6} /></>}</Page>;
  }
  const me = data.people.find((p) => p.is_me)?.id;
  const matching = data.requisitions.filter((r) => hasText(q, r.title, r.department, r.requested_by, r.approver, `REQ-${r.number}`));
  const inView = (r: Req, v: View) => v === 'all' || (v === 'open' ? ['draft', 'submitted'].includes(r.status)
    : v === 'mine' ? r.requested_by_id === me || r.waiting_on_me : r.status === 'approved');
  const shown = matching.filter((r) => inView(r, view));
  const count = (v: View) => matching.filter((r) => inView(r, v)).length;
  const open = data.requisitions.find((r) => r.id === openId) || null;
  const close = () => { setOpenId(null); if (router.query.id) router.replace('/dashboard/hr/requisitions', undefined, { shallow: true }); };

  return (
    <Page actions={canEdit ? <button className="primary" onClick={() => setEditing('new')}>Ask to hire</button> : undefined}>
      <div className="stats">
        <Stat label="Waiting for you" value={data.stats.waiting_on_me} tone={data.stats.waiting_on_me ? 'warn' : 'good'}
          note={`${data.stats.waiting} waiting in total`} />
        <Stat label="Approved, job not open yet" value={data.stats.approved_not_open} tone={data.stats.approved_not_open ? 'warn' : undefined}
          note={data.can_manage ? 'Open each one in Recruitment' : 'HR opens approved jobs'} />
        <Stat label="Openings approved" value={data.stats.approved_openings}
          note={data.stats.avg_days !== null ? `Last 90 days. Decided in ${data.stats.avg_days} days on average` : 'Last 90 days'} />
      </div>

      <div className="card table-wrap">
        {data.requisitions.length === 0 ? (
          <EmptyState icon="users" title="No hiring requests yet" line="Raise a request when you need a new person or a replacement. It goes to the approver you choose."
            action={canEdit ? { label: 'Ask to hire', onClick: () => setEditing('new') } : undefined} />
        ) : (
          <>
            <ListFilter<View> q={q} onQ={setQ} placeholder="Search requests" value={view} onChange={setView} shown={shown.length} noun="requests"
              options={[{ value: 'open', label: `Open (${count('open')})` }, { value: 'mine', label: `Mine (${count('mine')})` },
                { value: 'approved', label: `Approved (${count('approved')})` }, { value: 'all', label: `All (${count('all')})` }]} />
            {shown.length === 0 ? <EmptyState compact icon="search" title="No requests match" line="Try another search or filter." action={{ label: 'Show all', onClick: () => { setQ(''); setView('all'); } }} /> : (
              <table>
                <thead><tr><th>Request</th><th>Why</th><th className="num">Openings</th><th>Asked by</th><th>Approver</th><th>Status</th><th>Job</th></tr></thead>
                <tbody>
                  {shown.map((r) => (
                    <tr key={r.id} {...openRow(() => setOpenId(r.id))}>
                      <td className="wrap"><strong>{r.title}</strong><div className="muted small">REQ-{r.number}{r.department ? ` · ${r.department}` : ''}</div></td>
                      <td>{REASON[r.reason]}</td>
                      <td className="num">{r.openings}</td>
                      <td>{r.requested_by || '-'}</td>
                      <td>{r.approver || '-'}{r.waiting_on_me && <div className="small"><Pill tone="warn">You</Pill></div>}</td>
                      <td><Pill tone={STATUS[r.status].tone}>{STATUS[r.status].label}</Pill></td>
                      <td>{r.job_id ? <span className="small">Job {r.job_number}</span> : <span className="muted small">-</span>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </>
        )}
      </div>

      <Drawer open={!!open} title={open?.title || ''} subtitle={open ? `REQ-${open.number} · ${STATUS[open.status].label}` : ''} width={600} onClose={close}
        footer={open?.can_edit ? <button onClick={() => setEditing(open)}>Edit</button> : undefined}>
        {open && <ReqDetail req={open} canManage={data.can_manage} onChanged={load} onDeleted={() => { close(); load(); }} />}
      </Drawer>

      {editing && <ReqForm req={editing === 'new' ? null : editing} data={data} onClose={() => setEditing(null)}
        onSaved={(id) => { setEditing(null); load(); setOpenId(id); }} />}
    </Page>
  );
}

function ReqDetail({ req, canManage, onChanged, onDeleted }: { req: Req; canManage: boolean; onChanged: () => void; onDeleted: () => void }) {
  const [note, setNote] = useState('');
  const [openJob, setOpenJob] = useState(canManage);
  const { busy, run } = useSubmit();
  useEffect(() => { setNote(''); }, [req.id]);
  const act = (name: string, params: Record<string, unknown>, done: string) => run(async () => {
    try { await rpc('hr', name, params); toast.success(done); onChanged(); } catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
  });
  const remove = () => {
    if (!confirmDelete(`request REQ-${req.number}`)) return;
    run(async () => {
      try { await rpc('hr', 'requisition_delete', { p_id: req.id }); toast.success('Request deleted'); onDeleted(); } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };

  return (
    <div>
      {req.can_decide && (
        <div className={g.section}>
          <h4>Your decision</h4>
          <div className={g.fields}>
            <label>Note<textarea maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Needed if you reject. Optional if you approve." /></label>
            {canManage && <label className="small"><input type="checkbox" checked={openJob} onChange={(e) => setOpenJob(e.target.checked)} /> Open the job in Recruitment when approved</label>}
            <div className={g.actions}>
              <button className="primary small" disabled={busy} onClick={() => act('requisition_decide', { p_id: req.id, p_decision: 'approved', p_note: note, p_open_job: openJob }, 'Approved')}>Approve</button>
              <button className="small danger" disabled={busy || !note.trim()} onClick={() => act('requisition_decide', { p_id: req.id, p_decision: 'rejected', p_note: note, p_open_job: false }, 'Rejected')}>Reject</button>
            </div>
          </div>
        </div>
      )}
      {req.can_open_job && (
        <div className={g.section}>
          <p className="notice" style={{ margin: 0 }}>Approved. Open the job to start taking applicants.</p>
          <div className={g.actions}><button className="primary small" disabled={busy} onClick={() => act('requisition_open_job', { p_id: req.id }, 'Job opened in Recruitment')}>Open job in Recruitment</button></div>
        </div>
      )}
      <div className={g.section}>
        <dl className={g.kv}>
          <div><dt>Why</dt><dd>{REASON[req.reason]}{req.replacing ? `, replacing ${req.replacing}` : ''}</dd></div>
          <div><dt>Openings</dt><dd>{req.openings}</dd></div>
          <div><dt>Department</dt><dd>{req.department || '-'}</dd></div>
          <div><dt>Type</dt><dd>{TYPE[req.employment_type]}, {MODE[req.work_mode].toLowerCase()}{req.location ? `, ${req.location}` : ''}</dd></div>
          <div><dt>Budget</dt><dd>{req.budget_text || '-'}</dd></div>
          <div><dt>Start by</dt><dd>{day(req.target_start)}</dd></div>
          <div><dt>Hiring manager</dt><dd>{req.hiring_manager || '-'}</dd></div>
          <div><dt>Approver</dt><dd>{req.approver || '-'}</dd></div>
          <div><dt>Asked by</dt><dd>{req.requested_by || '-'}{req.submitted_at ? `, sent ${day(req.submitted_at)}` : ''}</dd></div>
          {req.decided_at && <div><dt>{req.status === 'cancelled' ? 'Withdrawn' : 'Decided'}</dt><dd>{day(req.decided_at)}{req.decided_by ? ` by ${req.decided_by}` : ''}</dd></div>}
          {req.job_id && <div><dt>Job</dt><dd><Link href={`/dashboard/hr/recruitment/${req.job_id}`}>Job {req.job_number}</Link> ({req.job_status})</dd></div>}
        </dl>
      </div>
      {(req.justification || req.decision_note) && (
        <div className={g.section}>
          {req.justification && <><h4>Business case</h4><pre className={g.doc}>{req.justification}</pre></>}
          {req.decision_note && <><h4>Decision note</h4><pre className={g.doc}>{req.decision_note}</pre></>}
        </div>
      )}
      <div className={g.actions}>
        {['draft', 'submitted'].includes(req.status) && (req.can_edit || req.can_delete) && (
          <button className="small" disabled={busy} onClick={() => act('requisition_decide', { p_id: req.id, p_decision: 'cancelled', p_note: null, p_open_job: false }, 'Request withdrawn')}>Withdraw</button>
        )}
        {req.can_delete && <button className="small danger" disabled={busy} onClick={remove}>Delete</button>}
      </div>
    </div>
  );
}

function ReqForm({ req, data, onClose, onSaved }: { req: Req | null; data: Data; onClose: () => void; onSaved: (id: string) => void }) {
  const me = data.people.find((p) => p.is_me)?.id || '';
  const [form, setForm] = useState({
    title: req?.title || '', department_id: req?.department_id || '', location: req?.location || '',
    employment_type: req?.employment_type || 'full_time', work_mode: req?.work_mode || 'on_site', openings: String(req?.openings || 1),
    reason: req?.reason || 'new_role', replacing: req?.replacing || '', budget_text: req?.budget_text || '', justification: req?.justification || '',
    target_start: req?.target_start || '', hiring_manager_id: req?.hiring_manager_id || me, approver_id: req?.approver_id || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = <K extends keyof typeof form>(k: K, v: (typeof form)[K]) => setForm((f) => ({ ...f, [k]: v }));
  const approvers = data.people.filter((p) => p.role !== 'viewer' && (data.can_manage || !p.is_me));

  const save = (submit: boolean) => run(async () => {
    try {
      setError('');
      const id = await rpc<string>('hr', 'requisition_save', { p_id: req?.id || null, p_data: form, p_submit: submit });
      toast.success(submit ? 'Sent for approval' : 'Draft saved', { detail: submit ? 'The approver has been told in the bell.' : undefined });
      onSaved(id);
    } catch (err: any) { setError(err.message); }
  });
  const submit = (e: FormEvent) => { e.preventDefault(); save(true); };

  return (
    <Modal title={req ? `Edit REQ-${req.number}` : 'Ask to hire'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Job title<input required maxLength={120} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="Customer support lead" /></label>
          <label>Openings<input type="number" min={1} max={500} required value={form.openings} onChange={(e) => set('openings', e.target.value)} /></label>
          <label>Why<select value={form.reason} onChange={(e) => set('reason', e.target.value)}>
            {Object.entries(REASON).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          {form.reason === 'replacement' && <label>Replacing<input required maxLength={200} value={form.replacing} onChange={(e) => set('replacing', e.target.value)} placeholder="Who is leaving" /></label>}
          <label>Department<select value={form.department_id} onChange={(e) => set('department_id', e.target.value)}>
            <option value="">None</option>{data.departments.map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}</select></label>
          <label>Location<input maxLength={120} value={form.location} onChange={(e) => set('location', e.target.value)} placeholder="Dubai office" /></label>
          <label>Type<select value={form.employment_type} onChange={(e) => set('employment_type', e.target.value)}>
            {Object.entries(TYPE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Where they work<select value={form.work_mode} onChange={(e) => set('work_mode', e.target.value)}>
            {Object.entries(MODE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Budget<input maxLength={120} value={form.budget_text} onChange={(e) => set('budget_text', e.target.value)} placeholder="45,000 to 55,000 a year" /></label>
          <label>Start by<input type="date" min={todayIso()} value={form.target_start} onChange={(e) => set('target_start', e.target.value)} /></label>
          <PersonSelect people={data.people} label="Hiring manager" value={form.hiring_manager_id} onChange={(v) => set('hiring_manager_id', v)} />
          <PersonSelect people={approvers} label="Approver" value={form.approver_id} onChange={(v) => set('approver_id', v)} />
        </div>
        <label>Business case<textarea maxLength={4000} rows={4} value={form.justification} onChange={(e) => set('justification', e.target.value)}
          placeholder="What this person will do, why now, and what happens if we don’t hire" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button type="button" disabled={busy} onClick={() => save(false)}>Save draft</button>
          <button className="primary" disabled={busy || !form.approver_id}>Send for approval</button>
        </div>
      </form>
    </Modal>
  );
}

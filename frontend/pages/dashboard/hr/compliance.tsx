import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { ListFilter, Pill, Stat, Tabs, confirmDelete, day, dueText, hasText, openRow, todayIso } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// People compliance: what each person must hold or complete (training, certificates, licences, checks, signed
// policies, medicals), who it applies to and when it is renewed. HR records completions; the tracker shows what is
// missing, expired or due soon. Server side: hr.compliance_* in migration 922c (daily expiry alerts at 06:58).
export default function PeopleCompliance() {
  return <AppShell><ComplianceApp /></AppShell>;
}

type ItemStatus = 'missing' | 'expired' | 'due_soon' | 'ok' | 'waived';
type Requirement = {
  id: string; name: string; category: string; description: string; applies_to: 'everyone' | 'department' | 'job_title' | 'people';
  department_id: string | null; department: string | null; job_title_match: string; employee_ids: string[];
  renew_months: number | null; warn_days: number; active: boolean;
};
type Employee = { id: string; name: string; job_title: string; department_id: string | null; department: string | null; is_me: boolean };
type Item = { requirement_id: string; employee_id: string; record_id: string | null; status: ItemStatus; completed_on: string | null; expires_on: string | null; reference: string };
type Data = {
  can_manage: boolean; me: string | null; requirements: Requirement[]; employees: Employee[]; items: Item[]; departments: { id: string; name: string }[];
  stats: { items: number; missing: number; expired: number; due_soon: number; ok: number; people_with_gaps: number };
};
type Record_ = { id: string; status: 'done' | 'waived'; completed_on: string; expires_on: string | null; reference: string; notes: string; recorded_by: string | null; created_at: string };

const STATUS: Record<ItemStatus, { label: string; tone: 'good' | 'warn' | 'bad' | 'muted' }> = {
  missing: { label: 'Missing', tone: 'bad' }, expired: { label: 'Expired', tone: 'bad' }, due_soon: { label: 'Due soon', tone: 'warn' },
  ok: { label: 'In date', tone: 'good' }, waived: { label: 'Waived', tone: 'muted' }
};
const CATEGORY: Record<string, string> = {
  training: 'Training', certificate: 'Certificate', licence: 'Licence', check: 'Background check', policy: 'Signed policy', medical: 'Medical', other: 'Other'
};
const APPLIES: Record<string, string> = { everyone: 'Everyone', department: 'One department', job_title: 'A job title', people: 'Named people' };
type View = 'gaps' | 'soon' | 'all';
const TITLE = 'People compliance';
const LINE = 'Track the training, certificates, licences and checks each person needs, and renew them before they lapse.';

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

function ComplianceApp() {
  const router = useRouter();
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'tracker' | 'requirements'>('tracker');
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('gaps');
  const [open, setOpen] = useState<Item | null>(null);
  const [recording, setRecording] = useState<{ requirement_id?: string; employee_ids?: string[] } | null>(null);
  const [editing, setEditing] = useState<Requirement | 'new' | null>(null);

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('hr', 'compliance_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => { if (typeof router.query.person === 'string') { setQ(''); setView('all'); } }, [router.query.person]);

  const reqs = useMemo(() => new Map((data?.requirements || []).map((r) => [r.id, r])), [data]);
  const emps = useMemo(() => new Map((data?.employees || []).map((e) => [e.id, e])), [data]);

  if (!data) return <Page>{error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={4} /><SkeletonTable rows={8} /></>}</Page>;
  const person = typeof router.query.person === 'string' ? router.query.person : null;
  const matching = data.items.filter((i) => (!person || i.employee_id === person)
    && hasText(q, emps.get(i.employee_id)?.name, reqs.get(i.requirement_id)?.name, emps.get(i.employee_id)?.department, i.reference));
  const inView = (i: Item, v: View) => v === 'all' || (v === 'gaps' ? ['missing', 'expired'].includes(i.status) : i.status === 'due_soon');
  const shown = matching.filter((i) => inView(i, view))
    .sort((a, b) => (emps.get(a.employee_id)?.name || '').localeCompare(emps.get(b.employee_id)?.name || '') || (reqs.get(a.requirement_id)?.name || '').localeCompare(reqs.get(b.requirement_id)?.name || ''));
  const count = (v: View) => matching.filter((i) => inView(i, v)).length;
  const pctOk = data.stats.items ? Math.round((data.stats.ok / data.stats.items) * 100) : 100;

  return (
    <Page actions={data.can_manage ? <>
      <button onClick={() => setEditing('new')}>Add requirement</button>
      <button className="primary" disabled={data.requirements.length === 0} onClick={() => setRecording({})}>Record completion</button>
    </> : undefined}>
      <div className="stats">
        <Stat label="In date" value={`${pctOk}%`} tone={pctOk >= 95 ? 'good' : pctOk >= 80 ? 'warn' : 'bad'} note={`${data.stats.ok} of ${data.stats.items} items`} />
        <Stat label="Missing or expired" value={data.stats.missing + data.stats.expired} tone={data.stats.missing + data.stats.expired ? 'bad' : 'good'}
          note={`${data.stats.people_with_gaps} ${data.stats.people_with_gaps === 1 ? 'person' : 'people'} affected`} />
        <Stat label="Due soon" value={data.stats.due_soon} tone={data.stats.due_soon ? 'warn' : 'good'} note="Inside each requirement’s warning window" />
        <Stat label="Requirements" value={data.requirements.filter((r) => r.active).length} note={`${data.employees.length} ${data.employees.length === 1 ? 'person' : 'people'} shown`} />
      </div>
      {data.can_manage && <Tabs<'tracker' | 'requirements'> value={tab} onChange={setTab} options={[{ id: 'tracker', label: 'Tracker' }, { id: 'requirements', label: `Requirements (${data.requirements.length})` }]} />}
      {!data.can_manage && <p className="muted small" style={{ margin: 0 }}>{data.employees.length > 1 ? 'You see your own items and your direct reports’.' : 'These are your own items.'} HR records completions.</p>}

      {tab === 'tracker' && (
        <div className="card table-wrap">
          {data.requirements.length === 0 ? (
            <EmptyState icon="check" title="No requirements set up yet" line={data.can_manage ? 'Add what people must hold, for example first aid for site staff or a driving licence for drivers.' : 'HR hasn’t set any up yet.'}
              action={data.can_manage ? { label: 'Add requirement', onClick: () => setEditing('new') } : undefined} />
          ) : (
            <>
              {person && <p className="small" style={{ margin: '0 0 8px' }}>Showing {emps.get(person)?.name || 'one person'}. <button type="button" className="link" onClick={() => router.replace('/dashboard/hr/compliance', undefined, { shallow: true })}>Show everyone</button></p>}
              <ListFilter<View> q={q} onQ={setQ} placeholder="Search people or requirements" value={view} onChange={setView} shown={shown.length} noun="items"
                options={[{ value: 'gaps', label: `Missing or expired (${count('gaps')})` }, { value: 'soon', label: `Due soon (${count('soon')})` }, { value: 'all', label: `All (${count('all')})` }]} />
              {shown.length === 0 ? <EmptyState compact tone="done" icon="check" title={view === 'all' ? 'Nothing matches' : 'Nothing here'} line={view === 'gaps' ? 'Everyone has what they need.' : 'Try another filter.'} /> : (
                <table>
                  <thead><tr><th>Person</th><th>Requirement</th><th>Status</th><th>Completed</th><th>Expires</th></tr></thead>
                  <tbody>
                    {shown.map((i) => {
                      const e = emps.get(i.employee_id); const r = reqs.get(i.requirement_id);
                      return (
                        <tr key={`${i.requirement_id}-${i.employee_id}`} {...openRow(() => setOpen(i))}>
                          <td className="wrap"><strong>{e?.name}</strong><div className="muted small">{[e?.job_title, e?.department].filter(Boolean).join(' · ')}</div></td>
                          <td className="wrap">{r?.name}<div className="muted small">{CATEGORY[r?.category || 'other']}</div></td>
                          <td><Pill tone={STATUS[i.status].tone}>{STATUS[i.status].label}</Pill></td>
                          <td>{day(i.completed_on)}</td>
                          <td className={i.status === 'expired' ? g.bad : ''}>{i.expires_on ? `${day(i.expires_on)}` : i.record_id ? 'No expiry' : '-'}</td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              )}
            </>
          )}
        </div>
      )}

      {tab === 'requirements' && data.can_manage && (
        <div className="card table-wrap">
          {data.requirements.length === 0 ? <EmptyState icon="check" title="No requirements yet" action={{ label: 'Add requirement', onClick: () => setEditing('new') }} /> : (
            <table>
              <thead><tr><th>Requirement</th><th>Applies to</th><th>Renew</th><th>In date</th><th>Status</th></tr></thead>
              <tbody>
                {data.requirements.map((r) => {
                  const mine = data.items.filter((i) => i.requirement_id === r.id);
                  const ok = mine.filter((i) => ['ok', 'waived', 'due_soon'].includes(i.status)).length;
                  return (
                    <tr key={r.id} {...openRow(() => setEditing(r))}>
                      <td className="wrap"><strong>{r.name}</strong><div className="muted small">{CATEGORY[r.category]}</div></td>
                      <td>{r.applies_to === 'department' ? r.department : r.applies_to === 'job_title' ? `Job title has “${r.job_title_match}”` : r.applies_to === 'people' ? `${r.employee_ids.length} named` : 'Everyone'}</td>
                      <td>{r.renew_months ? `Every ${r.renew_months} months` : 'One-off'}</td>
                      <td>{ok} of {mine.length}</td>
                      <td><Pill tone={r.active ? 'good' : 'muted'}>{r.active ? 'Active' : 'Paused'}</Pill></td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          )}
        </div>
      )}

      <Drawer open={!!open} title={open ? `${emps.get(open.employee_id)?.name}: ${reqs.get(open.requirement_id)?.name}` : ''}
        subtitle={open ? STATUS[open.status].label : ''} width={560} onClose={() => setOpen(null)}
        footer={open && data.can_manage ? <button className="primary" onClick={() => setRecording({ requirement_id: open.requirement_id, employee_ids: [open.employee_id] })}>Record completion</button> : undefined}>
        {open && <ItemDetail item={open} requirement={reqs.get(open.requirement_id)} canManage={data.can_manage} onChanged={() => { setOpen(null); load(); }} />}
      </Drawer>

      {recording && <RecordForm data={data} start={recording} onClose={() => setRecording(null)} onSaved={() => { setRecording(null); setOpen(null); load(); }} />}
      {editing && <RequirementForm req={editing === 'new' ? null : editing} data={data} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
    </Page>
  );
}

function ItemDetail({ item, requirement, canManage, onChanged }: { item: Item; requirement?: Requirement; canManage: boolean; onChanged: () => void }) {
  const [history, setHistory] = useState<Record_[] | null>(null);
  const { busy, run } = useSubmit();
  useEffect(() => {
    setHistory(null);
    rpc<Record_[]>('hr', 'compliance_history', { p_requirement: item.requirement_id, p_employee: item.employee_id }).then(setHistory).catch(() => setHistory([]));
  }, [item.requirement_id, item.employee_id]);
  const remove = (r: Record_) => {
    if (!confirmDelete(`the record from ${day(r.completed_on)}`)) return;
    run(async () => {
      try { await rpc('hr', 'compliance_delete', { p_kind: 'record', p_id: r.id }); toast.success('Record deleted'); onChanged(); } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };
  return (
    <div>
      <div className={g.section}>
        <dl className={g.kv}>
          <div><dt>Type</dt><dd>{CATEGORY[requirement?.category || 'other']}</dd></div>
          <div><dt>Renew</dt><dd>{requirement?.renew_months ? `Every ${requirement.renew_months} months` : 'One-off'}</dd></div>
          <div><dt>Completed</dt><dd>{day(item.completed_on)}</dd></div>
          <div><dt>Expires</dt><dd>{item.expires_on ? `${day(item.expires_on)} (${dueText(item.expires_on).toLowerCase()})` : '-'}</dd></div>
          {item.reference && <div><dt>Reference</dt><dd>{item.reference}</dd></div>}
        </dl>
        {requirement?.description && <p className="muted small">{requirement.description}</p>}
      </div>
      <div className={g.section}>
        <h4>History</h4>
        {!history ? <p className="muted small">Loading…</p> : history.length === 0 ? <p className="muted small">Nothing recorded yet.</p> : (
          <ul className={g.list}>
            {history.map((r) => (
              <li key={r.id}>
                <span>{r.status === 'waived' ? 'Waived' : 'Completed'} {day(r.completed_on)}{r.expires_on ? `, expires ${day(r.expires_on)}` : ''}
                  <span className="muted small">{[r.reference, r.notes, r.recorded_by ? `by ${r.recorded_by}` : ''].filter(Boolean).join(' · ')}</span></span>
                {canManage && <button type="button" className="small danger" disabled={busy} onClick={() => remove(r)}>Delete</button>}
              </li>
            ))}
          </ul>
        )}
      </div>
    </div>
  );
}

function RecordForm({ data, start, onClose, onSaved }: { data: Data; start: { requirement_id?: string; employee_ids?: string[] }; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ requirement_id: start.requirement_id || '', status: 'done', completed_on: todayIso(), expires_on: '', reference: '', notes: '' });
  const [people, setPeople] = useState<string[]>(start.employee_ids || []);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = <K extends keyof typeof form>(k: K, v: (typeof form)[K]) => setForm((f) => ({ ...f, [k]: v }));
  const req = data.requirements.find((r) => r.id === form.requirement_id);
  const applicable = data.employees.filter((e) => data.items.some((i) => i.requirement_id === form.requirement_id && i.employee_id === e.id));
  const autoExpiry = req?.renew_months && form.completed_on ? (() => { const d = new Date(`${form.completed_on}T00:00:00`); d.setMonth(d.getMonth() + req.renew_months!); return d.toISOString().slice(0, 10); })() : '';
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        setError('');
        const n = await rpc<number>('hr', 'compliance_record_save', { p_data: { ...form, employee_ids: people } });
        toast.success(`Recorded for ${n} ${n === 1 ? 'person' : 'people'}`);
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Record completion" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Requirement<select required value={form.requirement_id} onChange={(e) => { set('requirement_id', e.target.value); setPeople([]); }}>
            <option value="">Choose</option>{data.requirements.filter((r) => r.active).map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}</select></label>
          <label>Outcome<select value={form.status} onChange={(e) => set('status', e.target.value)}><option value="done">Completed</option><option value="waived">Waived, not needed</option></select></label>
          <label>{form.status === 'waived' ? 'Waived on' : 'Completed on'}<input type="date" required max={todayIso()} value={form.completed_on} onChange={(e) => set('completed_on', e.target.value)} /></label>
          {form.status === 'done' && <label>Expires<input type="date" min={form.completed_on} value={form.expires_on} onChange={(e) => set('expires_on', e.target.value)} />
            {!form.expires_on && <span className="muted small">{autoExpiry ? `${day(autoExpiry)} from the renewal period` : 'No expiry'}</span>}</label>}
          <label>Reference<input maxLength={200} value={form.reference} onChange={(e) => set('reference', e.target.value)} placeholder="Certificate number or course" /></label>
        </div>
        {form.requirement_id && (
          <fieldset style={{ border: 0, padding: 0, margin: 0 }}>
            <legend className="small" style={{ marginBottom: 6 }}>Who ({people.length} chosen) <button type="button" className="link small" onClick={() => setPeople(applicable.map((e) => e.id))}>Choose all {applicable.length}</button></legend>
            <div className={g.checks}>
              {applicable.map((e) => (
                <label key={e.id}><input type="checkbox" checked={people.includes(e.id)} onChange={() => setPeople((p) => (p.includes(e.id) ? p.filter((x) => x !== e.id) : [...p, e.id]))} /> {e.name}</label>
              ))}
            </div>
            {applicable.length === 0 && <span className="muted small">This requirement doesn’t apply to anyone yet.</span>}
          </fieldset>
        )}
        <label>Notes<textarea rows={2} maxLength={2000} required={form.status === 'waived'} value={form.notes} onChange={(e) => set('notes', e.target.value)}
          placeholder={form.status === 'waived' ? 'Why it isn’t needed for them' : 'Optional'} /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || people.length === 0}>Save</button></div>
      </form>
    </Modal>
  );
}

function RequirementForm({ req, data, onClose, onSaved }: { req: Requirement | null; data: Data; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: req?.name || '', category: req?.category || 'training', description: req?.description || '', applies_to: req?.applies_to || 'everyone',
    department_id: req?.department_id || '', job_title_match: req?.job_title_match || '', renew_months: req?.renew_months ? String(req.renew_months) : '',
    warn_days: String(req?.warn_days ?? 30), active: req?.active ?? true
  });
  const [people, setPeople] = useState<string[]>(req?.employee_ids || []);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = <K extends keyof typeof form>(k: K, v: (typeof form)[K]) => setForm((f) => ({ ...f, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { setError(''); await rpc('hr', 'compliance_requirement_save', { p_id: req?.id || null, p_data: { ...form, employee_ids: people } }); toast.success('Saved'); onSaved(); }
      catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!req || !confirmDelete(`${req.name} and every record of it`)) return;
    run(async () => {
      try { await rpc('hr', 'compliance_delete', { p_kind: 'requirement', p_id: req.id }); toast.success('Requirement deleted'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={req ? 'Edit requirement' : 'Add requirement'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Name<input required maxLength={120} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="First aid at work" /></label>
          <label>Type<select value={form.category} onChange={(e) => set('category', e.target.value)}>{Object.entries(CATEGORY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Applies to<select value={form.applies_to} onChange={(e) => set('applies_to', e.target.value as Requirement['applies_to'])}>{Object.entries(APPLIES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          {form.applies_to === 'department' && <label>Department<select required value={form.department_id} onChange={(e) => set('department_id', e.target.value)}>
            <option value="">Choose</option>{data.departments.map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}</select></label>}
          {form.applies_to === 'job_title' && <label>Job title contains<input required maxLength={120} value={form.job_title_match} onChange={(e) => set('job_title_match', e.target.value)} placeholder="Driver" /></label>}
          <label>Renew every (months)<input type="number" min={1} max={120} value={form.renew_months} onChange={(e) => set('renew_months', e.target.value)} placeholder="Blank for one-off" /></label>
          <label>Warn this many days before<input type="number" min={0} max={365} value={form.warn_days} onChange={(e) => set('warn_days', e.target.value)} /></label>
        </div>
        {form.applies_to === 'people' && (
          <div className={g.checks}>
            {data.employees.map((e) => <label key={e.id}><input type="checkbox" checked={people.includes(e.id)} onChange={() => setPeople((p) => (p.includes(e.id) ? p.filter((x) => x !== e.id) : [...p, e.id]))} /> {e.name}</label>)}
          </div>
        )}
        <label>What counts<textarea rows={2} maxLength={2000} value={form.description} onChange={(e) => set('description', e.target.value)} placeholder="Which course or certificate is accepted" /></label>
        <label className="small"><input type="checkbox" checked={form.active} onChange={(e) => set('active', e.target.checked)} /> Active (paused requirements are not tracked)</label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {req && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

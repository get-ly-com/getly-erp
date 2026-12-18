import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { ListFilter, Pill, Stat, confirmDelete, day, hasText, money, num, openRow, todayIso } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// Positions: plan the company by seats, not people. Each seat is a role profile (HR > Roles, which carries the grade
// from Compensation) in a department, reporting to another seat, with a budget. Vacant until someone fills it.
// From a vacant seat anyone who can edit starts a hiring request. Server side: hr.position_* in migration 7000.
export default function Positions() {
  return <AppShell><PositionsApp /></AppShell>;
}

type State = 'filled' | 'vacant' | 'frozen' | 'closed';
type Status = 'active' | 'frozen' | 'closed';
type Band = { min: number | null; max: number | null; currency: string };
type Position = {
  id: string; number: number; title: string; role_id: string; grade: string | null;
  department_id: string | null; department: string | null; location: string; reports_to_id: string | null; reports_to: string | null;
  fte: number; status: Status; state: State; employee_id: string | null; employee: string | null; filled_at: string | null; leaving_on: string | null;
  notes: string; budget_amount: number | null; pay: number | null; band: Band | null; pay_band: 'below' | 'inside' | 'above' | null;
  open_req_id: string | null; open_req_status: string | null; open_req_number: number | null;
};
type Data = {
  can_manage: boolean; can_see_pay: boolean; positions: Position[];
  roles: { id: string; title: string; grade: string | null; department_id: string | null; location: string; fte: number }[];
  departments: { id: string; name: string }[];
  employees: { id: string; name: string; job_title: string; position: string | null }[];
  stats: { open: number; filled: number; vacant: number; frozen: number; fte: number; budget: number | null; vacant_budget: number | null; people_without_position: number };
};

const STATE: Record<State, { label: string; tone: 'good' | 'warn' | 'bad' | 'info' | 'muted' }> = {
  filled: { label: 'Filled', tone: 'good' }, vacant: { label: 'Vacant', tone: 'warn' }, frozen: { label: 'Frozen', tone: 'info' }, closed: { label: 'Closed', tone: 'muted' }
};
const STATUS: Record<Status, string> = { active: 'Open', frozen: 'Frozen (keep the seat, don’t hire)', closed: 'Closed' };
const BAND: Record<string, { label: string; tone: 'good' | 'warn' | 'bad' }> = {
  below: { label: 'Below band', tone: 'warn' }, inside: { label: 'In band', tone: 'good' }, above: { label: 'Above band', tone: 'bad' }
};
const REQ: Record<string, string> = { draft: 'Hiring request in draft', submitted: 'Hiring request waiting for approval', approved: 'Hiring approved' };
type View = 'live' | 'vacant' | 'filled' | 'frozen' | 'all';
const TITLE = 'Positions';
const LINE = 'Every seat in the company, filled or not. Plan headcount and budget by seat, then hire into the vacant ones.';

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

function PositionsApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('live');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<Position | 'new' | null>(null);

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('hr', 'positions_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => { if (typeof router.query.id === 'string') setOpenId(router.query.id); }, [router.query.id]);

  if (!data) {
    return <Page>{error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={4} /><SkeletonTable rows={8} /></>}</Page>;
  }
  const manage = data.can_manage && canEdit;
  const matching = data.positions.filter((p) => hasText(q, p.title, p.department, p.employee, p.grade, `P-${p.number}`));
  const inView = (p: Position, v: View) => v === 'all' || (v === 'live' ? p.state !== 'closed' : p.state === v);
  const shown = matching.filter((p) => inView(p, view));
  const count = (v: View) => matching.filter((p) => inView(p, v)).length;
  const open = data.positions.find((p) => p.id === openId) || null;
  const close = () => { setOpenId(null); if (router.query.id) router.replace('/dashboard/hr/positions', undefined, { shallow: true }); };
  const fillPct = data.stats.filled + data.stats.vacant > 0 ? Math.round((100 * data.stats.filled) / (data.stats.filled + data.stats.vacant)) : null;

  return (
    <Page actions={manage && data.roles.length > 0 ? <button className="primary" onClick={() => setEditing('new')}>Add position</button> : undefined}>
      <div className="stats">
        <Stat label="Seats" value={data.stats.open} note={`${num(data.stats.fte, 1)} FTE planned`} />
        <Stat label="Filled" value={data.stats.filled} tone="good" note={fillPct !== null ? `${fillPct}% of open seats` : undefined} />
        <Stat label="Vacant" value={data.stats.vacant} tone={data.stats.vacant ? 'warn' : undefined}
          note={data.stats.vacant_budget ? `${num(data.stats.vacant_budget)} budget unspent` : data.stats.frozen ? `${data.stats.frozen} more frozen` : undefined} />
        {data.can_manage && (
          <Stat label="People without a seat" value={data.stats.people_without_position} tone={data.stats.people_without_position ? 'warn' : 'good'}
            note={data.stats.people_without_position ? 'Give each person a position' : 'Everyone has a seat'} />
        )}
      </div>

      {data.roles.length === 0 ? (
        <div className="card">
          <EmptyState icon="team" title="Write your roles first" line="A position is a seat for a role. Add role profiles (with their grade) under Roles and job descriptions, then come back to add seats."
            action={{ label: 'Go to Roles', onClick: () => router.push('/dashboard/hr/roles') }} />
        </div>
      ) : (
        <div className="card table-wrap">
          {data.positions.length === 0 ? (
            <EmptyState icon="users" title="No positions yet" line="Add a seat for each job you have or plan to have. Then put people in them, or hire into the empty ones."
              action={manage ? { label: 'Add position', onClick: () => setEditing('new') } : undefined} />
          ) : (
            <>
              <ListFilter<View> q={q} onQ={setQ} placeholder="Search positions or people" value={view} onChange={setView} shown={shown.length} noun="positions"
                options={[{ value: 'live', label: `Current (${count('live')})` }, { value: 'vacant', label: `Vacant (${count('vacant')})` },
                  { value: 'filled', label: `Filled (${count('filled')})` }, { value: 'frozen', label: `Frozen (${count('frozen')})` }, { value: 'all', label: `All (${count('all')})` }]} />
              {shown.length === 0 ? <EmptyState compact icon="search" title="No positions match" line="Try another search or filter." action={{ label: 'Show all', onClick: () => { setQ(''); setView('all'); } }} /> : (
                <table>
                  <thead><tr><th>Position</th><th>Department</th><th>Reports to</th><th>Who sits here</th>{data.can_manage && <th className="num">Budget</th>}{data.can_see_pay && <th>Pay</th>}<th>Status</th></tr></thead>
                  <tbody>
                    {shown.map((p) => (
                      <tr key={p.id} {...openRow(() => setOpenId(p.id))}>
                        <td className="wrap"><strong>{p.title}</strong><div className="muted small">P-{p.number}{p.grade ? ` · ${p.grade}` : ''}{Number(p.fte) < 1 ? ` · ${num(p.fte, 2)} FTE` : ''}</div></td>
                        <td>{p.department || '-'}</td>
                        <td className="wrap small">{p.reports_to || '-'}</td>
                        <td>{p.employee || <span className="muted">{p.open_req_status ? REQ[p.open_req_status] : '-'}</span>}
                          {p.leaving_on && <div className="small"><Pill tone="warn">Leaving {day(p.leaving_on)}</Pill></div>}</td>
                        {data.can_manage && <td className="num">{p.budget_amount !== null ? num(p.budget_amount) : '-'}</td>}
                        {data.can_see_pay && <td>{p.pay_band ? <Pill tone={BAND[p.pay_band].tone}>{BAND[p.pay_band].label}</Pill> : <span className="muted small">-</span>}</td>}
                        <td><Pill tone={STATE[p.state].tone}>{STATE[p.state].label}</Pill></td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              )}
            </>
          )}
        </div>
      )}

      <Drawer open={!!open} title={open?.title || ''} subtitle={open ? `P-${open.number} · ${STATE[open.state].label}` : ''} width={600} onClose={close}
        footer={open && manage ? <button onClick={() => setEditing(open)}>Edit</button> : undefined}>
        {open && <PositionDetail pos={open} data={data} canEdit={canEdit} onChanged={load} onDeleted={() => { close(); load(); }} />}
      </Drawer>

      {editing && <PositionForm pos={editing === 'new' ? null : editing} data={data} onClose={() => setEditing(null)}
        onSaved={(id) => { setEditing(null); load(); setOpenId(id); }} />}
    </Page>
  );
}

function PositionDetail({ pos, data, canEdit, onChanged, onDeleted }: { pos: Position; data: Data; canEdit: boolean; onChanged: () => void; onDeleted: () => void }) {
  const router = useRouter();
  const manage = data.can_manage && canEdit;
  const [person, setPerson] = useState('');
  const [from, setFrom] = useState(todayIso());
  const { busy, run } = useSubmit();
  useEffect(() => { setPerson(''); setFrom(todayIso()); }, [pos.id]);
  const act = (name: string, params: Record<string, unknown>, done: string, after?: (r: any) => void) => run(async () => {
    try { const r = await rpc('hr', name, params); toast.success(done); onChanged(); after?.(r); } catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
  });
  const remove = () => run(async () => {
    if (!(await confirmDelete(`position P-${pos.number}`))) return;
    try { await rpc('hr', 'position_delete', { p_id: pos.id }); toast.success('Position deleted'); onDeleted(); } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
  });
  const moving = data.employees.find((e) => e.id === person)?.position;
  const cur = pos.band?.currency || 'USD';

  return (
    <div>
      {manage && pos.state === 'vacant' && (
        <div className={g.section}>
          <h4>Fill this seat</h4>
          <div className={g.fields}>
            <div className="form-grid">
              <label>Person<select value={person} onChange={(e) => setPerson(e.target.value)}>
                <option value="">Choose someone</option>
                {data.employees.map((e) => <option key={e.id} value={e.id}>{e.name}{e.position ? ` (now in ${e.position})` : e.job_title ? ` (${e.job_title})` : ''}</option>)}
              </select></label>
              <label>From<input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
            </div>
            {moving && <p className="muted small" style={{ margin: 0 }}>They move out of {moving}, which becomes vacant.</p>}
            <p className="muted small" style={{ margin: 0 }}>Their job title becomes {pos.title}{pos.department ? ` and their department ${pos.department}` : ''}.</p>
            <div className={g.actions}>
              <button className="primary small" disabled={busy || !person} onClick={() => act('position_fill', { p_id: pos.id, p_employee: person, p_from: from }, 'Seat filled')}>Put them in this seat</button>
            </div>
          </div>
        </div>
      )}
      {manage && pos.state === 'vacant' && <InsideFirst pos={pos} onPick={setPerson} />}
      {pos.state === 'vacant' && canEdit && (
        <div className={g.section}>
          {pos.open_req_id ? (
            <p className="notice" style={{ margin: 0 }}>{REQ[pos.open_req_status || 'draft']}: <Link href={`/dashboard/hr/requisitions?id=${pos.open_req_id}`}>REQ-{pos.open_req_number}</Link></p>
          ) : (
            <div className={g.actions}>
              <button className={manage ? 'small' : 'primary small'} disabled={busy}
                onClick={() => act('position_request_hire', { p_id: pos.id }, 'Hiring request started', (id) => router.push(`/dashboard/hr/requisitions?id=${id}`))}>
                Ask to hire for this seat
              </button>
            </div>
          )}
        </div>
      )}
      <div className={g.section}>
        <dl className={g.kv}>
          <div><dt>Role</dt><dd><Link href={`/dashboard/hr/roles?id=${pos.role_id}`}>{pos.title}</Link>{pos.grade ? `, grade ${pos.grade}` : ''}</dd></div>
          <div><dt>Department</dt><dd>{pos.department || '-'}</dd></div>
          <div><dt>Reports to</dt><dd>{pos.reports_to || '-'}</dd></div>
          <div><dt>Location</dt><dd>{pos.location || '-'}</dd></div>
          <div><dt>FTE</dt><dd>{Number(pos.fte) === 1 ? 'Full time (1.0)' : num(pos.fte, 2)}</dd></div>
          <div><dt>Status</dt><dd>{STATUS[pos.status]}</dd></div>
          <div><dt>Who sits here</dt><dd>{pos.employee ? <Link href={`/dashboard/hr/employee/${pos.employee_id}`}>{pos.employee}</Link> : 'Nobody'}{pos.filled_at ? `, since ${day(pos.filled_at)}` : ''}</dd></div>
          {data.can_manage && <div><dt>Yearly budget</dt><dd>{pos.budget_amount !== null ? num(pos.budget_amount) : '-'}</dd></div>}
          {data.can_see_pay && pos.band && <div><dt>Pay band</dt><dd>{pos.band.min !== null ? money(pos.band.min, cur) : '?'} to {pos.band.max !== null ? money(pos.band.max, cur) : '?'}</dd></div>}
          {data.can_see_pay && pos.pay !== null && <div><dt>Their pay</dt><dd>{money(pos.pay, cur)} a year{pos.pay_band ? <> <Pill tone={BAND[pos.pay_band].tone}>{BAND[pos.pay_band].label}</Pill></> : null}</dd></div>}
        </dl>
      </div>
      {pos.notes && <div className={g.section}><h4>Notes</h4><pre className={g.doc}>{pos.notes}</pre></div>}
      {manage && (
        <div className={g.actions}>
          {pos.state === 'filled' && <button className="small" disabled={busy} onClick={() => act('position_fill', { p_id: pos.id, p_employee: null }, 'Seat is now vacant')}>Make vacant</button>}
          {pos.state === 'frozen' && <button className="small" disabled={busy} onClick={() => act('position_save', { p_id: pos.id, p_data: formOf(pos, { status: 'active' }) }, 'Position reopened')}>Reopen</button>}
          {pos.state === 'vacant' && <button className="small" disabled={busy} onClick={() => act('position_save', { p_id: pos.id, p_data: formOf(pos, { status: 'frozen' }) }, 'Position frozen')}>Freeze</button>}
          {!pos.employee_id && <button className="small danger" disabled={busy} onClick={remove}>Delete</button>}
        </div>
      )}
    </div>
  );
}

type Inside = {
  skill_count: number;
  posting: { id: string; closes_on: string | null; interested: number } | null;
  matches: { employee_id: string; name: string; job_title: string | null; match: { score: number | null; why: string } }[];
};

const IN_TWO_WEEKS = () => new Date(Date.now() + 14 * 864e5).toISOString().slice(0, 10);

// Staff get first look at a vacant seat: best skill matches inside, and a posting on the Opportunities board.
function InsideFirst({ pos, onPick }: { pos: Position; onPick: (employeeId: string) => void }) {
  const [info, setInfo] = useState<Inside | null>(null);
  const [error, setError] = useState('');
  const [closes, setCloses] = useState(IN_TWO_WEEKS());
  const { busy, run } = useSubmit();
  const load = useCallback(async () => {
    try { setInfo(await rpc('hr', 'position_inside', { p_id: pos.id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [pos.id]);
  useEffect(() => { setInfo(null); load(); }, [load]);
  const post = () => run(async () => {
    try { await rpc('hr', 'position_post_inside', { p_id: pos.id, p_closes: closes || null }); toast.success('Posted to staff'); load(); }
    catch (err: any) { toast.error('Couldn’t post it', { detail: err.message }); }
  });

  if (error) return <div className={g.section}><ErrorNotice message={error} /></div>;
  if (!info) return null;
  return (
    <div className={g.section}>
      <h4>Look inside first</h4>
      {info.skill_count === 0 ? (
        <p className="muted small">This role has no skills set, so we can’t suggest people. <Link href="/dashboard/hr/skills">Add skills to the role</Link>.</p>
      ) : info.matches.length === 0 ? (
        <p className="muted small">Nobody on staff has the skills for this role yet.</p>
      ) : (
        <ul className={g.list}>
          {info.matches.map((m) => (
            <li key={m.employee_id}>
              <strong>{m.name}</strong>{m.job_title ? <span className="muted"> · {m.job_title}</span> : null}{' '}
              <Pill tone={(m.match.score ?? 0) >= 70 ? 'good' : 'warn'}>{m.match.score}% match</Pill>
              <div className="muted small">{m.match.why}</div>
              <button className="small" onClick={() => onPick(m.employee_id)}>Choose for this seat</button>
            </li>
          ))}
        </ul>
      )}
      {info.posting ? (
        <p className="notice" style={{ margin: 0 }}>
          Posted to staff{info.posting.closes_on ? ` until ${day(info.posting.closes_on)}` : ''}. {info.posting.interested} interested.{' '}
          <Link href="/dashboard/hr/opportunities">See who</Link>. Accepting someone there puts them in this seat.
        </p>
      ) : (
        <div className={g.fields}>
          <div className="form-grid">
            <label>Open to staff until<input type="date" value={closes} min={todayIso()} onChange={(e) => setCloses(e.target.value)} /></label>
          </div>
          <div className={g.actions}>
            <button className="small" disabled={busy} onClick={post}>Post to staff first</button>
          </div>
        </div>
      )}
    </div>
  );
}

const formOf = (p: Position | null, over: Partial<Record<string, string>> = {}) => ({
  role_id: p?.role_id || '', department_id: p?.department_id || '', reports_to_id: p?.reports_to_id || '', location: p?.location || '',
  fte: p ? String(p.fte) : '1', budget_amount: p?.budget_amount != null ? String(p.budget_amount) : '', status: p?.status || 'active', notes: p?.notes || '',
  ...over
});

function PositionForm({ pos, data, onClose, onSaved }: { pos: Position | null; data: Data; onClose: () => void; onSaved: (id: string) => void }) {
  const [form, setForm] = useState(formOf(pos));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((f) => ({ ...f, [k]: v }));
  const pickRole = (id: string) => {
    const r = data.roles.find((x) => x.id === id);
    setForm((f) => ({ ...f, role_id: id, department_id: f.department_id || r?.department_id || '', location: f.location || r?.location || '',
      fte: pos ? f.fte : String(r?.fte ?? 1) }));
  };
  const managers = data.positions.filter((p) => p.id !== pos?.id && p.status !== 'closed');

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        setError('');
        const id = await rpc<string>('hr', 'position_save', { p_id: pos?.id || null, p_data: form });
        toast.success(pos ? 'Position saved' : 'Position added');
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={pos ? `Edit P-${pos.number}` : 'Add position'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Role<select required value={form.role_id} onChange={(e) => pickRole(e.target.value)}>
            <option value="">Choose a role</option>
            {data.roles.map((r) => <option key={r.id} value={r.id}>{r.title}{r.grade ? ` (${r.grade})` : ''}</option>)}
          </select></label>
          <label>Department<select value={form.department_id} onChange={(e) => set('department_id', e.target.value)}>
            <option value="">None</option>{data.departments.map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}</select></label>
          <label>Reports to<select value={form.reports_to_id} onChange={(e) => set('reports_to_id', e.target.value)}>
            <option value="">Nobody (top of the tree)</option>
            {managers.map((p) => <option key={p.id} value={p.id}>P-{p.number} {p.title}{p.employee ? ` (${p.employee})` : ''}</option>)}
          </select></label>
          <label>Location<input maxLength={120} value={form.location} onChange={(e) => set('location', e.target.value)} placeholder="Dubai office" /></label>
          <label>FTE<input type="number" min={0.05} max={1} step={0.05} required value={form.fte} onChange={(e) => set('fte', e.target.value)} /></label>
          <label>Yearly budget<input type="number" min={0} step={1} value={form.budget_amount} onChange={(e) => set('budget_amount', e.target.value)} placeholder="Total yearly cost for this seat" /></label>
          {pos && <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}>
            {Object.entries(STATUS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>}
        </div>
        {pos?.employee && form.status === 'closed' && <p className="notice" style={{ margin: 0 }}>Closing it takes {pos.employee} out of this seat.</p>}
        <label>Notes<textarea maxLength={2000} rows={3} value={form.notes} onChange={(e) => set('notes', e.target.value)} placeholder="Why this seat exists, funding, anything HR should know" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy || !form.role_id}>{pos ? 'Save' : 'Add position'}</button>
        </div>
      </form>
    </Modal>
  );
}

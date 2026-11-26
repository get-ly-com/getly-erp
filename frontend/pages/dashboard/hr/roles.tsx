import { FormEvent, useEffect, useMemo, useState } from 'react';
import { useRouter } from 'next/router';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc, rpcMaybe } from '@/lib/db';
import { WORK_MODES, WORK_TYPES } from '@/lib/people';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Job descriptions and role profiles. Each profile is the written job: purpose, responsibilities, skills, qualifications,
// competencies, KPIs and hours, with its grade from Compensation and its required training from the training matrix.
// Staff are matched to a profile by job title, with a manual override. Members see their own approved profile.
export default function Roles() {
  return <AppShell><RolesApp /></AppShell>;
}

type Tab = 'roles' | 'people' | 'titles';

const LEVELS: Record<number, string> = { 1: 'Basic', 2: 'Developing', 3: 'Proficient', 4: 'Advanced', 5: 'Expert' };
const STATUS: Record<string, { label: string; badge: string }> = {
  draft: { label: 'Draft', badge: 'draft' },
  active: { label: 'Active', badge: 'active' },
  archived: { label: 'Archived', badge: 'archived' },
};
const SOURCE: Record<string, string> = { title: 'Matched on job title', manual: 'Set by hand', none: 'No profile, set by hand' };
const APPLIES: Record<string, string> = { job_title: 'This job title', department: 'Whole department', everyone: 'Everyone' };

const band = (b: any) => {
  if (b.min == null || b.max == null) return b.currency;
  try { return `${money(b.min, b.currency)} to ${money(b.max, b.currency)}`; } catch { return `${b.currency} ${Number(b.min).toLocaleString()} to ${Number(b.max).toLocaleString()}`; }
};

function RolesApp() {
  const router = useRouter();
  const viewId = typeof router.query.role === 'string' ? router.query.role : '';
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('roles');
  const [q, setQ] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc('hr', 'roles_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const act = (work: () => Promise<any>, done: string, detail?: string) => run(async () => {
    try {
      const result = await work();
      toast.success(done, detail ? { detail } : undefined);
      await load();
      return result ?? true;
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
      return false;
    }
  });

  const open = (id: string | null) => router.push(id ? { pathname: router.pathname, query: { role: id } } : { pathname: router.pathname }, undefined, { shallow: true });
  const manager = data?.role === 'manager';
  const roles: any[] = data?.roles || [];
  const needle = q.trim().toLowerCase();
  const match = (text: string) => !needle || text.toLowerCase().includes(needle);

  const saveRole = async (form: any) => {
    const id = await act(() => rpc('hr', 'role_save', { p_data: form }), form.id ? 'Role profile saved' : 'Role profile added', form.title);
    if (id) { setEditing(null); if (!form.id && typeof id === 'string') open(id); }
    return !!id;
  };
  const starter = () => act(() => rpc('hr', 'role_starter'), 'Starter roles added', 'They are drafts. Check each one, then approve it.');

  const head = (
    <div className="page-head no-print">
      <div>
        <h1>Roles and job descriptions</h1>
        <p className="muted">{manager ? 'The written job for each role: what it is for, what it does, the skills and training it needs, and who is in it.' : 'Your job description: what your role is for, what it involves and the training it needs.'}</p>
      </div>
      {manager && !viewId && (
        <div className="row-actions">
          <button className="always" onClick={starter} disabled={busy}>Add starter roles</button>
          <button className="primary always" onClick={() => setEditing(blankRole())}><Icon name="plus" size={15} /> New role</button>
        </div>
      )}
    </div>
  );

  if (!data) return <div className="stack"><div className="no-print"><HrNav /></div>{head}{error ? <ErrorNotice title="Roles didn’t load" message={error} onRetry={load} /> : <><SkeletonStats count={4} /><SkeletonTable rows={5} columns={6} /></>}</div>;

  // One profile: the printable job description
  if (viewId || !manager) {
    const id = viewId || data.my_role_id;
    return (
      <div className="stack">
        <div className="no-print"><HrNav /></div>
        {head}
        {!id ? (
          <div className="card"><EmptyState icon="hr" title="No job description yet" line="Your role does not have an approved job description yet. Ask HR if you need one." /></div>
        ) : (
          <RoleView key={id} id={id} data={data} manager={manager} busy={busy} act={act} onBack={manager ? () => open(null) : undefined}
            onEdit={(role) => setEditing(toForm(role))} onDeleted={() => open(null)} />
        )}
        {editing && manager && <RoleDrawer role={editing} data={data} busy={busy} onClose={() => setEditing(null)} onSave={saveRole} />}
      </div>
    );
  }

  const stats = data.stats || {};
  const employees: any[] = data.employees || [];
  const current = employees.filter((e) => !e.left);
  const titles: any[] = data.unmatched_titles || [];
  const tabs: [Tab, string][] = [['roles', 'Roles'], ['people', 'Staff'], ['titles', `Job titles with no profile${titles.length ? ` (${titles.length})` : ''}`]];

  const setEmployee = (e: any, value: string) => {
    const mode = value === 'auto' ? 'auto' : value === 'none' ? 'none' : 'role';
    act(() => rpc('hr', 'role_set_employee', { p_employee: e.id, p_mode: mode, p_role: mode === 'role' ? value : null }), 'Role updated', e.name);
  };

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={load} />}

      <div className="stats">
        <div className="card"><div className="stat-label">Role profiles</div><div className="stat-value">{stats.roles ?? 0}</div><div className="muted">{stats.active ?? 0} active</div></div>
        <div className="card"><div className="stat-label">Awaiting approval</div><div className="stat-value" style={stats.awaiting ? { color: 'var(--warn)' } : undefined}>{stats.awaiting ?? 0}</div><div className="muted">New or changed since approval</div></div>
        <div className="card"><div className="stat-label">Staff with a profile</div><div className="stat-value">{stats.covered ?? 0} of {stats.staff ?? 0}</div><div className="muted">{stats.manual ? `${stats.manual} set by hand` : 'Matched on job title'}</div></div>
        <div className="card"><div className="stat-label">Titles with no profile</div><div className="stat-value">{titles.length}</div><div className="muted">Job titles staff have today</div></div>
      </div>

      <div className="tabs" role="tablist">
        {tabs.map(([key, label]) => (
          <button key={key} role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
        ))}
      </div>

      {tab !== 'titles' && <input type="search" aria-label="Search" placeholder={tab === 'roles' ? 'Search title, department or grade' : 'Search name, job title or role'} value={q} onChange={(e) => setQ(e.target.value)} style={{ maxWidth: 360 }} />}

      {tab === 'roles' && (roles.length === 0 ? (
        <div className="card"><EmptyState icon="hr" title="No role profiles yet" line="Write a profile for each job, or start from 15 common roles and edit them to fit."
          action={{ label: 'Add starter roles', onClick: starter }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Role</th><th>Department</th><th>Reports to</th><th>Grade</th><th>Headcount</th><th>Status</th></tr></thead>
            <tbody>
              {roles.filter((r) => match(`${r.title} ${r.department || ''} ${r.grade_code || ''} ${r.grade || ''}`)).map((r) => (
                <tr key={r.id} style={{ cursor: 'pointer' }} onClick={() => open(r.id)}>
                  <td className="wrap"><Link href={`/dashboard/hr/roles?role=${r.id}`} onClick={(e) => e.stopPropagation()}><b>{r.title}</b></Link>
                    <div className="muted small">{[WORK_MODES[r.work_mode], WORK_TYPES[r.employment_type], r.location].filter(Boolean).join(' · ')}</div></td>
                  <td>{r.department || <span className="muted">None</span>}</td>
                  <td className="wrap">{r.reports_to || <span className="muted">None</span>}</td>
                  <td>{r.grade_code ? `${r.grade_code}${r.grade && r.grade !== r.grade_code ? `, ${r.grade}` : ''}` : <span className="muted">Not set</span>}</td>
                  <td>{r.headcount}{r.open_jobs > 0 && <div className="muted small">{r.open_jobs} hiring</div>}</td>
                  <td>
                    <span className={`badge ${STATUS[r.status]?.badge}`}>{STATUS[r.status]?.label}</span>
                    <div className="muted small">{r.approved ? `Version ${r.version}, from ${formatDate(r.effective_date)}` : r.status === 'archived' ? `Version ${r.version}` : `Version ${r.version} needs approval`}</div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}

      {tab === 'people' && (current.length === 0 ? <div className="card"><EmptyState compact icon="hr" title="No current staff" line="Add employees in People to match them to a role." /></div> : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Person</th><th>Job title</th><th>Role profile</th></tr></thead>
            <tbody>
              {current.filter((e) => match(`${e.name} ${e.job_title || ''} ${e.role || ''}`)).map((e) => {
                const titleMatch = roles.find((r) => r.status !== 'archived' && e.job_title && r.title.trim().toLowerCase() === String(e.job_title).trim().toLowerCase());
                const value = e.source === 'manual' ? e.role_id : e.source === 'none' ? 'none' : 'auto';
                return (
                  <tr key={e.id}>
                    <td className="wrap"><b>{e.name}</b>{e.department && <div className="muted small">{e.department}</div>}</td>
                    <td className="wrap">{e.job_title || <span className="muted">No job title</span>}</td>
                    <td className="wrap">
                      <select aria-label={`Role profile for ${e.name}`} value={value} disabled={busy} onChange={(ev) => setEmployee(e, ev.target.value)} style={{ maxWidth: 280 }}>
                        <option value="auto">{titleMatch ? `Match on job title: ${titleMatch.title}` : 'Match on job title (no match)'}</option>
                        {roles.filter((r) => r.status !== 'archived').map((r) => <option key={r.id} value={r.id}>{r.title}</option>)}
                        <option value="none">No profile</option>
                      </select>
                      {e.source && <div className="muted small">{SOURCE[e.source]}</div>}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      ))}

      {tab === 'titles' && (titles.length === 0 ? <div className="card"><EmptyState compact icon="hr" title="Every job title has a profile" line="Staff whose job title matches no profile, and who are not set by hand, show here." /></div> : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Job title</th><th>Staff</th><th /></tr></thead>
            <tbody>
              {titles.map((t) => (
                <tr key={t.title}>
                  <td className="wrap"><b>{t.title}</b></td>
                  <td>{t.count}</td>
                  <td className="row-actions"><button className="small primary" onClick={() => setEditing({ ...blankRole(), title: t.title, department_id: t.department_id || '' })}>Write a profile</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}

      {editing && <RoleDrawer role={editing} data={data} busy={busy} onClose={() => setEditing(null)} onSave={saveRole} />}
    </div>
  );
}

const blankRole = () => ({
  title: '', department_id: '', reports_to_id: '', grade_id: '', level_id: '', location: '', work_mode: 'on_site', employment_type: 'full_time',
  purpose: '', responsibilities: '', skills_required: '', skills_preferred: '', quals_required: '', quals_preferred: '',
  competencies: [{ name: '', level: 3 }], kpis: [{ name: '', target: '' }], working_hours: '', hours_per_week: '', status: 'draft', notes: '',
});
const lines = (list: any) => (Array.isArray(list) ? list.join('\n') : '');
const toForm = (r: any) => ({
  id: r.id, title: r.title, department_id: r.department_id || '', reports_to_id: r.reports_to_id || '', grade_id: r.grade_id || '', level_id: r.level_id || '',
  location: r.location || '', work_mode: r.work_mode, employment_type: r.employment_type, purpose: r.purpose || '',
  responsibilities: lines(r.responsibilities), skills_required: lines(r.skills_required), skills_preferred: lines(r.skills_preferred),
  quals_required: lines(r.quals_required), quals_preferred: lines(r.quals_preferred),
  competencies: r.competencies?.length ? r.competencies : [{ name: '', level: 3 }], kpis: r.kpis?.length ? r.kpis : [{ name: '', target: '' }],
  working_hours: r.working_hours || '', hours_per_week: r.hours_per_week ?? '', status: r.status, notes: r.notes || '',
  approved: r.approved, version: r.version, old_title: r.title, matched: (r.employees || []).filter((e: any) => e.source === 'title').length,
});
const split = (text: string) => text.split('\n').map((x) => x.replace(/^[-*•\s]+/, '').trim()).filter(Boolean);

function RoleView({ id, data, manager, busy, act, onBack, onEdit, onDeleted }: {
  id: string; data: any; manager: boolean; busy: boolean; act: (work: () => Promise<any>, done: string, detail?: string) => Promise<any>;
  onBack?: () => void; onEdit: (role: any) => void; onDeleted: () => void;
}) {
  const router = useRouter();
  const [role, setRole] = useState<any>(null);
  const [error, setError] = useState('');
  const [approving, setApproving] = useState(false);
  const [posting, setPosting] = useState(false);
  const [training, setTraining] = useState(false);

  const load = async () => {
    try {
      const found = await rpcMaybe('hr', 'role_get', { p_id: id });
      if (!found) { setError('This role was not found. It may have been deleted.'); return; }
      setRole(found);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, [id, data]);

  if (error) return <ErrorNotice title="That role didn’t load" message={error} onRetry={load} />;
  if (!role) return <SkeletonTable rows={6} columns={2} />;

  // act reloads the overview, and this view reloads whenever the overview changes
  const again = act;
  const remove = async () => {
    if (!(await confirmDialog(`Delete the ${role.title} profile? Staff on it go back to matching on job title. Approved versions are deleted too. This cannot be undone.`))) return;
    if (await act(() => rpc('hr', 'role_delete', { p_id: role.id }), 'Role profile deleted', role.title)) onDeleted();
  };
  const removeTraining = async (t: any) => {
    if (!(await confirmDialog(`Stop requiring ${t.name} for ${role.title}? Training records already kept stay in the training matrix.`))) return;
    again(() => rpc('learning', 'delete_requirement', { p_id: t.id }), 'Training requirement removed', t.name);
  };

  const list = (title: string, items: string[]) => items?.length ? (
    <section><h3>{title}</h3><ul>{items.map((x, i) => <li key={i}>{x}</li>)}</ul></section>
  ) : null;

  return (
    <>
      <div className="row-actions no-print" style={{ flexWrap: 'wrap' }}>
        {onBack && <button onClick={onBack}><Icon name="chevron-left" size={15} /> All roles</button>}
        <button onClick={() => window.print()}>Print job description</button>
        {manager && <button onClick={() => onEdit(role)}>Edit</button>}
        {manager && !role.approved && role.status !== 'archived' && <button className="primary" onClick={() => setApproving(true)}><Icon name="check" size={15} /> Approve version {role.version}</button>}
        {manager && role.status !== 'archived' && <button onClick={() => setPosting(true)}>Use for a job posting</button>}
        {manager && <button className="ghost" onClick={remove} disabled={busy}>Delete</button>}
      </div>

      {manager && !role.approved && role.status !== 'archived' && (
        <p className="notice no-print" role="status">Version {role.version} is not approved yet{role.versions?.length ? `. Version ${role.versions[0].version} was approved on ${formatDate(role.versions[0].approved_at)}` : ''}. Staff see a profile only once it is active.</p>
      )}

      <article className="card stack" style={{ gap: 16 }}>
        <header>
          <div className="muted small">Job description</div>
          <h2 style={{ margin: '4px 0' }}>{role.title}</h2>
          <div className="muted">{[role.department, WORK_MODES[role.work_mode], WORK_TYPES[role.employment_type], role.location].filter(Boolean).join(' · ')}</div>
          {role.is_mine && <span className="badge active" style={{ marginTop: 6 }}>Your role</span>}
        </header>

        <div className="form-grid">
          <div><div className="stat-label">Reports to</div>{role.reports_to || <span className="muted">Not set</span>}</div>
          <div><div className="stat-label">Direct reports</div>{role.direct_reports?.length ? role.direct_reports.join(', ') : <span className="muted">None</span>}</div>
          <div><div className="stat-label">Grade</div>{role.grade_code ? `${role.grade_code}${role.grade && role.grade !== role.grade_code ? `, ${role.grade}` : ''}` : <span className="muted">Not set</span>}
            {role.level && <div className="muted small">{[role.family, role.level].filter(Boolean).join(', ')}</div>}
            {role.bands?.length > 0 && <div className="muted small">{role.bands.map(band).join(' · ')}</div>}</div>
          <div><div className="stat-label">Working hours</div>{role.working_hours || <span className="muted">Not set</span>}{role.hours_per_week != null && <div className="muted small">{Number(role.hours_per_week)} hours a week</div>}</div>
          <div><div className="stat-label">Version</div>{role.version} {role.approved ? <span className="muted small">approved by {role.approved_by || 'a manager'} on {formatDate(role.approved_at)}</span> : <span className="badge waiting">Not approved</span>}</div>
          <div><div className="stat-label">Effective from</div>{role.effective_date ? formatDate(role.effective_date) : <span className="muted">Not set</span>}</div>
        </div>

        {role.purpose && <section><h3>Purpose</h3><p style={{ whiteSpace: 'pre-wrap', margin: 0 }}>{role.purpose}</p></section>}
        {list('Key responsibilities', role.responsibilities)}
        {list('Skills needed', role.skills_required)}
        {list('Skills that help', role.skills_preferred)}
        {list('Qualifications and experience needed', role.quals_required)}
        {list('Qualifications that help', role.quals_preferred)}

        {role.competencies?.length > 0 && (
          <section><h3>Competencies</h3>
            <table><thead><tr><th>Competency</th><th>Level expected</th></tr></thead>
              <tbody>{role.competencies.map((c: any) => <tr key={c.name}><td>{c.name}</td><td>{c.level} of 5, {LEVELS[c.level]}</td></tr>)}</tbody></table>
          </section>
        )}
        {role.kpis?.length > 0 && (
          <section><h3>How success is measured</h3>
            <table><thead><tr><th>KPI</th><th>Target</th></tr></thead>
              <tbody>{role.kpis.map((k: any, i: number) => <tr key={i}><td>{k.name}</td><td>{k.target || <span className="muted">Not set</span>}</td></tr>)}</tbody></table>
          </section>
        )}

        <section>
          <div className="row-actions" style={{ justifyContent: 'space-between' }}>
            <h3 style={{ margin: 0 }}>Required training</h3>
            {manager && data.can_train && <button className="small no-print" onClick={() => setTraining(true)}><Icon name="plus" size={14} /> Add training</button>}
          </div>
          {role.training?.length ? (
            <table><thead><tr><th>Training</th><th>Applies to</th><th>Renew</th>{manager && data.can_train && <th className="no-print" />}</tr></thead>
              <tbody>{role.training.map((t: any) => (
                <tr key={t.id}>
                  <td className="wrap">{t.name}{t.notes && <div className="muted small">{t.notes}</div>}</td>
                  <td>{APPLIES[t.applies_to] || t.applies_to}</td>
                  <td>{t.renew_months ? `Every ${t.renew_months} months` : 'Once'}</td>
                  {manager && data.can_train && <td className="row-actions no-print">{t.own && <button className="small ghost" disabled={busy} onClick={() => removeTraining(t)}>Remove</button>}</td>}
                </tr>
              ))}</tbody></table>
          ) : <p className="muted" style={{ margin: '6px 0 0' }}>No training is set for this role in the training matrix.</p>}
          {manager && <p className="muted small no-print" style={{ marginBottom: 0 }}>From the <Link href="/dashboard/hr/learning/matrix">training matrix</Link>. Training set for the whole department or for everyone shows here too.</p>}
        </section>
      </article>

      {manager && (
        <div className="card stack no-print">
          <h3 style={{ margin: 0 }}>Staff in this role ({role.headcount})</h3>
          {role.employees?.length ? (
            <div className="table-wrap"><table><thead><tr><th>Person</th><th>Job title</th><th>How</th></tr></thead>
              <tbody>{role.employees.map((e: any) => (
                <tr key={e.id}><td className="wrap">{e.name}{e.left && <span className="badge archived" style={{ marginLeft: 6 }}>Has left</span>}</td>
                  <td className="wrap">{e.job_title || <span className="muted">None</span>}</td><td>{SOURCE[e.source]}</td></tr>
              ))}</tbody></table></div>
          ) : <p className="muted" style={{ margin: 0 }}>No one yet. Staff whose job title is {role.title} join automatically, or set someone by hand under Staff.</p>}

          <h3 style={{ margin: '8px 0 0' }}>Job postings</h3>
          {role.jobs?.length ? (
            <ul style={{ margin: 0 }}>{role.jobs.map((j: any) => (
              <li key={j.id}><Link href={`/dashboard/hr/recruitment/${j.id}`}>Job {j.job_number}: {j.title}</Link> <span className="muted small">{j.status}, {j.openings} to hire{j.linked ? '' : ', same title'}</span></li>
            ))}</ul>
          ) : <p className="muted" style={{ margin: 0 }}>None yet. Use for a job posting to start one from this profile.</p>}

          {role.versions?.length > 0 && (
            <>
              <h3 style={{ margin: '8px 0 0' }}>Approved versions</h3>
              <ul style={{ margin: 0 }}>{role.versions.map((v: any) => (
                <li key={v.version}>Version {v.version}, approved by {v.approved_by || 'a manager'} on {formatDate(v.approved_at)}, effective {formatDate(v.effective_date)}</li>
              ))}</ul>
            </>
          )}
        </div>
      )}

      {approving && <ApproveDrawer role={role} busy={busy} onClose={() => setApproving(false)}
        onSave={async (date) => { if (await again(() => rpc('hr', 'role_approve', { p_id: role.id, p_effective: date }), `Version ${role.version} approved`, role.title)) setApproving(false); }} />}
      {posting && <PostingDrawer role={role} data={data} busy={busy} onClose={() => setPosting(false)}
        onSave={async (form) => {
          const job = await act(() => rpc('hr', 'role_post_job', { p_role: role.id, p_data: form }), 'Job posting added', 'It stays a draft until you open it in Recruitment.');
          if (job && job.id) router.push(`/dashboard/hr/recruitment/${job.id}`);
        }} />}
      {training && <TrainingDrawer role={role} courses={data.courses || []} busy={busy} onClose={() => setTraining(false)}
        onSave={async (form) => {
          if (await again(() => rpc('learning', 'save_requirement', { p_data: { ...form, applies_to: 'job_title', job_title: role.title } }), 'Training added', `Required for ${role.title}`)) setTraining(false);
        }} />}
    </>
  );
}

function RoleDrawer({ role, data, busy, onClose, onSave }: { role: any; data: any; busy: boolean; onClose: () => void; onSave: (form: any) => Promise<boolean> }) {
  const [form, setForm] = useState<any>(role);
  const [renameStaff, setRenameStaff] = useState(true);
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const renamed = !!role.id && form.title.trim().toLowerCase() !== String(role.old_title || '').trim().toLowerCase();
  const others = (data.roles || []).filter((r: any) => r.id !== role.id && r.status !== 'archived');
  const grade = (data.grades || []).find((g: any) => g.id === form.grade_id);
  const levels = useMemo(() => (data.levels || []).filter((l: any) => !form.grade_id || !l.grade_id || l.grade_id === form.grade_id), [data.levels, form.grade_id]);

  const setRow = (key: 'competencies' | 'kpis', i: number, patch: any) => set({ [key]: form[key].map((x: any, n: number) => (n === i ? { ...x, ...patch } : x)) });
  const addRow = (key: 'competencies' | 'kpis') => set({ [key]: [...form[key], key === 'kpis' ? { name: '', target: '' } : { name: '', level: 3 }] });
  const dropRow = (key: 'competencies' | 'kpis', i: number) => set({ [key]: form[key].filter((_: any, n: number) => n !== i) });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const { approved, version, old_title, matched, ...rest } = form;
    onSave({
      ...rest,
      responsibilities: split(form.responsibilities), skills_required: split(form.skills_required), skills_preferred: split(form.skills_preferred),
      quals_required: split(form.quals_required), quals_preferred: split(form.quals_preferred),
      competencies: form.competencies.filter((c: any) => c.name.trim()).map((c: any) => ({ name: c.name, level: Number(c.level) || 3 })),
      kpis: form.kpis.filter((k: any) => k.name.trim()),
      hours_per_week: form.hours_per_week === '' ? null : form.hours_per_week,
      rename_employees: renamed && renameStaff,
    });
  };
  const area = (key: string, label: string, hint: string, rows = 4) => (
    <label style={{ gridColumn: '1 / -1' }}>{label}
      <textarea rows={rows} maxLength={20000} placeholder={hint} value={form[key]} onChange={(e) => set({ [key]: e.target.value })} />
      <span className="muted small">One per line</span>
    </label>
  );

  return (
    <Drawer open width={640} title={role.id ? 'Edit role profile' : 'New role profile'} subtitle={role.id ? `${role.title}, version ${role.version}` : 'The written job description for one role'} onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" form="role-profile" disabled={busy}>{role.id ? 'Save' : 'Add role'}</button>
      </>}>
      <form id="role-profile" className="form-grid" onSubmit={submit}>
        {role.id && role.approved && <p className="notice small" style={{ gridColumn: '1 / -1' }}>Version {role.version} is approved. Changing the job description starts version {role.version + 1}, which needs approving again.</p>}
        <label style={{ gridColumn: '1 / -1' }}>Job title<input required maxLength={120} placeholder="Sales executive" value={form.title} onChange={(e) => set({ title: e.target.value })} />
          <span className="muted small">Staff with this exact job title are matched to the profile.</span></label>
        {renamed && (
          <label className="check" style={{ gridColumn: '1 / -1' }}>
            <input type="checkbox" checked={renameStaff} onChange={(e) => setRenameStaff(e.target.checked)} />
            Also change the job title of staff matched by {role.old_title}{role.matched ? ` (${role.matched})` : ''}, so they stay on this profile. Training set for the old title moves across.
          </label>
        )}
        <label>Department
          <select value={form.department_id} onChange={(e) => set({ department_id: e.target.value })}>
            <option value="">None</option>
            {(data.departments || []).map((d: any) => <option key={d.id} value={d.id}>{d.name}</option>)}
          </select>
        </label>
        <label>Reports to
          <select value={form.reports_to_id} onChange={(e) => set({ reports_to_id: e.target.value })}>
            <option value="">No one</option>
            {others.map((r: any) => <option key={r.id} value={r.id}>{r.title}</option>)}
          </select>
        </label>
        <label>Grade
          <select value={form.grade_id} onChange={(e) => set({ grade_id: e.target.value, level_id: '' })}>
            <option value="">Not set</option>
            {(data.grades || []).map((g: any) => <option key={g.id} value={g.id}>{g.code}{g.name && g.name !== g.code ? `, ${g.name}` : ''}</option>)}
          </select>
          {grade?.bands?.length > 0 ? <span className="muted small">{grade.bands.map(band).join(' · ')}</span>
            : (data.grades || []).length === 0 ? <span className="muted small">Set up grades in <Link href="/dashboard/compensation">Compensation</Link></span> : null}
        </label>
        {(data.levels || []).length > 0 && (
          <label>Job level
            <select value={form.level_id} onChange={(e) => set({ level_id: e.target.value })}>
              <option value="">Not set</option>
              {levels.map((l: any) => <option key={l.id} value={l.id}>{[l.family, l.name].filter(Boolean).join(', ')}</option>)}
            </select>
          </label>
        )}
        <label>Location<input maxLength={120} placeholder="Riyadh head office" value={form.location} onChange={(e) => set({ location: e.target.value })} /></label>
        <label>Where they work
          <select value={form.work_mode} onChange={(e) => set({ work_mode: e.target.value })}>
            {Object.entries(WORK_MODES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        <label>Type
          <select value={form.employment_type} onChange={(e) => set({ employment_type: e.target.value })}>
            {Object.entries(WORK_TYPES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        <label>Status
          <select value={form.status} onChange={(e) => set({ status: e.target.value })}>
            {Object.entries(STATUS).filter(([k]) => role.id || k !== 'archived').map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}
          </select>
        </label>

        <label style={{ gridColumn: '1 / -1' }}>Purpose<textarea rows={3} maxLength={2000} placeholder="Why the role exists, in one or two sentences" value={form.purpose} onChange={(e) => set({ purpose: e.target.value })} /></label>
        {area('responsibilities', 'Key responsibilities', 'Find and qualify new leads\nPrepare quotes and follow up', 5)}
        {area('skills_required', 'Skills needed', 'Negotiation\nCRM use', 3)}
        {area('skills_preferred', 'Skills that help', 'A second language', 2)}
        {area('quals_required', 'Qualifications and experience needed', 'Degree in business or equivalent experience', 2)}
        {area('quals_preferred', 'Qualifications that help', 'Sales training certificate', 2)}

        <fieldset style={{ gridColumn: '1 / -1' }}>
          <legend>Competencies</legend>
          {form.competencies.map((c: any, i: number) => (
            <div key={i} className="row-actions" style={{ marginBottom: 6 }}>
              <input aria-label="Competency" maxLength={120} placeholder="Customer focus" value={c.name} onChange={(e) => setRow('competencies', i, { name: e.target.value })} style={{ flex: 1, minWidth: 0 }} />
              <select aria-label="Level" value={c.level} onChange={(e) => setRow('competencies', i, { level: Number(e.target.value) })} style={{ width: 150 }}>
                {Object.entries(LEVELS).map(([k, v]) => <option key={k} value={k}>{k}, {v}</option>)}
              </select>
              <button type="button" className="small ghost" aria-label="Remove competency" onClick={() => dropRow('competencies', i)}><Icon name="x" size={14} /></button>
            </div>
          ))}
          <button type="button" className="small" onClick={() => addRow('competencies')}><Icon name="plus" size={14} /> Add competency</button>
        </fieldset>

        <fieldset style={{ gridColumn: '1 / -1' }}>
          <legend>KPIs</legend>
          {form.kpis.map((k: any, i: number) => (
            <div key={i} className="row-actions" style={{ marginBottom: 6 }}>
              <input aria-label="KPI" maxLength={200} placeholder="Sales against target" value={k.name} onChange={(e) => setRow('kpis', i, { name: e.target.value })} style={{ flex: 2, minWidth: 0 }} />
              <input aria-label="Target" maxLength={200} placeholder="100% a month" value={k.target || ''} onChange={(e) => setRow('kpis', i, { target: e.target.value })} style={{ flex: 1, minWidth: 0 }} />
              <button type="button" className="small ghost" aria-label="Remove KPI" onClick={() => dropRow('kpis', i)}><Icon name="x" size={14} /></button>
            </div>
          ))}
          <button type="button" className="small" onClick={() => addRow('kpis')}><Icon name="plus" size={14} /> Add KPI</button>
          <span className="muted small" style={{ display: 'block', marginTop: 4 }}>Individual targets for each person stay in <Link href="/dashboard/hr/goals">Goals</Link>.</span>
        </fieldset>

        <label>Working hours<input maxLength={200} placeholder="Monday to Friday, 09:00 to 17:30" value={form.working_hours} onChange={(e) => set({ working_hours: e.target.value })} /></label>
        <label>Hours a week<input type="number" min={0} max={100} step="0.5" inputMode="decimal" value={form.hours_per_week} onChange={(e) => set({ hours_per_week: e.target.value })} /></label>
        <label style={{ gridColumn: '1 / -1' }}>Notes for HR<textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set({ notes: e.target.value })} /><span className="muted small">Not printed on the job description</span></label>
      </form>
    </Drawer>
  );
}

function ApproveDrawer({ role, busy, onClose, onSave }: { role: any; busy: boolean; onClose: () => void; onSave: (date: string) => void }) {
  const [date, setDate] = useState(today());
  return (
    <Drawer open title={`Approve version ${role.version}`} subtitle={role.title} onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" form="role-approve" disabled={busy || !date}>Approve</button>
      </>}>
      <form id="role-approve" className="form-grid" onSubmit={(e) => { e.preventDefault(); onSave(date); }}>
        <label style={{ gridColumn: '1 / -1' }}>Effective from<input type="date" required value={date} onChange={(e) => setDate(e.target.value)} /></label>
        <p className="muted small" style={{ gridColumn: '1 / -1' }}>You are recorded as the approver. A copy of this version is kept, and the profile becomes active so staff in the role can see it.</p>
      </form>
    </Drawer>
  );
}

function PostingDrawer({ role, data, busy, onClose, onSave }: { role: any; data: any; busy: boolean; onClose: () => void; onSave: (form: any) => void }) {
  const p = role.posting || {};
  const [form, setForm] = useState<any>({
    title: p.title || role.title, department_id: p.department_id || '', location: p.location || '', employment_type: p.employment_type || 'full_time',
    work_mode: p.work_mode || 'on_site', salary_text: p.salary_text || '', openings: 1, description: p.description || '',
  });
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  return (
    <Drawer open width={600} title="Use for a job posting" subtitle={`A new draft job in Recruitment from ${role.title}`} onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" form="role-posting" disabled={busy}>Create job posting</button>
      </>}>
      <form id="role-posting" className="form-grid" onSubmit={(e) => { e.preventDefault(); onSave(form); }}>
        <label style={{ gridColumn: '1 / -1' }}>Job title<input required maxLength={120} value={form.title} onChange={(e) => set({ title: e.target.value })} /></label>
        <label>Department
          <select value={form.department_id} onChange={(e) => set({ department_id: e.target.value })}>
            <option value="">None</option>
            {(data.departments || []).map((d: any) => <option key={d.id} value={d.id}>{d.name}</option>)}
          </select>
        </label>
        <label>Location<input maxLength={120} value={form.location} onChange={(e) => set({ location: e.target.value })} /></label>
        <label>Type
          <select value={form.employment_type} onChange={(e) => set({ employment_type: e.target.value })}>
            {Object.entries(WORK_TYPES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        <label>Where they work
          <select value={form.work_mode} onChange={(e) => set({ work_mode: e.target.value })}>
            {Object.entries(WORK_MODES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        <label>Pay shown on the careers page<input maxLength={120} placeholder="SAR 9,000 to 11,000 a month" value={form.salary_text} onChange={(e) => set({ salary_text: e.target.value })} />
          {p.salary_text && <span className="muted small">From the grade band. Check it before you publish.</span>}</label>
        <label>People to hire<input type="number" min={1} max={500} required value={form.openings} onChange={(e) => set({ openings: e.target.value })} /></label>
        <label style={{ gridColumn: '1 / -1' }}>About the job<textarea rows={12} maxLength={10000} value={form.description} onChange={(e) => set({ description: e.target.value })} /></label>
        <p className="muted small" style={{ gridColumn: '1 / -1' }}>The job is created as a draft in Recruitment and linked to this profile. Edit it there and open it when you are ready.</p>
      </form>
    </Drawer>
  );
}

function TrainingDrawer({ role, courses, busy, onClose, onSave }: { role: any; courses: any[]; busy: boolean; onClose: () => void; onSave: (form: any) => void }) {
  const [form, setForm] = useState<any>({ course_id: courses[0]?.id || '', training_name: '', renew_months: '', notes: '' });
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const submit = (event: FormEvent) => {
    event.preventDefault();
    onSave({ course_id: form.course_id || null, training_name: form.course_id ? null : form.training_name, renew_months: form.renew_months || null, notes: form.notes || null });
  };
  return (
    <Drawer open title="Add required training" subtitle={`For everyone with the job title ${role.title}`} onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" form="role-training" disabled={busy || (!form.course_id && !form.training_name.trim())}>Add training</button>
      </>}>
      <form id="role-training" className="form-grid" onSubmit={submit}>
        <label style={{ gridColumn: '1 / -1' }}>Course
          <select value={form.course_id} onChange={(e) => set({ course_id: e.target.value })}>
            {courses.map((c) => <option key={c.id} value={c.id}>{c.title}</option>)}
            <option value="">Training outside the app</option>
          </select>
        </label>
        {!form.course_id && <label style={{ gridColumn: '1 / -1' }}>Training name<input required maxLength={160} placeholder="Forklift licence" value={form.training_name} onChange={(e) => set({ training_name: e.target.value })} /></label>}
        <label>Renew every (months)<input type="number" min={1} max={120} value={form.renew_months} onChange={(e) => set({ renew_months: e.target.value })} /><span className="muted small">Leave blank if it is done once</span></label>
        <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={2} maxLength={1000} value={form.notes} onChange={(e) => set({ notes: e.target.value })} /></label>
        <p className="muted small" style={{ gridColumn: '1 / -1' }}>This is saved in the training matrix, where you track who has done it.</p>
      </form>
    </Drawer>
  );
}

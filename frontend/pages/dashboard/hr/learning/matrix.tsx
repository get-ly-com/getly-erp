import Link from 'next/link';
import { FormEvent, ReactNode, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/training-matrix.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Training matrix: people down the side, required training across the top. Each cell is in date, expiring within
// 60 days, expired, missing or not required. Managers set what each department, job title or role needs and record
// training done outside the app; everyone else sees only their own row.
export default function TrainingMatrix() {
  return <AppShell><MatrixApp /></AppShell>;
}

type Tab = 'matrix' | 'requirements';

const STATES: Record<string, { label: string; badge: string }> = {
  in_date: { label: 'In date', badge: 'done' },
  expiring: { label: 'Expiring soon', badge: 'due' },
  expired: { label: 'Expired', badge: 'overdue' },
  missing: { label: 'Missing', badge: 'draft' },
  not_required: { label: 'Not required', badge: '' },
};
const ROLES: Record<string, string> = { owner: 'Owner', admin: 'Admin', accountant: 'Accountant', viewer: 'Viewer' };
const APPLIES: Record<string, string> = { everyone: 'Everyone', department: 'A department', job_title: 'A job title', role: 'A workspace role' };

const today = () => new Date().toISOString().slice(0, 10);
const cellOf = (person: any, col: any) => person.cells?.[col.key] || { state: 'not_required' };
const cellWhen = (cell: any) => {
  if (cell.state === 'in_date' || cell.state === 'expiring') return cell.expires_on ? `Until ${formatDate(cell.expires_on)}` : 'Does not expire';
  if (cell.state === 'expired') return `On ${formatDate(cell.expires_on)}`;
  if (cell.state === 'missing') return cell.due_date ? `Assigned, due ${formatDate(cell.due_date)}` : 'Never done';
  return '';
};
const appliesText = (row: any) => row.applies_to === 'everyone' ? 'Everyone'
  : row.applies_to === 'department' ? `Department: ${row.department || 'removed'}`
  : row.applies_to === 'job_title' ? `Job title: ${row.job_title}` : `Role: ${ROLES[row.member_role] || row.member_role}`;
const renewText = (months: number | null | undefined) => months ? `Renew every ${months} ${months === 1 ? 'month' : 'months'}` : 'Does not expire';

function MatrixApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('matrix');
  const [dept, setDept] = useState('');
  const [jobTitle, setJobTitle] = useState('');
  const [role, setRole] = useState('');
  const [query, setQuery] = useState('');
  const [open, setOpen] = useState<{ person: any; col: any } | null>(null);
  const [editing, setEditing] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const result = await rpc('learning', 'matrix_overview');
      setData(result);
      setError('');
      return result;
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const manager = data?.role === 'manager';
  const people = useMemo(() => {
    if (!data) return [];
    const words = query.trim().toLowerCase();
    return data.people.filter((p: any) => (!dept || p.department_id === dept)
      && (!jobTitle || (p.job_title || '').trim().toLowerCase() === jobTitle.toLowerCase())
      && (!role || p.role === role)
      && (!words || p.name.toLowerCase().includes(words)));
  }, [data, dept, jobTitle, role, query]);

  const stats = useMemo(() => {
    const out = { required: 0, compliant: 0, expiring: 0, expired: 0, missing: 0 };
    if (!data) return out;
    for (const p of people) {
      for (const col of data.columns) {
        const state = cellOf(p, col).state;
        if (state === 'not_required') continue;
        out.required += 1;
        if (state === 'in_date' || state === 'expiring') out.compliant += 1;
        if (state === 'expiring') out.expiring += 1;
        if (state === 'expired') out.expired += 1;
        if (state === 'missing') out.missing += 1;
      }
    }
    return out;
  }, [data, people]);
  const pct = stats.required ? Math.round((100 * stats.compliant) / stats.required) : null;

  const exportCsv = () => {
    const rows: (string | number | null)[][] = [['Person', 'Job title', 'Department', 'Role', ...data.columns.flatMap((c: any) => [`${c.name} status`, `${c.name} expires`])]];
    for (const p of people) {
      rows.push([p.name, p.job_title, p.department, ROLES[p.role] || p.role || '',
        ...data.columns.flatMap((c: any) => { const cell = cellOf(p, c); return [STATES[cell.state].label, cell.expires_on || '']; })]);
    }
    downloadCsv(`training-matrix-${today()}.csv`, rows);
  };

  const removeRequirement = (row: any) => run(async () => {
    if (!(await confirmDialog(`Stop requiring ${row.name} for ${appliesText(row).toLowerCase()}? Training records are kept.`))) return;
    try {
      await rpc('learning', 'delete_requirement', { p_id: row.id });
      toast.success('Requirement removed');
      await load();
    } catch (err: any) {
      toast.error('Could not remove the requirement', { detail: err.message });
    }
  });

  if (error && !data) return <div className="stack"><HrNav /><ErrorNotice message={error} onRetry={() => load()} /></div>;

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <div className="muted small"><Link href="/dashboard/hr/learning">Learning</Link> / Training matrix</div>
          <h1 style={{ margin: '4px 0' }}>Training matrix</h1>
          <p className="muted">{manager ? 'Who has the training their job needs, what is about to run out, and what is missing.' : 'The training your job needs and when it runs out.'}</p>
        </div>
        {data && (
          <div className="row-actions">
            {data.columns.length > 0 && people.length > 0 && <button onClick={exportCsv}>Export CSV</button>}
            {manager && <button className="primary" onClick={() => { setTab('requirements'); setEditing({}); }}>Add requirement</button>}
          </div>
        )}
      </div>

      {!data ? <><SkeletonStats count={4} /><SkeletonTable rows={5} columns={5} /></> : (
        <>
          <div className="stats">
            <div className="card"><div className="stat-label">Compliance</div><div className="stat-value">{pct === null ? 'None' : `${pct}%`}</div>
              <div className="muted small">{stats.compliant} of {stats.required} required</div></div>
            <div className="card"><div className="stat-label">Expired</div><div className="stat-value">{stats.expired}</div></div>
            <div className="card"><div className="stat-label">Expiring in 60 days</div><div className="stat-value">{stats.expiring}</div></div>
            <div className="card"><div className="stat-label">Missing</div><div className="stat-value">{stats.missing}</div></div>
          </div>

          {manager && (
            <div className="tabs" role="tablist">
              <button role="tab" aria-selected={tab === 'matrix'} className={tab === 'matrix' ? 'active' : ''} onClick={() => setTab('matrix')}>Matrix</button>
              <button role="tab" aria-selected={tab === 'requirements'} className={tab === 'requirements' ? 'active' : ''} onClick={() => setTab('requirements')}>Requirements</button>
            </div>
          )}

          {tab === 'matrix' && (
            <MatrixTable data={data} people={people} manager={manager} onOpen={(person, col) => setOpen({ person, col })}
              filters={manager ? (
                <div className={s.filters}>
                  <label>Search<input type="search" placeholder="Name" value={query} onChange={(e) => setQuery(e.target.value)} /></label>
                  <label>Department
                    <select value={dept} onChange={(e) => setDept(e.target.value)}>
                      <option value="">All departments</option>
                      {data.departments.map((d: any) => <option key={d.id} value={d.id}>{d.name}</option>)}
                    </select>
                  </label>
                  <label>Job title
                    <select value={jobTitle} onChange={(e) => setJobTitle(e.target.value)}>
                      <option value="">All job titles</option>
                      {data.job_titles.map((t: string) => <option key={t} value={t}>{t}</option>)}
                    </select>
                  </label>
                  <label>Role
                    <select value={role} onChange={(e) => setRole(e.target.value)}>
                      <option value="">All roles</option>
                      {Object.entries(ROLES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                    </select>
                  </label>
                </div>
              ) : null}
              onAddRequirement={() => { setTab('requirements'); setEditing({}); }} />
          )}

          {tab === 'requirements' && manager && (
            <Requirements rows={data.requirements} busy={busy} onAdd={() => setEditing({})} onEdit={setEditing} onDelete={removeRequirement} />
          )}
        </>
      )}

      {open && data && (
        <CellDrawer data={data} person={open.person} col={open.col} manager={manager} onClose={() => setOpen(null)}
          onChanged={async () => {
            const fresh = await load();
            const person = fresh?.people.find((p: any) => p.employee_id === open.person.employee_id);
            const col = fresh?.columns.find((c: any) => c.key === open.col.key);
            if (person && col) setOpen({ person, col });
            else setOpen(null);
          }} />
      )}
      {editing && data && (
        <RequirementDrawer data={data} row={editing} onClose={() => setEditing(null)}
          onSaved={async () => { setEditing(null); await load(); }} />
      )}
    </div>
  );
}

function MatrixTable({ data, people, manager, filters, onOpen, onAddRequirement }: {
  data: any; people: any[]; manager: boolean; filters: ReactNode; onOpen: (person: any, col: any) => void; onAddRequirement: () => void;
}) {
  if (!manager && !data.me) {
    return (
      <div className="card">
        <EmptyState icon="hr" title="You are not linked to an employee record"
          line="Training is tracked for people in HR. Ask an owner or admin to link your login to your employee record on the People page." />
      </div>
    );
  }
  if (!data.columns.length) {
    return (
      <div className="card">
        <EmptyState icon="check" title="No training is required yet"
          line={manager ? 'Say which course or certificate each department, job title or role needs, and how often it must be renewed.' : 'Nothing has been set as required for your job yet.'}
          action={manager ? { label: 'Add requirement', onClick: onAddRequirement } : undefined} />
      </div>
    );
  }
  return (
    <div className="stack">
      {filters}
      {people.length === 0 ? (
        <div className="card"><EmptyState icon="hr" title="No one matches" line="Try a different department, job title or role." /></div>
      ) : (
        <div className={`card ${s.wrap}`}>
          <table className={s.table}>
            <thead>
              <tr>
                <th className={s.person}>Person</th>
                {data.columns.map((col: any) => (
                  <th key={col.key} className={s.col}>
                    {col.in_app ? <Link href={`/dashboard/hr/learning/${col.course_id}`}>{col.name}</Link> : col.name}
                    <span className={s.sub}>{col.in_app ? 'Course in the app' : 'Outside training'}. {renewText(col.renew_months)}</span>
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {people.map((p) => (
                <tr key={p.employee_id}>
                  <td className={s.person}><strong>{p.name}</strong>{p.is_me && manager && <span className="chip" style={{ marginLeft: 6 }}>Me</span>}
                    <span className={s.sub}>{[p.job_title, p.department].filter(Boolean).join(' · ') || 'No job title or department'}</span></td>
                  {data.columns.map((col: any) => {
                    const cell = cellOf(p, col);
                    const word = STATES[cell.state];
                    if (cell.state === 'not_required' && !cell.ref_id) {
                      return (
                        <td key={col.key}>
                          <button type="button" className={s.cell} onClick={() => onOpen(p, col)} aria-label={`${col.name} for ${p.name}: not required`}>
                            <span className={s.notRequired}>Not required</span>
                          </button>
                        </td>
                      );
                    }
                    return (
                      <td key={col.key}>
                        <button type="button" className={`${s.cell} ${s[cell.state] || ''}`} onClick={() => onOpen(p, col)}
                          aria-label={`${col.name} for ${p.name}: ${word.label}. ${cellWhen(cell)}`}>
                          <span className={`badge ${word.badge}`}>{word.label}</span>
                          {cellWhen(cell) && <span className={s.when}>{cellWhen(cell)}</span>}
                        </button>
                      </td>
                    );
                  })}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <div className={s.legend}>
        <span><span className={s.swatch} style={{ background: 'var(--good-soft)' }} />In date</span>
        <span><span className={s.swatch} style={{ background: 'var(--warn-soft)' }} />Expiring within 60 days</span>
        <span><span className={s.swatch} style={{ background: 'var(--danger-soft)' }} />Expired</span>
        <span><span className={s.swatch} />Missing or not required</span>
      </div>
      <p className="muted small" style={{ margin: 0 }}>
        {manager ? 'Click a cell to record a completion or give the course. Outside training with no expiry date runs out after the renewal period you set.'
          : 'Click a cell to see your record. Ask your manager to add training you did somewhere else.'}
      </p>
    </div>
  );
}

function CellDrawer({ data, person, col, manager, onClose, onChanged }: {
  data: any; person: any; col: any; manager: boolean; onClose: () => void; onChanged: () => Promise<void>;
}) {
  const cell = cellOf(person, col);
  const word = STATES[cell.state];
  const course = col.in_app ? data.courses.find((c: any) => c.id === col.course_id) : null;
  const [history, setHistory] = useState<any[] | null>(null);
  const [form, setForm] = useState<any>(() => ({ course_name: col.name, provider: '', completed_on: today(), expires_on: '', certificate_url: '', notes: '' }));
  const [due, setDue] = useState('');
  const { busy, run } = useSubmit();
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));

  const loadHistory = () => rpc('learning', 'get_training_history', { p_employee: person.employee_id })
    .then((rows: any[]) => setHistory(rows.filter((r) => r.key === col.key || r.name_key === col.key)))
    .catch(() => setHistory([]));
  useEffect(() => { loadHistory(); }, [person.employee_id, col.key]);

  const act = (work: () => Promise<unknown>, done: string, question?: string) => run(async () => {
    if (question && !(await confirmDialog(question))) return;
    try {
      await work();
      toast.success(done);
      await onChanged();
      await loadHistory();
      return true;
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
      return false;
    }
  });

  const record = (event: FormEvent) => {
    event.preventDefault();
    act(() => rpc('learning', 'save_training_record', { p_data: { ...form, employee_id: person.employee_id, course_id: col.course_id || null } }),
      'Training recorded').then((ok) => { if (ok) set({ provider: '', expires_on: '', certificate_url: '', notes: '' }); });
  };
  const assign = () => act(() => rpc('learning', 'assign', { p_course: col.course_id, p_data: { employee_ids: [person.employee_id], due_date: due || null } }),
    `${col.name} given to ${person.name}`);
  const markDone = () => act(() => rpc('learning', 'record_completion', { p_assignment: cell.assignment_id }),
    'Marked as done', `Mark ${col.name} as done for ${person.name}? A certificate is issued today.`);
  const removeRecord = (row: any) => act(() => rpc('learning', 'delete_training_record', { p_id: row.id }),
    'Record deleted', `Delete the ${row.name} record from ${formatDate(row.done_on)}? This cannot be undone.`);

  return (
    <Drawer open title={col.name} subtitle={person.name} onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Close</button>
        {manager && <button className="primary" form="training-record" disabled={busy}>Record completion</button>}
      </>}>
      <div className="stack">
        <dl className={s.facts}>
          <div><dt className="muted small">Status</dt><dd>{word.badge ? <span className={`badge ${word.badge}`}>{word.label}</span> : word.label}</dd></div>
          <div><dt className="muted small">{cell.state === 'expired' ? 'Expired' : 'Expires'}</dt><dd>{cell.ref_id ? (cell.expires_on ? formatDate(cell.expires_on) : 'Does not expire') : 'Not done'}</dd></div>
          <div><dt className="muted small">Last done</dt><dd>{cell.done_on ? formatDate(cell.done_on) : 'Never'}</dd></div>
          <div><dt className="muted small">Renewal</dt><dd>{renewText(col.renew_months)}</dd></div>
          {cell.source && <div><dt className="muted small">Evidence</dt><dd>{cell.source === 'certificate' ? `Certificate ${cell.label}` : `Recorded${cell.provider ? ` with ${cell.provider}` : ''}`}</dd></div>}
          {cell.due_date && <div><dt className="muted small">Assigned</dt><dd>Due {formatDate(cell.due_date)}</dd></div>}
        </dl>

        <div className={s.section}>
          <h3>History</h3>
          {history === null ? <p className={s.hint}>Loading...</p> : history.length === 0 ? <p className={s.hint}>Nothing recorded yet.</p> : (
            <ul className={s.history}>
              {history.map((row) => (
                <li key={`${row.source}-${row.id}`}>
                  <div>
                    <strong>{formatDate(row.done_on)}</strong> <span className="muted small">{row.source === 'certificate' ? `Certificate ${row.number}` : row.provider || 'Recorded'}</span>
                    <div className="muted small">{row.expires_on ? `Expires ${formatDate(row.expires_on)}` : 'No expiry date set'}</div>
                    {row.notes && <div className="muted small">{row.notes}</div>}
                  </div>
                  <div className="row-actions">
                    {row.source === 'certificate' && <Link className="button small ghost always" href={`/dashboard/hr/learning/certificate/${row.id}`}>View</Link>}
                    {row.url && <a className="button small ghost always" href={row.url} target="_blank" rel="noopener noreferrer">Certificate</a>}
                    {manager && row.source === 'record' && <button type="button" className="small ghost" disabled={busy} onClick={() => removeRecord(row)}>Delete</button>}
                  </div>
                </li>
              ))}
            </ul>
          )}
        </div>

        {manager && col.in_app && (
          <div className={s.section}>
            <h3>Course in the app</h3>
            {cell.assignment_id ? (
              <>
                <p className={s.hint}>{person.name} has this course to do{cell.due_date ? `, due ${formatDate(cell.due_date)}` : ''}.</p>
                <div className="row-actions">
                  <Link className="button small always" href={`/dashboard/hr/learning/take/${cell.assignment_id}`}>Open</Link>
                  <button type="button" className="small" disabled={busy} onClick={markDone}>Mark as done</button>
                </div>
              </>
            ) : course?.status === 'published' ? (
              <div className="form-grid">
                <label>Due by<input type="date" min={today()} value={due} onChange={(e) => setDue(e.target.value)} /></label>
                <div style={{ alignSelf: 'end' }}><button type="button" disabled={busy} onClick={assign}>Give the course</button></div>
                <p className={s.hint} style={{ gridColumn: '1 / -1' }}>Leave the date blank to use the course default of {course.default_due_days} days.</p>
              </div>
            ) : (
              <p className={s.hint}>Publish <Link href={`/dashboard/hr/learning/${col.course_id}`}>the course</Link> before giving it to people.</p>
            )}
          </div>
        )}

        {manager && (
          <form id="training-record" className={`form-grid ${s.section}`} onSubmit={record}>
            <h3 style={{ gridColumn: '1 / -1' }}>Record a completion</h3>
            <p className={s.hint} style={{ gridColumn: '1 / -1' }}>For training done in a classroom or with an outside provider, such as first aid or a forklift licence.</p>
            {!col.in_app && <label style={{ gridColumn: '1 / -1' }}>Training<input required maxLength={160} value={form.course_name} onChange={(e) => set({ course_name: e.target.value })} /></label>}
            <label style={{ gridColumn: '1 / -1' }}>Provider<input maxLength={160} placeholder="St John Ambulance" value={form.provider} onChange={(e) => set({ provider: e.target.value })} /></label>
            <label>Completed on<input type="date" required max={today()} value={form.completed_on} onChange={(e) => set({ completed_on: e.target.value })} /></label>
            <label>Expires on<input type="date" min={form.completed_on || undefined} value={form.expires_on} onChange={(e) => set({ expires_on: e.target.value })} /></label>
            <p className={s.hint} style={{ gridColumn: '1 / -1' }}>{col.renew_months ? `Leave the expiry blank to use the renewal period (${col.renew_months} months).` : 'Leave the expiry blank if it does not expire.'}</p>
            <label style={{ gridColumn: '1 / -1' }}>Certificate link<input type="url" maxLength={1000} placeholder="https://" value={form.certificate_url} onChange={(e) => set({ certificate_url: e.target.value })} /></label>
            <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={2} maxLength={1000} value={form.notes} onChange={(e) => set({ notes: e.target.value })} /></label>
          </form>
        )}
      </div>
    </Drawer>
  );
}

function Requirements({ rows, busy, onAdd, onEdit, onDelete }: {
  rows: any[]; busy: boolean; onAdd: () => void; onEdit: (row: any) => void; onDelete: (row: any) => void;
}) {
  if (!rows.length) {
    return (
      <div className="card">
        <EmptyState icon="check" title="No requirements yet"
          line="Pick a course from the app or name an outside certificate, then say who needs it and how often it must be renewed."
          action={{ label: 'Add requirement', onClick: onAdd }} />
      </div>
    );
  }
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>Training</th><th>Required for</th><th>Renewal</th><th className="num">People</th><th><span className="sr-only">Actions</span></th></tr></thead>
        <tbody>
          {rows.map((row) => (
            <tr key={row.id}>
              <td className="wrap"><strong>{row.name}</strong><div className="muted small">{row.course_id ? 'Course in the app' : 'Outside training'}</div>
                {row.notes && <div className="muted small">{row.notes}</div>}</td>
              <td>{appliesText(row)}</td>
              <td>{row.renew_months ? renewText(row.renew_months) : row.course_months ? `${renewText(row.course_months)} (from the course)` : 'Does not expire'}</td>
              <td className="num">{row.people}</td>
              <td className="row-actions">
                <button type="button" className="small ghost" onClick={() => onEdit(row)}>Edit</button>
                <button type="button" className="small ghost" disabled={busy} onClick={() => onDelete(row)}>Remove</button>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function RequirementDrawer({ data, row, onClose, onSaved }: { data: any; row: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState<any>(() => ({
    id: row.id || null,
    kind: row.id ? (row.course_id ? 'course' : 'outside') : (data.courses.length ? 'course' : 'outside'),
    course_id: row.course_id || '',
    training_name: row.training_name || '',
    applies_to: row.applies_to || 'everyone',
    department_id: row.department_id || '',
    job_title: row.job_title || '',
    member_role: row.member_role || '',
    renew_months: row.renew_months ?? '',
    notes: row.notes || '',
  }));
  const { busy, run } = useSubmit();
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const outsideNames: string[] = Array.from(new Set(data.columns.filter((c: any) => !c.in_app).map((c: any) => c.name)));
  const course = data.courses.find((c: any) => c.id === form.course_id);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const { kind, ...rest } = form;
        await rpc('learning', 'save_requirement', { p_data: {
          ...rest,
          course_id: kind === 'course' ? form.course_id : null,
          training_name: kind === 'outside' ? form.training_name : null,
          renew_months: form.renew_months === '' ? null : Number(form.renew_months),
        } });
        toast.success(row.id ? 'Requirement saved' : 'Requirement added');
        await onSaved();
      } catch (err: any) {
        toast.error('Could not save the requirement', { detail: err.message });
      }
    });
  };

  return (
    <Drawer open title={row.id ? 'Change requirement' : 'Add requirement'} subtitle="Which training a group of people needs" onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" form="training-requirement" disabled={busy}>{row.id ? 'Save' : 'Add requirement'}</button>
      </>}>
      <form id="training-requirement" className="form-grid" onSubmit={submit}>
        <label style={{ gridColumn: '1 / -1' }}>Training
          <select value={form.kind} onChange={(e) => set({ kind: e.target.value })}>
            <option value="course" disabled={!data.courses.length}>A course in the app</option>
            <option value="outside">Outside training or certificate</option>
          </select>
        </label>
        {form.kind === 'course' ? (
          <label style={{ gridColumn: '1 / -1' }}>Course
            <select required value={form.course_id} onChange={(e) => set({ course_id: e.target.value })}>
              <option value="">Choose a course</option>
              {data.courses.map((c: any) => <option key={c.id} value={c.id}>{c.title}{c.status === 'draft' ? ' (draft)' : ''}</option>)}
            </select>
          </label>
        ) : (
          <label style={{ gridColumn: '1 / -1' }}>Name
            <input required maxLength={160} list="outside-training" placeholder="First aid at work" value={form.training_name} onChange={(e) => set({ training_name: e.target.value })} />
            <datalist id="outside-training">{outsideNames.map((n) => <option key={n} value={n} />)}</datalist>
          </label>
        )}
        <label style={{ gridColumn: '1 / -1' }}>Required for
          <select value={form.applies_to} onChange={(e) => set({ applies_to: e.target.value })}>
            {Object.entries(APPLIES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        {form.applies_to === 'department' && (
          <label style={{ gridColumn: '1 / -1' }}>Department
            <select required value={form.department_id} onChange={(e) => set({ department_id: e.target.value })}>
              <option value="">Choose a department</option>
              {data.departments.map((d: any) => <option key={d.id} value={d.id}>{d.name}</option>)}
            </select>
          </label>
        )}
        {form.applies_to === 'job_title' && (
          <label style={{ gridColumn: '1 / -1' }}>Job title
            <input required maxLength={120} list="job-titles" placeholder="Forklift driver" value={form.job_title} onChange={(e) => set({ job_title: e.target.value })} />
            <datalist id="job-titles">{data.job_titles.map((t: string) => <option key={t} value={t} />)}</datalist>
          </label>
        )}
        {form.applies_to === 'role' && (
          <label style={{ gridColumn: '1 / -1' }}>Workspace role
            <select required value={form.member_role} onChange={(e) => set({ member_role: e.target.value })}>
              <option value="">Choose a role</option>
              {Object.entries(ROLES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
        )}
        <label>Renew every (months)<input type="number" min={1} max={120} value={form.renew_months} onChange={(e) => set({ renew_months: e.target.value })} /></label>
        <p className="muted small" style={{ alignSelf: 'end', margin: 0 }}>
          {form.kind === 'course' && course?.valid_months ? `Blank uses the course setting of ${course.valid_months} months.` : 'Leave blank if it never needs renewing.'}
        </p>
        <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={2} maxLength={1000} placeholder="Why it is needed, or which provider to use" value={form.notes} onChange={(e) => set({ notes: e.target.value })} /></label>
      </form>
    </Drawer>
  );
}

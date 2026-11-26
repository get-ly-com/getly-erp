import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/people.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function LearningPaths() {
  return <AppShell><PathsApp /></AppShell>;
}

const STATE: Record<string, { label: string; badge: string }> = {
  done: { label: 'Done', badge: 'active' },
  open: { label: 'Up next', badge: 'new' },
  locked: { label: 'Locked', badge: 'inactive' }
};

function PathsApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [assigning, setAssigning] = useState<any>(null);
  const [open, setOpen] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc('learning', 'paths_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const remove = async (path: any) => {
    if (!(await confirmDialog(`Delete the path "${path.title}"? Courses already given to people stay.`))) return;
    run(async () => {
      try {
        await rpc('learning', 'path_delete', { p_path: path.id });
        toast.success('Path deleted');
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const manager = data?.is_manager;
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Learning paths</h1>
          <p className="muted">A set of courses taken in order. The next course opens when the one before it is finished.</p>
        </div>
        <div className="row-actions">
          <Link className="button" href="/dashboard/hr/learning">All training</Link>
          {manager && <button className="primary" onClick={() => setEditing({})}>New path</button>}
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      {!data ? <SkeletonTable rows={3} columns={3} /> : data.paths.length === 0 ? (
        <div className="card">
          <EmptyState icon="check" title={manager ? 'No paths yet' : 'No learning paths for you'}
            line={manager ? 'Group courses into a path, like a new starter programme, and give it to people in one go.' : 'Paths given to you show up here.'}
            action={manager ? { label: 'New path', onClick: () => setEditing({}) } : undefined} />
        </div>
      ) : data.paths.map((path: any) => (
        <div key={path.id} className="card">
          <div className="page-head" style={{ marginBottom: 8 }}>
            <div>
              <h2 style={{ margin: 0 }}>{path.title}</h2>
              {path.summary && <p className="muted" style={{ margin: 0 }}>{path.summary}</p>}
            </div>
            {manager && (
              <div className="row-actions">
                <button className="small" aria-label={`Give ${path.title} to people`} onClick={() => setAssigning(path)}>Give to people</button>
                <button className="ghost small" aria-label={`Edit ${path.title}`} onClick={() => setEditing({ ...path, course_ids: path.courses.map((c: any) => c.id) })}>Edit</button>
                <button className="ghost small danger" aria-label={`Delete ${path.title}`} disabled={busy} onClick={() => remove(path)}>Delete</button>
              </div>
            )}
          </div>

          {path.mine ? <Progress row={path.mine} mine /> : (
            <ol style={{ margin: 0, paddingLeft: 20 }}>
              {path.courses.some((c: any) => c.status !== 'published') && manager && <li className="late" style={{ listStyle: 'none', marginLeft: -20 }}>Needs attention: some courses are not published, so people skip them.</li>}
              {path.courses.map((c: any) => (
                <li key={c.id}>{c.title}{c.status !== 'published' && <span className="muted small"> ({c.status}, skipped until published)</span>}</li>
              ))}
            </ol>
          )}

          {manager && path.people && (
            <div style={{ marginTop: 12 }}>
              <button className="ghost small" aria-expanded={open === path.id} onClick={() => setOpen(open === path.id ? '' : path.id)}>
                {path.people.length} {path.people.length === 1 ? 'person' : 'people'} on this path · {path.people.filter((p: any) => p.completed_at).length} finished
              </button>
              {open === path.id && (
                <div className="table-wrap" style={{ marginTop: 8 }}>
                  {path.people.length === 0 ? <p className="muted">Nobody yet.</p> : (
                    <table>
                      <thead><tr><th>Person</th><th>Progress</th><th>Courses</th></tr></thead>
                      <tbody>
                        {path.people.map((p: any) => (
                          <tr key={p.id}>
                            <td><Link href={`/dashboard/hr/employee/${p.employee_id}`}>{p.person}</Link></td>
                            <td style={{ minWidth: 140 }}><Bar done={p.lessons_done} total={p.lessons} /></td>
                            <td className="wrap">{p.courses.map((c: any) => (
                              <span key={c.course_id} className={`badge ${STATE[c.state].badge}`} style={{ marginRight: 4 }} title={c.title}>{c.title}</span>
                            ))}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  )}
                </div>
              )}
            </div>
          )}
        </div>
      ))}

      {editing && <PathForm initial={editing} courses={data?.courses || []} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
      {assigning && <AssignForm path={assigning} people={data?.people || []} departments={data?.departments || []}
        onClose={() => setAssigning(null)} onSaved={() => { setAssigning(null); load(); }} />}
    </div>
  );
}

function Bar({ done, total }: { done: number; total: number }) {
  return (
    <>
      <div className={s.progress} aria-label={`${done} of ${total} lessons`}><span style={{ width: `${total ? (done / total) * 100 : 0}%` }} /></div>
      <div className="muted small">{done} of {total} lessons</div>
    </>
  );
}

function Progress({ row, mine }: { row: any; mine?: boolean }) {
  return (
    <div className="stack" style={{ gap: 8 }}>
      <Bar done={row.lessons_done} total={row.lessons} />
      {row.completed_at && <p style={{ margin: 0 }}><span className="badge active">Path finished</span></p>}
      <div className="table-wrap">
        <table>
          <tbody>
            {row.courses.map((c: any, i: number) => (
              <tr key={c.course_id}>
                <td>{i + 1}. {c.title}</td>
                <td><span className={`badge ${STATE[c.state].badge}`}>{STATE[c.state].label}</span></td>
                <td className="muted small">{c.state === 'locked' ? 'Finish the course before this one first' : `${c.done} of ${c.lessons} lessons`}</td>
                <td className="row-actions">
                  {mine && c.assignment_id && (
                    <Link className={`button small always ${c.state === 'open' ? 'primary' : ''}`} href={`/dashboard/hr/learning/take/${c.assignment_id}`}>
                      {c.state === 'done' ? 'Review' : c.done ? 'Carry on' : 'Start'}
                    </Link>
                  )}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
}

function PathForm({ initial, courses, onClose, onSaved }: { initial: any; courses: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ title: initial.title || '', summary: initial.summary || '' });
  const [chosen, setChosen] = useState<string[]>(initial.course_ids || []);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const byId = Object.fromEntries(courses.map((c) => [c.id, c]));
  const move = (index: number, by: number) => {
    const next = [...chosen];
    const [item] = next.splice(index, 1);
    next.splice(index + by, 0, item);
    setChosen(next);
  };
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('learning', 'path_save', { p_path: initial.id || null, p_data: { ...form, course_ids: chosen } });
        toast.success(initial.id ? 'Path saved' : 'Path added');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const left = courses.filter((c) => !chosen.includes(c.id));
  return (
    <Modal title={initial.id ? 'Edit path' : 'New learning path'} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Name<input required maxLength={200} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} /></label>
        <label style={{ marginTop: 12 }}>What it is for<textarea rows={2} maxLength={2000} value={form.summary} onChange={(e) => setForm({ ...form, summary: e.target.value })} /></label>
        <h3 style={{ marginTop: 16 }}>Courses, in order</h3>
        {chosen.length === 0 ? <p className="muted small">Add the first course below.</p> : (
          <ol style={{ paddingLeft: 20 }}>
            {chosen.map((id, i) => (
              <li key={id} style={{ marginBottom: 4 }}>
                {byId[id]?.title || 'Course'}{byId[id] && byId[id].status !== 'published' && <span className="muted small"> ({byId[id].status})</span>}
                <span className="row-actions" style={{ display: 'inline-flex', marginLeft: 8 }}>
                  <button type="button" className="ghost small" disabled={i === 0} onClick={() => move(i, -1)} aria-label="Move up">Up</button>
                  <button type="button" className="ghost small" disabled={i === chosen.length - 1} onClick={() => move(i, 1)} aria-label="Move down">Down</button>
                  <button type="button" className="ghost small danger" onClick={() => setChosen(chosen.filter((x) => x !== id))}>Remove</button>
                </span>
              </li>
            ))}
          </ol>
        )}
        {left.length > 0 && (
          <label>Add a course
            <select value="" onChange={(e) => e.target.value && setChosen([...chosen, e.target.value])}>
              <option value="">Choose a course</option>
              {left.map((c) => <option key={c.id} value={c.id}>{c.title}{c.status !== 'published' ? ` (${c.status})` : ''}</option>)}
            </select>
          </label>
        )}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy || chosen.length === 0}>{initial.id ? 'Save' : 'Add path'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function AssignForm({ path, people, departments, onClose, onSaved }: { path: any; people: any[]; departments: any[]; onClose: () => void; onSaved: () => void }) {
  const [employees, setEmployees] = useState<string[]>([]);
  const [depts, setDepts] = useState<string[]>([]);
  const [days, setDays] = useState('14');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const toggle = (list: string[], set: (v: string[]) => void, id: string) => set(list.includes(id) ? list.filter((x) => x !== id) : [...list, id]);
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc('learning', 'path_assign', { p_path: path.id, p_data: { employee_ids: employees, department_ids: depts, due_days: days } });
        toast.success(`Given to ${result.added} ${result.added === 1 ? 'person' : 'people'}`,
          { detail: result.skipped ? `${result.skipped} already on this path` : 'They can start the first course now.' });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Give "${path.title}"`} onClose={onClose}>
      <form onSubmit={submit}>
        {departments.length > 0 && (
          <>
            <h3>Departments</h3>
            <div className={s.fields}>
              {departments.map((d) => (
                <label key={d.id} className={s.check}><input type="checkbox" checked={depts.includes(d.id)} onChange={() => toggle(depts, setDepts, d.id)} /> {d.name}</label>
              ))}
            </div>
          </>
        )}
        <h3 style={{ marginTop: 12 }}>People</h3>
        <div className={s.fields} style={{ maxHeight: 240, overflow: 'auto' }}>
          {people.map((p) => (
            <label key={p.id} className={s.check}><input type="checkbox" checked={employees.includes(p.id)} onChange={() => toggle(employees, setEmployees, p.id)} /> {p.name}</label>
          ))}
        </div>
        <label style={{ marginTop: 12 }}>Days to finish each course<input type="number" min="1" max="365" value={days} onChange={(e) => setDays(e.target.value)} />
          <span className={s.fieldHint}>Each course is due this many days after it opens</span></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy || (!employees.length && !depts.length)}>Give path</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

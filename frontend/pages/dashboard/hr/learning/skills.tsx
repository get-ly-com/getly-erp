import Link from 'next/link';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Skills framework: the skills that matter, the level each job title needs (1 basic to 5 expert), each person's level
// now, and which courses build each skill. The Suggestions tab lists gaps and the courses that close them, with a
// plain Why? line. Rules only, no AI (migration 8130).
export default function SkillsFramework() {
  return <AppShell><SkillsApp /></AppShell>;
}

type Tab = 'suggestions' | 'skills' | 'needs' | 'people';
const LEVELS = ['Not yet', 'Basic', 'Working', 'Skilled', 'Advanced', 'Expert'];

function SkillsApp() {
  const [data, setData] = useState<any>(null);
  const [tips, setTips] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('suggestions');
  const [editing, setEditing] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [overview, suggestions] = await Promise.all([rpc('learning', 'skills_overview'), rpc('learning', 'skill_suggestions')]);
      setData(overview);
      setTips(suggestions);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const call = (fn: string, args: Record<string, unknown>, done?: string) => run(async () => {
    try {
      await rpc('learning', fn, args);
      if (done) toast.success(done);
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const remove = async (skill: any) => {
    if (!(await confirmDialog(`Delete the skill "${skill.name}"? Job needs and people's levels for it are removed too.`))) return;
    call('skill_delete', { p_id: skill.id }, 'Skill deleted');
  };

  const assign = (courseId: string, employeeId: string) =>
    call('assign', { p_course: courseId, p_data: { employee_ids: [employeeId] } }, 'Course given');

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Skills and suggestions</h1>
          <p className="muted">Set the skills each job needs, record where people are now, and see which courses close the gaps.</p>
        </div>
        <div className="row-actions">
          <Link className="button" href="/dashboard/hr/learning">All training</Link>
          <button className="primary" onClick={() => setEditing({})}>New skill</button>
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      <div className="tabs" role="tablist">
        {([['suggestions', 'Suggestions'], ['skills', 'Skills'], ['needs', 'What each job needs'], ['people', 'People']] as [Tab, string][]).map(([key, label]) => (
          <button key={key} role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
        ))}
      </div>

      {!data ? <SkeletonTable rows={4} columns={4} /> : data.skills.length === 0 ? (
        <div className="card">
          <EmptyState icon="check" title="No skills yet" line="Add a skill, like Food hygiene or Forklift driving, then say which jobs need it."
            action={{ label: 'New skill', onClick: () => setEditing({}) }} />
        </div>
      ) : (
        <>
          {tab === 'suggestions' && <Suggestions tips={tips || []} busy={busy} onAssign={assign} />}
          {tab === 'skills' && <SkillList skills={data.skills} onEdit={(s: any) => setEditing({ ...s, course_ids: s.courses.map((c: any) => c.id) })} onDelete={remove} />}
          {tab === 'needs' && <Needs data={data} busy={busy} onSet={(job: string, comp: string, level: number | null) =>
            call('skill_need_set', { p_job_title: job, p_competency: comp, p_level: level })} />}
          {tab === 'people' && <People data={data} busy={busy} onRate={(emp: string, comp: string, level: number | null) =>
            call('skill_rate', { p_employee: emp, p_competency: comp, p_level: level })} />}
        </>
      )}

      {editing && <SkillForm initial={editing} courses={data?.courses || []} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
    </div>
  );
}

function Suggestions({ tips, busy, onAssign }: { tips: any[]; busy: boolean; onAssign: (course: string, emp: string) => void }) {
  if (tips.length === 0) {
    return <div className="card"><EmptyState tone="done" icon="check" title="No gaps found"
      line="Everyone is at the level their job needs, or no job needs have been set yet." /></div>;
  }
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>Person</th><th>Skill</th><th>Level now / needed</th><th>Suggested courses</th></tr></thead>
        <tbody>
          {tips.map((t, i) => (
            <tr key={`${t.employee_id}-${t.skill}-${i}`}>
              <td><Link href={`/dashboard/hr/employee/${t.employee_id}`}>{t.person}</Link><div className="muted small">{t.job_title}</div></td>
              <td>{t.skill}</td>
              <td>
                <span className={`badge ${t.gap >= 2 ? 'overdue' : 'due'}`}>{t.have} of {t.need}</span>
                <details className="small"><summary>Why?</summary>{t.why}</details>
              </td>
              <td className="wrap">
                {t.courses.length === 0 ? <span className="muted small">No published course builds this skill yet. Link one on the Skills tab.</span>
                  : t.courses.map((c: any) => (
                    <div key={c.id} style={{ marginBottom: 4 }}>
                      {c.title}{' '}
                      {c.already_given ? <span className="badge active">Already given</span>
                        : <button className="small" disabled={busy} onClick={() => onAssign(c.id, t.employee_id)}>Give this course</button>}
                    </div>
                  ))}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function SkillList({ skills, onEdit, onDelete }: { skills: any[]; onEdit: (s: any) => void; onDelete: (s: any) => void }) {
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>Skill</th><th>Courses that build it</th><th /></tr></thead>
        <tbody>
          {skills.map((s) => (
            <tr key={s.id}>
              <td>{s.name}{s.description && <div className="muted small">{s.description}</div>}</td>
              <td className="wrap">{s.courses.length ? s.courses.map((c: any) => c.title).join(', ') : <span className="muted">None linked</span>}</td>
              <td className="row-actions">
                <button className="ghost small" aria-label={`Edit ${s.name}`} onClick={() => onEdit(s)}>Edit</button>
                <button className="ghost small danger" aria-label={`Delete ${s.name}`} onClick={() => onDelete(s)}>Delete</button>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function LevelSelect({ value, min, disabled, label, onChange }: { value: number | null; min: number; disabled: boolean; label: string; onChange: (v: number | null) => void }) {
  return (
    <select aria-label={label} disabled={disabled} value={value === null ? '' : String(value)}
      onChange={(e) => onChange(e.target.value === '' ? null : Number(e.target.value))}>
      <option value="">-</option>
      {LEVELS.map((name, level) => level >= min && <option key={level} value={level}>{level} {name}</option>)}
    </select>
  );
}

function Needs({ data, busy, onSet }: { data: any; busy: boolean; onSet: (job: string, comp: string, level: number | null) => void }) {
  const [extra, setExtra] = useState('');
  const jobs = useMemo(() => {
    const all = new Set<string>([...(data.job_titles || []), ...data.needs.map((n: any) => n.job_title)]);
    if (extra.trim()) all.add(extra.trim());
    return Array.from(all).sort((a, b) => a.localeCompare(b));
  }, [data, extra]);
  const level = (job: string, comp: string) =>
    data.needs.find((n: any) => n.job_title.toLowerCase() === job.toLowerCase() && n.competency_id === comp)?.level_needed ?? null;
  return (
    <div className="card">
      <p className="muted small">Pick the level each job needs. Leave a dash where a job does not need the skill.</p>
      <label style={{ maxWidth: 320 }}>Add a job title not used yet
        <input maxLength={100} value={extra} onChange={(e) => setExtra(e.target.value)} placeholder="For example Shift lead" />
      </label>
      {jobs.length === 0 ? <p className="muted">No job titles yet. Add job titles to people, or type one above.</p> : (
        <div className="table-wrap" style={{ marginTop: 12 }}>
          <table>
            <thead><tr><th>Job</th>{data.skills.map((s: any) => <th key={s.id}>{s.name}</th>)}</tr></thead>
            <tbody>
              {jobs.map((job) => (
                <tr key={job}>
                  <td>{job}</td>
                  {data.skills.map((s: any) => (
                    <td key={s.id}><LevelSelect min={1} disabled={busy} label={`${s.name} needed for ${job}`} value={level(job, s.id)}
                      onChange={(v) => onSet(job, s.id, v)} /></td>
                  ))}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

function People({ data, busy, onRate }: { data: any; busy: boolean; onRate: (emp: string, comp: string, level: number | null) => void }) {
  const level = (emp: string, comp: string) =>
    data.ratings.find((r: any) => r.employee_id === emp && r.competency_id === comp)?.level ?? null;
  if (data.people.length === 0) return <div className="card"><EmptyState icon="check" title="No people yet" line="Add staff in People first." /></div>;
  return (
    <div className="card table-wrap">
      <p className="muted small">Record where each person is today. A blank means not assessed, which counts as 0.</p>
      <table>
        <thead><tr><th>Person</th>{data.skills.map((s: any) => <th key={s.id}>{s.name}</th>)}</tr></thead>
        <tbody>
          {data.people.map((p: any) => (
            <tr key={p.id}>
              <td>{p.name}<div className="muted small">{p.job_title || 'No job title'}</div></td>
              {data.skills.map((s: any) => (
                <td key={s.id}><LevelSelect min={0} disabled={busy} label={`${p.name} level in ${s.name}`} value={level(p.id, s.id)}
                  onChange={(v) => onRate(p.id, s.id, v)} /></td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function SkillForm({ initial, courses, onClose, onSaved }: { initial: any; courses: any[]; onClose: () => void; onSaved: () => void }) {
  const [name, setName] = useState(initial.name || '');
  const [description, setDescription] = useState(initial.description || '');
  const [chosen, setChosen] = useState<string[]>(initial.course_ids || []);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const toggle = (id: string) => setChosen(chosen.includes(id) ? chosen.filter((x) => x !== id) : [...chosen, id]);
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('learning', 'skill_save', { p_id: initial.id || null, p_name: name, p_description: description, p_course_ids: chosen });
        toast.success(initial.id ? 'Skill saved' : 'Skill added');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={initial.id ? 'Edit skill' : 'New skill'} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Name<input required maxLength={120} value={name} onChange={(e) => setName(e.target.value)} /></label>
        <label style={{ marginTop: 12 }}>What good looks like<textarea rows={2} maxLength={1000} value={description} onChange={(e) => setDescription(e.target.value)} /></label>
        <fieldset style={{ marginTop: 12 }}>
          <legend>Courses that build this skill</legend>
          {courses.length === 0 ? <p className="muted small">No courses yet.</p> : courses.map((c) => (
            <label key={c.id} className="check">
              <input type="checkbox" checked={chosen.includes(c.id)} onChange={() => toggle(c.id)} /> {c.title}
              {c.status !== 'published' && <span className="muted small"> ({c.status})</span>}
            </label>
          ))}
        </fieldset>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="row-actions" style={{ marginTop: 16 }}>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}

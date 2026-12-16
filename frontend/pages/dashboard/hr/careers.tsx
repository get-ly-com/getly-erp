import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { confirmDialog } from '@/components/ConfirmDialog';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Career paths: where someone can go next from the role they hold, how ready they are (skills and time, with the
// reasons), and courses that close their skill gaps. HR managers draw the paths and link courses to skills.
export default function Careers() {
  return <AppShell><CareersApp /></AppShell>;
}

type Gap = { skill_id: string; name: string; need: number; have: number; must_have: boolean };
type Option = { step_id: string; role_id: string; title: string; kind: string; typical_months: number | null; notes: string | null; score: number; band: string; why: string[]; gaps: Gap[] };
type Course = { course_id: string; title: string; summary: string | null; skill: string; for: string; why: string };
type Step = { id: string; from_role: string; to_role: string; from_title: string; to_title: string; kind: string; typical_months: number | null; notes: string | null };
type Ref = { id: string; title?: string; name?: string; job_title?: string | null };
type Data = {
  is_manager: boolean; employee_id: string | null; name: string | null; months: number; role: { id: string; title: string } | null;
  current_fit: { skills_needed: number; skills_met: number; gaps: Gap[] } | null; options: Option[]; learning: Course[];
  people: Ref[]; roles: Ref[]; steps: Step[]; courses: Ref[]; skill_courses: { skill_id: string; course_id: string; skill: string; course: string }[];
};

const BAND: Record<string, { label: string; badge: string }> = {
  ready: { label: 'Ready now', badge: 'done' }, growing: { label: 'Getting there', badge: 'due' }, later: { label: 'Longer term', badge: 'draft' }
};

function CareersApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [person, setPerson] = useState('');
  const [view, setView] = useState('path');
  const [stepForm, setStepForm] = useState<any | null>(null);
  const { busy, run } = useSubmit();

  const load = async (who = person) => {
    try { setData(await rpc<Data>('hr', 'career_overview', who ? { p_employee: who } : {})); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const act = (fn: () => Promise<any>, done: string) => run(async () => {
    try { await fn(); toast.success(done); await load(); return true; }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); return false; }
  });

  if (!data) return <div className="stack"><HrNav />{error ? <ErrorNotice title="Could not open career paths" message={error} onRetry={() => load()} /> : <><SkeletonStats count={3} /><SkeletonTable rows={4} columns={3} /></>}</div>;

  const saveStep = async (e: FormEvent) => {
    e.preventDefault();
    if (await act(() => rpc('hr', 'career_step_save', { p_data: stepForm }), 'Career step saved')) setStepForm(null);
  };

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Career paths</h1>
          <p className="muted">Where you can go next from your role, how ready you are and what to learn. Scores come from skills and time in the company, with the reasons shown.</p>
        </div>
        {data.is_manager && <button className="primary" onClick={() => setStepForm({ from_role: data.roles[0]?.id || '', to_role: '', kind: 'promotion', typical_months: '', notes: '' })}>Add a career step</button>}
      </div>

      {data.is_manager && (
        <div className="actions">
          <Segmented label="View" value={view} onChange={(v: string) => setView(v)} options={[{ value: 'path', label: 'Person’s path' }, { value: 'steps', label: 'All career steps' }, { value: 'courses', label: 'Courses for skills' }]} />
          {view === 'path' && (
            <select aria-label="Person" value={person} onChange={(e) => { setPerson(e.target.value); load(e.target.value); }}>
              <option value="">Me</option>
              {data.people.map((p) => <option key={p.id} value={p.id}>{p.name}{p.job_title ? ` · ${p.job_title}` : ''}</option>)}
            </select>
          )}
        </div>
      )}

      {view === 'steps' ? (
        <StepsList data={data} busy={busy} onEdit={(s) => setStepForm({ ...s, typical_months: s.typical_months ?? '', notes: s.notes || '' })}
          onDelete={async (s) => { if (await confirmDialog(`Remove the step ${s.from_title} to ${s.to_title}?`)) act(() => rpc('hr', 'career_step_delete', { p_id: s.id }), 'Step removed'); }} />
      ) : view === 'courses' ? (
        <SkillCourses data={data} busy={busy} act={act} />
      ) : (
        <PersonPath data={data} />
      )}

      {stepForm && (
        <Modal title={stepForm.id ? 'Edit career step' : 'Add a career step'} onClose={() => setStepForm(null)}>
          <form className="stack" onSubmit={saveStep}>
            <label>From role<select required value={stepForm.from_role} onChange={(e) => setStepForm({ ...stepForm, from_role: e.target.value })}>
              <option value="">Pick a role…</option>{data.roles.map((r) => <option key={r.id} value={r.id}>{r.title}</option>)}</select></label>
            <label>To role<select required value={stepForm.to_role} onChange={(e) => setStepForm({ ...stepForm, to_role: e.target.value })}>
              <option value="">Pick a role…</option>{data.roles.filter((r) => r.id !== stepForm.from_role).map((r) => <option key={r.id} value={r.id}>{r.title}</option>)}</select></label>
            <label>Type of move<select value={stepForm.kind} onChange={(e) => setStepForm({ ...stepForm, kind: e.target.value })}>
              <option value="promotion">Step up</option><option value="sideways">Sideways move</option></select></label>
            <label>Typical months before this move<input type="number" min={0} max={240} value={stepForm.typical_months} onChange={(e) => setStepForm({ ...stepForm, typical_months: e.target.value })} placeholder="e.g. 18" /></label>
            <label>Notes<textarea rows={2} maxLength={500} value={stepForm.notes} onChange={(e) => setStepForm({ ...stepForm, notes: e.target.value })} /></label>
            <div className="actions"><button type="button" className="ghost" onClick={() => setStepForm(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

function GapList({ gaps }: { gaps: Gap[] }) {
  if (!gaps.length) return <p className="muted small">No skill gaps.</p>;
  return <ul className="small">{gaps.map((g) => <li key={g.skill_id}>{g.name}: has {g.have || 'none'}, needs {g.need}{g.must_have ? ' (must have)' : ''}</li>)}</ul>;
}

function PersonPath({ data }: { data: Data }) {
  if (!data.employee_id) return <div className="card"><EmptyState icon="team" title="No staff record linked" line="Your login is not linked to a staff record yet. Ask HR to link it." /></div>;
  if (!data.role) return <div className="card"><EmptyState icon="team" title={`No role profile for ${data.name}`} line="Career paths start from a role profile. Match the job title to a role profile under Roles and job descriptions." /></div>;
  return (
    <>
      <div className="stats">
        <div className="card"><div className="stat-label">Current role</div><div className="stat-value" style={{ fontSize: '1.2rem' }}>{data.role.title}</div><div className="muted small">{data.name} · {data.months} months in the company</div></div>
        <div className="card"><div className="stat-label">Skills for this role</div><div className="stat-value">{data.current_fit?.skills_met ?? 0} / {data.current_fit?.skills_needed ?? 0}</div><div className="muted small">met at the level needed</div></div>
        <div className="card"><div className="stat-label">Next moves</div><div className="stat-value">{data.options.length}</div></div>
      </div>

      {data.options.length === 0 ? (
        <div className="card"><EmptyState icon="team" title="No next moves drawn yet" line="HR has not added career steps from this role yet." /></div>
      ) : data.options.map((o) => (
        <section key={o.step_id} className="card stack" aria-label={o.title}>
          <div className="page-head">
            <div>
              <h2 style={{ margin: 0 }}>{o.title} <span className={`badge ${BAND[o.band].badge}`}>{BAND[o.band].label}</span></h2>
              <p className="muted small" style={{ margin: 0 }}>{o.kind === 'promotion' ? 'Step up' : 'Sideways move'}{o.typical_months ? ` · usually after ${o.typical_months} months` : ''}{o.notes ? ` · ${o.notes}` : ''}</p>
            </div>
            <div className="stat-value">{o.score}<span className="muted small"> / 100</span></div>
          </div>
          <div><strong className="small">Why this score</strong><ul className="small">{o.why.map((w) => <li key={w}>{w}</li>)}</ul></div>
          <div><strong className="small">Skills to build</strong><GapList gaps={o.gaps} /></div>
        </section>
      ))}

      <section className="card stack" aria-label="Suggested learning">
        <h2 style={{ margin: 0 }}>Suggested learning</h2>
        {data.learning.length === 0 ? <p className="muted small">No courses match the skill gaps yet. HR can link courses to skills.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Course</th><th>Builds</th><th>For</th><th>Why suggested</th></tr></thead>
              <tbody>{data.learning.map((c) => (
                <tr key={c.course_id}><td><Link href={`/dashboard/hr/learning/${c.course_id}`}>{c.title}</Link>{c.summary && <span className="muted small" style={{ display: 'block' }}>{c.summary}</span>}</td>
                  <td>{c.skill}</td><td>{c.for === 'current role' ? 'Current role' : 'Next move'}</td><td className="small">{c.why}</td></tr>
              ))}</tbody>
            </table>
          </div>
        )}
      </section>
    </>
  );
}

function StepsList({ data, busy, onEdit, onDelete }: { data: Data; busy: boolean; onEdit: (s: Step) => void; onDelete: (s: Step) => void }) {
  if (!data.steps.length) return <div className="card"><EmptyState icon="team" title="No career steps yet" line="Add the usual moves between roles, for example Sales assistant to Sales executive." /></div>;
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>From</th><th>To</th><th>Type</th><th className="num">Typical months</th><th>Notes</th><th /></tr></thead>
        <tbody>{data.steps.map((s) => (
          <tr key={s.id}><td>{s.from_title}</td><td>{s.to_title}</td><td>{s.kind === 'promotion' ? 'Step up' : 'Sideways'}</td><td className="num">{s.typical_months ?? '—'}</td><td className="small">{s.notes || '—'}</td>
            <td className="num"><button className="ghost small" onClick={() => onEdit(s)}>Edit</button><button className="ghost small" disabled={busy} onClick={() => onDelete(s)}>Remove</button></td></tr>
        ))}</tbody>
      </table>
    </div>
  );
}

function SkillCourses({ data, busy, act }: { data: Data; busy: boolean; act: (fn: () => Promise<any>, done: string) => Promise<boolean | undefined> }) {
  const [skills, setSkills] = useState<{ id: string; name: string }[]>([]);
  const [skill, setSkill] = useState('');
  const [course, setCourse] = useState('');
  useEffect(() => { rpc<any>('hr', 'skills_overview').then((d) => setSkills(d.skills)).catch(() => setSkills([])); }, []);
  const link = (e: FormEvent) => {
    e.preventDefault();
    act(() => rpc('hr', 'skill_course_link', { p_skill: skill, p_course: course }), 'Course linked').then(() => setCourse(''));
  };
  return (
    <section className="card stack" aria-label="Courses for skills">
      <p className="muted small">Linked courses are suggested to anyone short of that skill. Skills with no linked course fall back to courses whose title or summary mentions the skill.</p>
      <form className="actions" onSubmit={link}>
        <select aria-label="Skill" required value={skill} onChange={(e) => setSkill(e.target.value)}><option value="">Pick a skill…</option>{skills.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select>
        <select aria-label="Course" required value={course} onChange={(e) => setCourse(e.target.value)}><option value="">Pick a published course…</option>{data.courses.map((c) => <option key={c.id} value={c.id}>{c.title}</option>)}</select>
        <button className="primary" disabled={busy || !skill || !course}>Link</button>
      </form>
      {data.skill_courses.length === 0 ? <p className="muted small">No courses linked yet.</p> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Skill</th><th>Course</th><th /></tr></thead>
            <tbody>{data.skill_courses.map((k) => (
              <tr key={k.skill_id + k.course_id}><td>{k.skill}</td><td>{k.course}</td>
                <td className="num"><button className="ghost small" disabled={busy} onClick={() => act(() => rpc('hr', 'skill_course_link', { p_skill: k.skill_id, p_course: k.course_id, p_remove: true }), 'Link removed')}>Unlink</button></td></tr>
            ))}</tbody>
          </table>
        </div>
      )}
    </section>
  );
}

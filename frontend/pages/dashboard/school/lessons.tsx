import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import SchoolNav from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import st from '@/styles/school.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Lesson plans: a plan for each lesson with objectives, activities, resources, how learning is checked and homework.
// The week view lines plans up with the class timetable so lessons without a plan stand out.
export default function Lessons() {
  return <AppShell><LessonsApp /></AppShell>;
}

type Status = 'draft' | 'ready' | 'taught';
type Plan = { id: string; class_id: string; class: string | null; subject_id: string | null; subject: string | null; teacher_id: string | null; teacher: string | null;
  period_id: string | null; period: string | null; period_start: string | null; planned_on: string; title: string; objectives: string | null; activities: string | null;
  resources: string | null; assessment: string | null; homework: string | null; status: Status; reflection: string | null; by: string | null; can_edit: boolean };
type Slot = { weekday: number; period_id: string; subject_id: string | null; subject: string | null; teacher_id: string | null; teacher: string | null };
type Data = { can_admin: boolean; from: string; to: string; classes: { id: string; name: string }[]; subjects: { id: string; name: string }[];
  teachers: { id: string; name: string }[]; periods: { id: string; name: string; starts_at: string; ends_at: string }[]; slots: Slot[]; plans: Plan[] };
type Form = { id?: string; class_id: string; subject_id: string; teacher_id: string; period_id: string; planned_on: string; title: string; objectives: string;
  activities: string; resources: string; assessment: string; homework: string; status: Status; reflection: string; can_edit: boolean };

const STATUS: Record<Status, string> = { draft: 'Draft', ready: 'Ready', taught: 'Taught' };
const BADGE: Record<Status, string> = { draft: 'pending', ready: 'sent', taught: 'paid' };

const addDays = (iso: string, n: number) => { const d = new Date(`${iso}T00:00:00`); d.setDate(d.getDate() + n); return toIso(d); };
const toIso = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const monday = (iso: string) => { const d = new Date(`${iso}T00:00:00`); const wd = (d.getDay() + 6) % 7; d.setDate(d.getDate() - wd); return toIso(d); };
const isoWeekday = (iso: string) => ((new Date(`${iso}T00:00:00`).getDay() + 6) % 7) + 1;
const dayName = (iso: string) => new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, { weekday: 'long', day: 'numeric', month: 'short' });

const blank = (over: Partial<Form> = {}): Form => ({ class_id: '', subject_id: '', teacher_id: '', period_id: '', planned_on: today(), title: '', objectives: '',
  activities: '', resources: '', assessment: '', homework: '', status: 'draft', reflection: '', can_edit: true, ...over });

function LessonsApp() {
  const [classId, setClassId] = useState('');
  const [week, setWeek] = useState(() => monday(today()));
  const [days, setDays] = useState(5);
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<Form | null>(null);
  const [copy, setCopy] = useState<{ plan: Plan; planned_on: string; class_id: string } | null>(null);
  const { busy, run } = useSubmit();

  const load = () => rpc<Data>('learning', 'school_lesson_plans', { p_class: classId || null, p_from: week, p_to: addDays(week, 6) })
    .then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, [classId, week]);

  const dates = Array.from({ length: days }, (_, i) => addDays(week, i));
  const plansOn = (iso: string) => (data?.plans || []).filter((p) => p.planned_on === iso);
  const slotsOn = (iso: string) => (data?.slots || []).filter((s) => s.weekday === isoWeekday(iso));
  const counts = (data?.plans || []).reduce((acc, p) => ({ ...acc, [p.status]: (acc[p.status] || 0) + 1 }), {} as Record<string, number>);
  const unplanned = dates.reduce((n, iso) => n + slotsOn(iso).filter((s) => !plansOn(iso).some((p) => p.period_id === s.period_id)).length, 0);

  const edit = (p: Plan) => setForm({ id: p.id, class_id: p.class_id, subject_id: p.subject_id || '', teacher_id: p.teacher_id || '', period_id: p.period_id || '',
    planned_on: p.planned_on, title: p.title, objectives: p.objectives || '', activities: p.activities || '', resources: p.resources || '',
    assessment: p.assessment || '', homework: p.homework || '', status: p.status, reflection: p.reflection || '', can_edit: p.can_edit });

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    run(async () => {
      try {
        const { can_edit, ...rest } = form;
        await rpc('learning', 'school_lesson_plan_save', { p_data: rest });
        toast.success('Lesson plan saved');
        setForm(null);
        await load();
      } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
    });
  };

  const remove = () => form?.id && run(async () => {
    if (!(await confirmDialog(`Delete the plan "${form.title}"?`))) return;
    try { await rpc('learning', 'school_lesson_plan_delete', { p_id: form.id }); toast.success('Plan deleted'); setForm(null); await load(); }
    catch (err: any) { toast.error('Could not delete', { detail: err.message }); }
  });

  const doCopy = (event: FormEvent) => {
    event.preventDefault();
    if (!copy) return;
    run(async () => {
      try {
        await rpc('learning', 'school_lesson_plan_copy', { p_id: copy.plan.id, p_data: { planned_on: copy.planned_on, class_id: copy.class_id } });
        toast.success('Copied as a draft', { detail: `${copy.plan.title} on ${formatDate(copy.planned_on)}` });
        setCopy(null);
        await load();
      } catch (err: any) { toast.error('Could not copy', { detail: err.message }); }
    });
  };

  const field = (key: keyof Form, label: string, rows: number, max: number, placeholder?: string) => (
    <label>{label}<textarea rows={rows} maxLength={max} disabled={!form?.can_edit} placeholder={placeholder} value={String(form?.[key] ?? '')}
      onChange={(e) => form && setForm({ ...form, [key]: e.target.value })} /></label>
  );

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div>
          <h1>Lesson plans</h1>
          <p className="muted">Plan each lesson: what students will learn, how you will teach it and check it, and the homework. Choose a class to see its timetable alongside.</p>
        </div>
        <div className="actions">
          <button className="primary" disabled={!data?.classes.length} onClick={() => setForm(blank({ class_id: classId, planned_on: dates.includes(today()) ? today() : week }))}>New plan</button>
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}

      <div className="card form-grid">
        <label>Class
          <select value={classId} onChange={(e) => setClassId(e.target.value)}>
            <option value="">All classes</option>
            {(data?.classes || []).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
          </select>
        </label>
        <label>Week starting<input type="date" value={week} onChange={(e) => e.target.value && setWeek(monday(e.target.value))} /></label>
        <label>Days
          <select value={days} onChange={(e) => setDays(Number(e.target.value))}>
            <option value={5}>Monday to Friday</option>
            <option value={6}>Monday to Saturday</option>
            <option value={7}>Whole week</option>
          </select>
        </label>
        <div className="actions">
          <button className="ghost" onClick={() => setWeek(addDays(week, -7))}>Previous week</button>
          <button className="ghost" onClick={() => setWeek(monday(today()))}>This week</button>
          <button className="ghost" onClick={() => setWeek(addDays(week, 7))}>Next week</button>
        </div>
      </div>

      {!data ? (error ? null : <SkeletonTable rows={6} columns={4} />) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Plans this week</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{data.plans.length}</strong>
              <span className="muted small">{counts.ready || 0} ready, {counts.taught || 0} taught, {counts.draft || 0} draft</span></div>
            {classId && <div className="card"><span className="muted small">Timetabled lessons with no plan</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{unplanned}</strong></div>}
          </div>

          {data.plans.length === 0 && !data.slots.length ? (
            <div className="card"><EmptyState icon="docs" title="No lesson plans this week" line="Add a plan for a lesson, or choose a class to see its timetable and plan each lesson in turn." /></div>
          ) : (
            dates.map((iso) => {
              const plans = plansOn(iso);
              const open = slotsOn(iso).filter((s) => !plans.some((p) => p.period_id === s.period_id));
              if (!plans.length && !open.length) return null;
              return (
                <section key={iso} className="card stack">
                  <h2 style={{ margin: 0 }}>{dayName(iso)}</h2>
                  <div className="table-wrap">
                    <table>
                      <thead><tr><th>Period</th>{!classId && <th>Class</th>}<th>Subject</th><th className={st.wide}>Lesson</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
                      <tbody>
                        {plans.map((p) => (
                          <tr key={p.id}>
                            <td className="small">{p.period ? `${p.period}${p.period_start ? ` (${p.period_start})` : ''}` : <span className="muted">Any time</span>}</td>
                            {!classId && <td className="small">{p.class}</td>}
                            <td className="small">{p.subject || ''}{p.teacher && <div className="muted">{p.teacher}</div>}</td>
                            <td className={st.wide}><strong>{p.title}</strong>{p.objectives && <div className="muted small">{p.objectives}</div>}</td>
                            <td><span className={`badge ${BADGE[p.status]}`}>{STATUS[p.status]}</span></td>
                            <td><div className="row-actions">
                              <button className="ghost" aria-label={`Open ${p.title}`} onClick={() => edit(p)}>{p.can_edit ? 'Edit' : 'View'}</button>
                              <button className="ghost" aria-label={`Copy ${p.title}`} onClick={() => setCopy({ plan: p, planned_on: addDays(p.planned_on, 7), class_id: p.class_id })}>Copy</button>
                            </div></td>
                          </tr>
                        ))}
                        {open.map((s) => {
                          const per = data.periods.find((x) => x.id === s.period_id);
                          return (
                            <tr key={`${iso}-${s.period_id}`}>
                              <td className="small">{per ? `${per.name} (${per.starts_at})` : ''}</td>
                              {!classId && <td />}
                              <td className="small">{s.subject || ''}{s.teacher && <div className="muted">{s.teacher}</div>}</td>
                              <td className={`muted small ${st.wide}`}>No plan yet</td>
                              <td />
                              <td><button className="ghost" aria-label={`Plan ${s.subject || 'lesson'} on ${dayName(iso)}`}
                                onClick={() => setForm(blank({ class_id: classId, subject_id: s.subject_id || '', teacher_id: s.teacher_id || '', period_id: s.period_id, planned_on: iso }))}>Plan</button></td>
                            </tr>
                          );
                        })}
                      </tbody>
                    </table>
                  </div>
                </section>
              );
            })
          )}
        </>
      )}

      {form && data && (
        <Modal title={form.id ? (form.can_edit ? 'Edit lesson plan' : 'Lesson plan') : 'New lesson plan'} onClose={() => setForm(null)}>
          <form className="stack" onSubmit={save}>
            <fieldset disabled={!form.can_edit} style={{ border: 0, padding: 0, margin: 0 }} className="stack">
              <label>Title<input required maxLength={200} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} placeholder="Adding fractions with the same denominator" /></label>
              <div className="form-grid">
                <label>Class
                  <select required value={form.class_id} onChange={(e) => setForm({ ...form, class_id: e.target.value })}>
                    <option value="">Choose</option>
                    {data.classes.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                  </select>
                </label>
                <label>Subject
                  <select value={form.subject_id} onChange={(e) => setForm({ ...form, subject_id: e.target.value })}>
                    <option value="">None</option>
                    {data.subjects.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
                  </select>
                </label>
                <label>Teacher
                  <select value={form.teacher_id} onChange={(e) => setForm({ ...form, teacher_id: e.target.value })}>
                    <option value="">None</option>
                    {data.teachers.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
                  </select>
                </label>
                <label>Date<input type="date" required value={form.planned_on} onChange={(e) => setForm({ ...form, planned_on: e.target.value })} /></label>
                <label>Period
                  <select value={form.period_id} onChange={(e) => setForm({ ...form, period_id: e.target.value })}>
                    <option value="">Any time</option>
                    {data.periods.map((p) => <option key={p.id} value={p.id}>{p.name} ({p.starts_at} to {p.ends_at})</option>)}
                  </select>
                </label>
                <label>Status
                  <select value={form.status} onChange={(e) => setForm({ ...form, status: e.target.value as Status })}>
                    {(Object.keys(STATUS) as Status[]).map((s) => <option key={s} value={s}>{STATUS[s]}</option>)}
                  </select>
                </label>
              </div>
              {field('objectives', 'Learning objectives', 2, 4000, 'By the end of the lesson students can add two fractions with the same denominator')}
              {field('activities', 'Activities', 4, 8000, 'Starter (5 min), teaching with pizza slices (15 min), pair work (15 min), plenary (5 min)')}
              {field('resources', 'Resources', 2, 4000, 'Fraction cards, worksheet 4B, whiteboard pens')}
              {field('assessment', 'How you will check learning', 2, 4000, 'Exit ticket with three questions')}
              {field('homework', 'Homework', 2, 2000)}
              {(form.status === 'taught' || form.reflection) && field('reflection', 'After the lesson', 2, 4000, 'What went well, what to change next time')}
            </fieldset>
            {!form.can_edit && <p className="muted small">Only the person who wrote this plan, or an admin, can change it. You can copy it to make your own.</p>}
            <div className="actions">
              {form.id && form.can_edit && <button type="button" className="danger" disabled={busy} onClick={remove}>Delete</button>}
              <button type="button" onClick={() => setForm(null)}>{form.can_edit ? 'Cancel' : 'Close'}</button>
              {form.can_edit && <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>}
            </div>
          </form>
        </Modal>
      )}

      {copy && data && (
        <Modal title="Copy lesson plan" onClose={() => setCopy(null)}>
          <form className="stack" onSubmit={doCopy}>
            <p className="muted small">A copy of &ldquo;{copy.plan.title}&rdquo; is made as a draft. The note after the lesson is not copied.</p>
            <div className="form-grid">
              <label>Date<input type="date" required value={copy.planned_on} onChange={(e) => setCopy({ ...copy, planned_on: e.target.value })} /></label>
              <label>Class
                <select value={copy.class_id} onChange={(e) => setCopy({ ...copy, class_id: e.target.value })}>
                  {data.classes.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                </select>
              </label>
            </div>
            <div className="actions">
              <button type="button" onClick={() => setCopy(null)}>Cancel</button>
              <button className="primary" disabled={busy}>{busy ? 'Copying…' : 'Copy'}</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}

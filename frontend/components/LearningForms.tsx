import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/people.module.css';

const blank = (value: any) => (value === null || value === undefined ? '' : String(value));

export function CourseForm({ course, onClose, onSaved }: { course?: any; onClose: () => void; onSaved: (course: any) => void }) {
  const [form, setForm] = useState({
    title: blank(course?.title), summary: blank(course?.summary), is_required: Boolean(course?.is_required), pass_mark: blank(course?.pass_mark),
    valid_months: blank(course?.valid_months), renew_days_before: blank(course?.renew_days_before || 30), default_due_days: blank(course?.default_due_days || 14)
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const saved = await rpc('learning', 'save_course', { p_course: course?.id || null, p_data: form });
        toast.success(course ? 'Course saved' : 'Course added', { detail: course ? form.title : 'Now add lessons, then publish it.' });
        onSaved(saved);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={course ? 'Course settings' : 'New course'} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Title<input required maxLength={160} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} /></label>
        <label style={{ marginTop: 12 }}>What it covers<textarea rows={3} maxLength={2000} value={form.summary} onChange={(e) => setForm({ ...form, summary: e.target.value })} /></label>
        <div className={s.fields} style={{ marginTop: 12 }}>
          <label>Pass mark (%)<input type="number" min="1" max="100" placeholder="No quiz" value={form.pass_mark} onChange={(e) => setForm({ ...form, pass_mark: e.target.value })} />
            <span className={s.fieldHint}>Leave blank for no quiz</span></label>
          <label>Certificate lasts (months)<input type="number" min="1" max="120" placeholder="Never expires" value={form.valid_months} onChange={(e) => setForm({ ...form, valid_months: e.target.value })} /></label>
          <label>Renew this many days before<input type="number" min="1" max="180" value={form.renew_days_before} onChange={(e) => setForm({ ...form, renew_days_before: e.target.value })} /></label>
          <label>Days to finish, by default<input type="number" min="1" max="365" value={form.default_due_days} onChange={(e) => setForm({ ...form, default_due_days: e.target.value })} /></label>
        </div>
        <label className={s.check} style={{ marginTop: 12 }}>
          <input type="checkbox" checked={form.is_required} onChange={(e) => setForm({ ...form, is_required: e.target.checked })} /> Required for everyone (shows in Required training)
        </label>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>{course ? 'Save' : 'Add course'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

export function LessonForm({ courseId, lesson, onClose, onSaved }: { courseId: string; lesson?: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ title: blank(lesson?.title), body: blank(lesson?.body), video_url: blank(lesson?.video_url), minutes: blank(lesson?.minutes) });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('learning', 'save_lesson', { p_course: courseId, p_lesson: lesson?.id || null, p_data: form });
        toast.success(lesson ? 'Lesson saved' : 'Lesson added', { detail: form.title });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={lesson ? 'Edit lesson' : 'New lesson'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Title<input required maxLength={160} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} /></label>
          <label>Minutes it takes<input type="number" min="1" max="600" value={form.minutes} onChange={(e) => setForm({ ...form, minutes: e.target.value })} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Video link<input type="url" maxLength={500} placeholder="https://www.youtube.com/watch?v=..." value={form.video_url}
            onChange={(e) => setForm({ ...form, video_url: e.target.value })} /></label>
        </div>
        <label style={{ marginTop: 12 }}>Lesson text<textarea rows={12} maxLength={50000} value={form.body} onChange={(e) => setForm({ ...form, body: e.target.value })} /></label>
        <p className="muted small">Add text, a video link, or both. YouTube and Vimeo links play on the page; other links open in a new tab.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

export function QuestionForm({ courseId, question, onClose, onSaved }: { courseId: string; question?: any; onClose: () => void; onSaved: () => void }) {
  const start: string[] = question?.options?.length ? [...question.options] : ['', '', ''];
  const [prompt, setPrompt] = useState(blank(question?.prompt));
  const [options, setOptions] = useState<string[]>(start);
  const [answer, setAnswer] = useState<number>(question?.answer ?? 0);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      // Blank answers are dropped, so the right answer's place is counted among the filled ones
      const filled = options.map((text, i) => ({ text: text.trim(), i })).filter((row) => row.text);
      const place = filled.findIndex((row) => row.i === answer);
      if (place < 0) {
        setError('The right answer is blank. Fill it in or choose another.');
        return;
      }
      try {
        await rpc('learning', 'save_question', { p_course: courseId, p_question: question?.id || null,
          p_data: { prompt, options: filled.map((row) => row.text), answer: place } });
        toast.success(question ? 'Question saved' : 'Question added');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={question ? 'Edit question' : 'New question'} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Question<textarea rows={2} required maxLength={1000} value={prompt} onChange={(e) => setPrompt(e.target.value)} /></label>
        <fieldset style={{ border: 0, padding: 0, margin: '12px 0 0', display: 'grid', gap: 8 }}>
          <legend className="small">Answers to choose from. Pick the right one.</legend>
          {options.map((text, i) => (
            <div key={i} style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
              <input type="radio" name="answer" aria-label={`Answer ${i + 1} is right`} checked={answer === i} onChange={() => setAnswer(i)} />
              <input aria-label={`Answer ${i + 1}`} maxLength={300} value={text} onChange={(e) => setOptions(options.map((x, j) => (j === i ? e.target.value : x)))} />
              {options.length > 2 && <button type="button" className="small ghost" onClick={() => { setOptions(options.filter((_, j) => j !== i)); if (answer >= i && answer > 0) setAnswer(answer - 1); }}>Remove</button>}
            </div>
          ))}
          {options.length < 6 && <div><button type="button" className="small" onClick={() => setOptions([...options, ''])}>Add an answer</button></div>}
        </fieldset>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

export function AssignForm({ course, onClose, onSaved }: { course: any; onClose: () => void; onSaved: () => void }) {
  const [people, setPeople] = useState<any[]>([]);
  const [departments, setDepartments] = useState<any[]>([]);
  const [chosen, setChosen] = useState<string[]>([]);
  const [teams, setTeams] = useState<string[]>([]);
  const due = new Date(Date.now() + (course.default_due_days || 14) * 86400000).toISOString().slice(0, 10);
  const [dueDate, setDueDate] = useState(due);
  const [error, setError] = useState('');
  useEffect(() => {
    api.get('/api/hr/employees').then((rows) => setPeople((rows || []).filter((row: any) => !row.end_date || row.end_date >= new Date().toISOString().slice(0, 10))))
      .catch(() => setPeople([]));
    api.get('/api/hr/departments').then(setDepartments).catch(() => setDepartments([]));
  }, []);
  const flip = (list: string[], id: string) => (list.includes(id) ? list.filter((x) => x !== id) : [...list, id]);
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc('learning', 'assign', { p_course: course.id, p_data: { employee_ids: chosen, department_ids: teams, due_date: dueDate } });
        toast.success(`Given to ${result.added} ${result.added === 1 ? 'person' : 'people'}`, {
          detail: `Due ${formatDate(result.due_date)}.${result.skipped ? ` ${result.skipped} already had it open.` : ''} People with a login get an alert.` });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Give ${course.title}`} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Due by<input type="date" required value={dueDate} onChange={(e) => setDueDate(e.target.value)} /></label>
        {departments.length > 0 && (
          <fieldset style={{ border: 0, padding: 0, margin: '12px 0 0' }}>
            <legend className="small">Whole departments (everyone in them now)</legend>
            <div className={s.chips} style={{ marginTop: 6 }}>
              {departments.map((row) => (
                <label key={row.id} className={s.check}><input type="checkbox" checked={teams.includes(row.id)} onChange={() => setTeams(flip(teams, row.id))} /> {row.name}</label>
              ))}
            </div>
          </fieldset>
        )}
        <fieldset style={{ border: 0, padding: 0, margin: '12px 0 0' }}>
          <legend className="small">People</legend>
          <div style={{ display: 'flex', gap: 8, margin: '6px 0' }}>
            <button type="button" className="small ghost" onClick={() => setChosen(people.map((row) => row.id))}>Everyone</button>
            <button type="button" className="small ghost" onClick={() => setChosen([])}>No one</button>
          </div>
          <div style={{ display: 'grid', gap: 6, maxHeight: 260, overflow: 'auto' }}>
            {people.map((row) => (
              <label key={row.id} className={s.check}>
                <input type="checkbox" checked={chosen.includes(row.id)} onChange={() => setChosen(flip(chosen, row.id))} /> {row.first_name} {row.last_name}
                {row.job_title && <span className="muted small">{row.job_title}</span>}
              </label>
            ))}
          </div>
        </fieldset>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy || (!chosen.length && !teams.length)}>Give course</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

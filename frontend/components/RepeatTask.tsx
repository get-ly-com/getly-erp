import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/projects.module.css';

// Repeat a project task (migration 894). The next one is made when this one is done, from its due
// date, so a backlog of copies never piles up. Rules live on projects.tasks.recurrence.

export type RepeatRule = {
  freq: 'daily' | 'weekly' | 'monthly' | 'yearly';
  interval?: number;
  weekdays?: number[];
  month_day?: number;
  month_week?: number;
  month_weekday?: number;
  until?: string;
  count?: number;
  anchor?: string;
};

export const WEEKDAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const WEEKDAY_NAMES = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const UNITS: Record<RepeatRule['freq'], string> = { daily: 'day', weekly: 'week', monthly: 'month', yearly: 'year' };
const isoDow = (iso?: string | null) => {
  const day = iso ? new Date(`${iso}T00:00:00Z`).getUTCDay() : new Date().getDay();
  return day === 0 ? 7 : day;
};
const dayOf = (iso?: string | null) => (iso ? Number(iso.slice(8, 10)) : new Date().getDate());
const short = (iso: string) => new Date(`${iso}T00:00:00Z`).toLocaleDateString('en-US', { weekday: 'short', month: 'short', day: 'numeric', timeZone: 'UTC' });

type Form = {
  freq: '' | RepeatRule['freq'];
  interval: string;
  weekdays: number[];
  monthMode: 'day' | 'last' | 'weekday';
  month_day: string;
  month_week: string;
  month_weekday: string;
  ends: 'never' | 'until' | 'count';
  until: string;
  count: string;
};

const toForm = (rule: RepeatRule | null | undefined, due?: string | null): Form => ({
  freq: rule?.freq || '',
  interval: String(rule?.interval || 1),
  weekdays: rule?.weekdays?.length ? rule.weekdays : [isoDow(due)],
  monthMode: rule?.month_week ? 'weekday' : rule?.month_day === -1 ? 'last' : 'day',
  month_day: String(rule?.month_day && rule.month_day > 0 ? rule.month_day : dayOf(due)),
  month_week: String(rule?.month_week || 1),
  month_weekday: String(rule?.month_weekday || isoDow(due)),
  ends: rule?.until ? 'until' : rule?.count ? 'count' : 'never',
  until: rule?.until || '',
  count: String(rule?.count || 5)
});

// Form to the rule the database checks. anchor and dates are added by the database.
export const toRule = (f: Form): RepeatRule | null => {
  if (!f.freq) return null;
  const rule: RepeatRule = { freq: f.freq, interval: Math.max(1, Math.min(99, Number(f.interval) || 1)) };
  if (f.freq === 'weekly') rule.weekdays = f.weekdays.slice().sort();
  if (f.freq === 'monthly') {
    if (f.monthMode === 'last') rule.month_day = -1;
    else if (f.monthMode === 'weekday') { rule.month_week = Number(f.month_week); rule.month_weekday = Number(f.month_weekday); }
    else rule.month_day = Number(f.month_day);
  }
  if (f.ends === 'until' && f.until) rule.until = f.until;
  if (f.ends === 'count') rule.count = Number(f.count);
  return rule;
};

// The fields alone, shared by the task drawer and the template editor (which has no dates, so no "until")
export function RepeatFields({ form, onChange, allowUntil = true }: { form: Form; onChange: (next: Form) => void; allowUntil?: boolean }) {
  const set = (key: keyof Form, value: any) => onChange({ ...form, [key]: value });
  return (
    <div className="form-grid">
      <label>Repeat
        <select value={form.freq} onChange={(e) => set('freq', e.target.value)}>
          <option value="">Does not repeat</option>
          <option value="daily">Daily</option>
          <option value="weekly">Weekly</option>
          <option value="monthly">Monthly</option>
          <option value="yearly">Yearly</option>
        </select>
      </label>
      {form.freq && (
        <label>Every
          <span style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
            <input type="number" min="1" max="99" value={form.interval} onChange={(e) => set('interval', e.target.value)} style={{ width: 80 }} />
            <span className="muted">{UNITS[form.freq]}{Number(form.interval) > 1 ? 's' : ''}</span>
          </span>
        </label>
      )}
      {form.freq === 'weekly' && (
        <div style={{ gridColumn: '1 / -1', display: 'grid', gap: 6 }}>
          <span className="stat-label">On</span>
          <div className={s.people} role="group" aria-label="Weekdays">
            {WEEKDAYS.map((label, i) => (
              <button key={label} type="button" className={s.personChip} aria-pressed={form.weekdays.includes(i + 1)}
                onClick={() => {
                  const next = form.weekdays.includes(i + 1) ? form.weekdays.filter((d) => d !== i + 1) : [...form.weekdays, i + 1];
                  if (next.length) set('weekdays', next);
                }}>{label}</button>
            ))}
          </div>
        </div>
      )}
      {form.freq === 'monthly' && (
        <>
          <label>On
            <select value={form.monthMode} onChange={(e) => set('monthMode', e.target.value)}>
              <option value="day">A day of the month</option>
              <option value="last">The last day</option>
              <option value="weekday">A weekday, like the second Tuesday</option>
            </select>
          </label>
          {form.monthMode === 'day' && (
            <label>Day<input type="number" min="1" max="31" value={form.month_day} onChange={(e) => set('month_day', e.target.value)} /></label>
          )}
          {form.monthMode === 'weekday' && (
            <label>Which
              <span style={{ display: 'flex', gap: 6 }}>
                <select aria-label="Which week" value={form.month_week} onChange={(e) => set('month_week', e.target.value)}>
                  <option value="1">First</option><option value="2">Second</option><option value="3">Third</option><option value="4">Fourth</option><option value="-1">Last</option>
                </select>
                <select aria-label="Weekday" value={form.month_weekday} onChange={(e) => set('month_weekday', e.target.value)}>
                  {WEEKDAY_NAMES.map((name, i) => <option key={name} value={i + 1}>{name}</option>)}
                </select>
              </span>
            </label>
          )}
        </>
      )}
      {form.freq && (
        <label>Ends
          <span style={{ display: 'flex', gap: 6 }}>
            <select value={form.ends} onChange={(e) => set('ends', e.target.value)}>
              <option value="never">Never</option>
              {allowUntil && <option value="until">On a date</option>}
              <option value="count">After a number of times</option>
            </select>
            {form.ends === 'until' && allowUntil && <input type="date" aria-label="Last date" required value={form.until} onChange={(e) => set('until', e.target.value)} />}
            {form.ends === 'count' && <input type="number" aria-label="Times in all" min="2" max="500" value={form.count} onChange={(e) => set('count', e.target.value)} style={{ width: 90 }} />}
          </span>
        </label>
      )}
    </div>
  );
}

export const repeatForm = toForm;

export default function RepeatTask({ task, editable, onChanged }: { task: any; editable: boolean; onChanged: () => Promise<void> }) {
  const [form, setForm] = useState<Form>(() => toForm(task.recurrence, task.due_date));
  const [preview, setPreview] = useState<{ label: string | null; next_dates: string[] } | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const rule = toRule(form);
  const ruleKey = JSON.stringify(rule);
  const saved = JSON.stringify(task.recurrence ? toRule(toForm(task.recurrence, task.due_date)) : null) === ruleKey;

  useEffect(() => { setForm(toForm(task.recurrence, task.due_date)); }, [task.id, JSON.stringify(task.recurrence)]);

  useEffect(() => {
    if (!rule) { setPreview(null); return; }
    let live = true;
    const timer = setTimeout(() => {
      rpc('projects', 'task_repeat_preview', { p_rule: rule, p_from: task.due_date || task.start_date || null })
        .then((result) => { if (live) { setPreview(result); setError(''); } })
        .catch((err) => { if (live) { setPreview(null); setError(err.message); } });
    }, 250);
    return () => { live = false; clearTimeout(timer); };
  }, [ruleKey, task.due_date]);

  const save = () => run(async () => {
    try {
      const result = await rpc('projects', 'task_repeat_set', { p_task: task.id, p_rule: rule });
      await onChanged();
      toast.success(rule ? 'Repeat saved' : 'Repeat stopped', { detail: rule ? result.repeat_label : 'No more copies will be made.' });
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <section className={s.section}>
      <h3>Repeat{task.occurrence > 1 ? <span className="muted small"> · number {task.occurrence} in the series</span> : null}</h3>
      <fieldset disabled={!editable || busy} style={{ border: 0, padding: 0, margin: 0 }}>
        <RepeatFields form={form} onChange={setForm} />
      </fieldset>
      {rule && preview && (
        <p className="muted small" style={{ margin: 0 }} aria-live="polite">
          {preview.label}. The next task is made when this one is done{preview.next_dates.length ? `, due ${preview.next_dates.map(short).join(', then ')}` : ', but the repeat ends here'}.
          {!task.due_date && ' This task has no due date, so the first repeat counts from the day it is done.'}
        </p>
      )}
      {error && <p className="error" role="alert" style={{ margin: 0 }}>{error}</p>}
      {editable && !saved && (
        <div><button type="button" onClick={save} disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : rule ? 'Save repeat' : 'Stop repeating'}</button></div>
      )}
    </section>
  );
}

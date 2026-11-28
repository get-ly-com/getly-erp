// Project forecast (migration 1585): where the project is heading at the pace of the last 28 days.
// Plain arithmetic on logged time and finished tasks; rules only, no AI. Hides itself when the
// function is missing (migration not applied) or there is nothing to say yet.
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { formatDate, money } from '@/lib/api';
import s from '@/styles/projects.module.css';

type Forecast = {
  open: boolean;
  window_days: number;
  enough_data: boolean;
  end_date: string | null;
  days_to_end: number | null;
  hours: { logged: number; budget: number | null; per_week: number; runs_out_on: string | null; at_end_date: number | null };
  money: { spent: number; budget: number | null; per_week: number; runs_out_on: string | null; at_end_date: number | null };
  tasks: { open: number; done_recently: number; per_week: number; finish_on: string | null };
  warnings: string[];
};

const num = (value: unknown) => Number(value || 0);

export default function ProjectForecast({ projectId, refreshKey }: { projectId: string; refreshKey?: string }) {
  const [data, setData] = useState<Forecast | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Forecast>('projects', 'forecast', { p_project: projectId })
      .then((result) => { if (live) setData(result); })
      .catch(() => { if (live) setData(null); });
    return () => { live = false; };
  }, [projectId, refreshKey]);

  if (!data || !data.open || !data.enough_data) return null;

  const { hours, tasks } = data;
  const cash = data.money;
  const lines: string[] = [];
  if (num(hours.per_week) > 0) {
    let line = `${num(hours.per_week)} hours a week`;
    if (hours.budget && hours.runs_out_on) line += `, so the ${num(hours.budget)} hour budget runs out on ${formatDate(hours.runs_out_on)}`;
    else if (hours.budget && num(hours.logged) >= num(hours.budget)) line += `, and the ${num(hours.budget)} hour budget is already used`;
    if (hours.at_end_date !== null && data.end_date) line += `. About ${num(hours.at_end_date)} hours by the end date`;
    lines.push(line);
  }
  if (num(cash.per_week) > 0) {
    let line = `${money(cash.per_week)} of time a week`;
    if (cash.budget && cash.runs_out_on) line += `, so the ${money(cash.budget)} budget runs out on ${formatDate(cash.runs_out_on)}`;
    else if (cash.budget && num(cash.spent) >= num(cash.budget)) line += `, and the ${money(cash.budget)} budget is already used`;
    if (cash.at_end_date !== null && data.end_date) line += `. About ${money(cash.at_end_date)} by the end date`;
    lines.push(line);
  }
  if (num(tasks.open) > 0 && num(tasks.per_week) > 0 && tasks.finish_on) {
    lines.push(`${num(tasks.per_week)} tasks finished a week, so the ${tasks.open} open task${tasks.open === 1 ? '' : 's'} should be done by ${formatDate(tasks.finish_on)}`);
  }
  if (!lines.length && !data.warnings.length) return null;

  return (
    <section className="card" aria-labelledby="project-forecast-title">
      <h2 id="project-forecast-title" style={{ fontSize: 'var(--text-md)', margin: '0 0 4px' }}>Where this is heading</h2>
      <p className={s.tileNote} style={{ margin: '0 0 8px' }}>Based on the pace of the last {data.window_days} day{data.window_days === 1 ? '' : 's'}.</p>
      {data.warnings.length > 0 && (
        <div className={s.callout} role="status" style={{ marginBottom: 8 }}>
          <span>{data.warnings.join('. ')}.</span>
        </div>
      )}
      {lines.length > 0 && (
        <ul style={{ margin: 0, paddingLeft: 18, display: 'grid', gap: 4 }}>
          {lines.map((line) => <li key={line}>{line}.</li>)}
        </ul>
      )}
    </section>
  );
}

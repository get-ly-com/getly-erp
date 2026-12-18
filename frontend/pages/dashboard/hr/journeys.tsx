import Link from 'next/link';
import { ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Pill, Stat, day, todayIso } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// Journeys: every onboarding or leaving step that is yours, across people, in one place. HR can make a checklist
// start by itself when someone joins or gets a last day. Server side: hr.my_journeys, hr.journey_auto_set (7003).
export default function Journeys() {
  return <AppShell><JourneysApp /></AppShell>;
}

type Step = { id: string; title: string; due_date: string | null; who: 'hr' | 'manager' | 'employee'; as: 'you' | 'manager' | 'hr'; done: boolean };
type Journey = { employee_id: string; name: string; job_title: string; is_me: boolean; kind: 'onboarding' | 'offboarding'; date: string | null; done: number; total: number; steps: Step[] };
type Template = { id: string; name: string; kind: 'onboarding' | 'offboarding'; steps: number; auto_start: boolean };
type Data = { is_hr: boolean; journeys: Journey[]; templates: Template[] };

const KIND = { onboarding: 'Joining', offboarding: 'Leaving' };
const AS = { you: 'Yours', manager: 'As their manager', hr: 'HR' };

function Page({ children }: { children: ReactNode }) {
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div><h1>Journeys</h1><p className="muted">Steps for people joining and leaving that are yours to do, whether you are the person, their manager or HR.</p></div>
      </div>
      {children}
    </div>
  );
}

function JourneysApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('hr', 'my_journeys')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const tick = (s: Step) => run(async () => {
    try { await rpc('hr', 'set_task_done', { p_task: s.id, p_done: !s.done }); load(); }
    catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
  });
  const auto = (t: Template) => run(async () => {
    try { await rpc('hr', 'journey_auto_set', { p_template: t.id, p_on: !t.auto_start }); toast.success(t.auto_start ? 'Auto-start off' : 'Auto-start on'); load(); }
    catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
  });

  if (!data) return <Page>{error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={3} /><SkeletonTable rows={6} /></>}</Page>;

  const today = todayIso();
  const open = data.journeys.flatMap((j) => j.steps.filter((s) => !s.done));
  const overdue = open.filter((s) => s.due_date && s.due_date < today).length;
  const week = open.filter((s) => s.due_date && s.due_date >= today && s.due_date <= new Date(Date.now() + 7 * 864e5).toISOString().slice(0, 10)).length;

  return (
    <Page>
      <div className="stats">
        <Stat label="Steps for you" value={open.length} tone={open.length ? undefined : 'good'} note={open.length ? undefined : 'Nothing to do'} />
        <Stat label="Overdue" value={overdue} tone={overdue ? 'bad' : 'good'} />
        <Stat label="Due this week" value={week} tone={week ? 'warn' : undefined} />
      </div>

      {data.journeys.length === 0 ? (
        <div className="card"><EmptyState icon="check" title="No steps waiting for you" line="When someone joins or leaves and a step is yours, it shows up here." /></div>
      ) : data.journeys.map((j) => (
        <div className="card" key={`${j.employee_id}-${j.kind}`}>
          <div className="page-head" style={{ marginBottom: 8 }}>
            <div>
              <h3 style={{ margin: 0 }}>{j.is_me ? 'You' : <Link href={`/dashboard/hr/employee/${j.employee_id}`}>{j.name}</Link>} · {KIND[j.kind]}</h3>
              <div className="muted small">{j.job_title}{j.date ? `${j.job_title ? ' · ' : ''}${j.kind === 'onboarding' ? 'Starts' : 'Last day'} ${day(j.date)}` : ''}</div>
            </div>
            <Pill tone={j.done === j.total ? 'good' : 'warn'}>{j.done} of {j.total} done</Pill>
          </div>
          <ul className={g.list}>
            {j.steps.map((s) => {
              const late = !s.done && s.due_date && s.due_date < today;
              return (
                <li key={s.id}>
                  <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
                    <input type="checkbox" checked={s.done} disabled={busy || !canEdit} onChange={() => tick(s)} />
                    <span style={s.done ? { textDecoration: 'line-through', opacity: 0.6 } : undefined}>
                      {s.title}
                      <span className="muted small"> · {AS[s.as]}{s.due_date ? ` · due ${day(s.due_date)}` : ''}</span>
                      {late && <> <Pill tone="bad">Overdue</Pill></>}
                    </span>
                  </label>
                </li>
              );
            })}
          </ul>
        </div>
      ))}

      {data.is_hr && data.templates.length > 0 && (
        <div className="card">
          <h3>Start automatically</h3>
          <p className="muted small">Turn on one checklist for joiners and one for leavers. It starts by itself when someone is added with a start date, or when their last day is set. Edit the steps in <Link href="/dashboard/hr/settings#hr-checklists">HR settings</Link>.</p>
          <table>
            <thead><tr><th>Checklist</th><th>For</th><th className="num">Steps</th><th>Auto-start</th></tr></thead>
            <tbody>
              {data.templates.map((t) => (
                <tr key={t.id}>
                  <td>{t.name}</td>
                  <td>{KIND[t.kind]}</td>
                  <td className="num">{t.steps}</td>
                  <td><label className="small"><input type="checkbox" checked={t.auto_start} disabled={busy || !canEdit || t.steps === 0} onChange={() => auto(t)} /> {t.auto_start ? 'On' : t.steps === 0 ? 'Add steps first' : 'Off'}</label></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </Page>
  );
}

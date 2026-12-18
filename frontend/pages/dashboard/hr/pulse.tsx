import Link from 'next/link';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Pill, Stat, day } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// Pulse: short recurring surveys, seen from the staff and line-manager side.
// HR builds and repeats the surveys on Staff surveys. Here staff see what is open for them,
// and a manager sees their own team's scores per round and logs what they will do about them.
// Team scores only show when 5 or more of the team answered. Server side: migration 7050.
export default function Pulse() {
  return <AppShell><PulseApp /></AppShell>;
}

type State = 'draft' | 'scheduled' | 'open' | 'closed';
type Enps = { hidden: boolean; answers: number; score?: number };
type ForMe = { id: string; title: string; closes_on: string; state: State; questions: number; responded: boolean };
type Overview = { for_me: ForMe[]; can: { manage: boolean } };
type Round = {
  id: string; title: string; round: number; opens_on: string; closes_on: string; state: State; hidden: boolean;
  responses?: number; favourable?: number | null; enps?: Enps | null; questions?: { id: string; body: string; average: number | null }[];
};
type Action = { id: string; body: string; due_on: string | null; status: 'open' | 'done'; survey_id: string | null; survey: string | null; created_at: string; done_at: string | null };
type Team = {
  k: number; is_hr: boolean; manager: { id: string; name: string } | null; team_size: number;
  rounds: Round[]; actions: Action[]; managers: { id: string; name: string; reports: number }[];
};

const errText = (e: unknown) => (e instanceof Error ? e.message : 'Something went wrong');
const signed = (n: number) => (n > 0 ? `+${n}` : `${n}`);
const favTone = (v: number) => (v >= 70 ? 'good' : v >= 50 ? 'warn' : 'bad');

function Page({ actions, children }: { actions?: ReactNode; children: ReactNode }) {
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div><h1>Pulse</h1><p className="muted">Short, regular check-ins on how work feels. Answers are anonymous, and team scores only show when 5 or more people answered.</p></div>
        {actions && <div className={g.actions}>{actions}</div>}
      </div>
      {children}
    </div>
  );
}

function PulseApp() {
  const [me, setMe] = useState<Overview | null>(null);
  const [team, setTeam] = useState<Team | null>(null);
  const [error, setError] = useState('');
  const [manager, setManager] = useState('');
  const [adding, setAdding] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [o, t] = await Promise.all([
        rpc<Overview>('hr', 'survey_overview', {}),
        rpc<Team>('hr', 'pulse_team', { p_manager: manager || null })
      ]);
      setMe(o); setTeam(t); setError('');
    } catch (e: unknown) { setError(errText(e)); }
  }, [manager]);
  useEffect(() => { load(); }, [load]);
  // HR who manage nobody themselves: open on the first manager instead of an empty page
  useEffect(() => {
    if (!manager && team?.is_hr && team.managers.length > 0 && !team.managers.some((m) => m.id === team.manager?.id)) setManager(team.managers[0].id);
  }, [team, manager]);

  const setStatus = (a: Action) => run(async () => {
    try { await rpc('hr', 'pulse_action_set_status', { p_id: a.id, p_status: a.status === 'open' ? 'done' : 'open' }); await load(); }
    catch (e: unknown) { setError(errText(e)); }
  });

  if (!me || !team) return <Page>{error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={3} /><SkeletonTable rows={5} /></>}</Page>;

  const actions = (
    <>
      {team.is_hr && team.managers.length > 0 && (
        <label className="small">Team of{' '}
          <select value={manager || team.manager?.id || ''} onChange={(e) => setManager(e.target.value)}>
            {!team.manager && <option value="">Choose a manager</option>}
            {team.managers.map((m) => <option key={m.id} value={m.id}>{m.name} ({m.reports} can answer)</option>)}
          </select>
        </label>
      )}
      {me.can.manage && <Link href="/dashboard/hr/surveys" className="button">Set up surveys</Link>}
    </>
  );

  const isManager = team.team_size > 0;
  const latest = team.rounds.find((r) => !r.hidden);
  const openActions = team.actions.filter((a) => a.status === 'open').length;

  return (
    <Page actions={actions}>
      {error && <ErrorNotice message={error} onRetry={load} />}
      <MyPulse rows={me.for_me} />

      {isManager ? (
        <>
          <h2>{team.manager && team.manager.name ? `Team of ${team.manager.name}` : 'My team'}</h2>
          <div className="stats">
            <Stat label="People" value={team.team_size} note={team.team_size < team.k ? `Scores need a team of ${team.k} or more` : undefined} tone={team.team_size < team.k ? 'warn' : undefined} />
            <Stat label="Latest favourable" value={latest?.favourable != null ? `${latest.favourable}%` : '-'}
              tone={latest?.favourable != null ? favTone(latest.favourable) : undefined} note={latest ? `${latest.title}, round ${latest.round}` : 'No round to show yet'} />
            <Stat label="Latest eNPS" value={latest?.enps && !latest.enps.hidden && latest.enps.score != null ? signed(latest.enps.score) : '-'} />
            <Stat label="Open actions" value={openActions} tone={openActions ? 'warn' : undefined} />
          </div>
          <Rounds rounds={team.rounds} k={team.k} />
          <div className="card">
            <div className={g.actions} style={{ justifyContent: 'space-between' }}>
              <h3>What we are doing about it</h3>
              <button className="primary" onClick={() => setAdding(true)}>Log an action</button>
            </div>
            {team.actions.length === 0
              ? <EmptyState compact icon="check" title="No actions yet" line="After a round, write down one or two things you will change, and tick them off when done." />
              : (
                <table>
                  <thead><tr><th>Action</th><th>From</th><th>Due</th><th>Status</th><th /></tr></thead>
                  <tbody>{team.actions.map((a) => (
                    <tr key={a.id}>
                      <td className="wrap">{a.body}</td>
                      <td className="small">{a.survey || <span className="muted">-</span>}</td>
                      <td className="small">{day(a.due_on)}</td>
                      <td>{a.status === 'done' ? <Pill tone="good">Done {day(a.done_at)}</Pill> : <Pill tone="info">Open</Pill>}</td>
                      <td><button disabled={busy} onClick={() => setStatus(a)}>{a.status === 'open' ? 'Mark done' : 'Reopen'}</button></td>
                    </tr>
                  ))}</tbody>
                </table>
              )}
          </div>
        </>
      ) : (
        <div className="card">
          <EmptyState icon="users" title="No team to show" line={team.is_hr ? 'Pick a manager above to see their team’s pulse.' : 'Team scores show here for people with direct reports.'} />
        </div>
      )}

      {adding && <ActionForm rounds={team.rounds} managerId={manager || null} onClose={() => setAdding(false)} onSaved={() => { setAdding(false); load(); }} />}
    </Page>
  );
}

function MyPulse({ rows }: { rows: ForMe[] }) {
  const open = rows.filter((r) => r.state === 'open');
  return (
    <div className="card">
      <h3>My pulse</h3>
      {open.length === 0
        ? <p className="muted">Nothing to answer right now. We’ll let you know when the next one opens.</p>
        : (
          <ul className={g.list}>{open.map((r) => (
            <li key={r.id}>
              <strong>{r.title}</strong> <span className="muted small">{r.questions} questions, closes {day(r.closes_on)}</span>{' '}
              {r.responded ? <Pill tone="good">Answered, thank you</Pill> : <Link href={`/dashboard/hr/surveys?take=${r.id}`}>Answer now</Link>}
            </li>
          ))}</ul>
        )}
      <p className="muted small">Your answers are never shown with your name, and your manager only sees totals from 5 or more people.</p>
    </div>
  );
}

function Rounds({ rounds, k }: { rounds: Round[]; k: number }) {
  if (rounds.length === 0) return <div className="card"><EmptyState compact icon="chart" title="No rounds yet" line="Scores show here after HR opens a survey." /></div>;
  const questions = rounds.find((r) => !r.hidden && r.questions?.length)?.questions ?? [];
  return (
    <div className="card table-wrap">
      <h3>Scores over time</h3>
      <table>
        <thead><tr><th>Round</th><th>Answers</th><th>Favourable</th><th>eNPS</th>{questions.map((q) => <th key={q.id} className="wrap small">{q.body}</th>)}</tr></thead>
        <tbody>{rounds.map((r) => (
          <tr key={r.id}>
            <td><strong>{r.title}</strong> <span className="muted small">#{r.round}</span><div className="muted small">{day(r.opens_on)}{r.state === 'open' ? ' · open now' : ''}</div></td>
            {r.hidden
              ? <td colSpan={3 + questions.length} className="muted small">Fewer than {k} of the team answered, so scores are hidden.</td>
              : <>
                  <td>{r.responses}</td>
                  <td>{r.favourable != null ? <Pill tone={favTone(r.favourable)}>{r.favourable}%</Pill> : '-'}</td>
                  <td>{r.enps && !r.enps.hidden && r.enps.score != null ? signed(r.enps.score) : '-'}</td>
                  {questions.map((q) => {
                    const v = r.questions?.find((x) => x.id === q.id)?.average;
                    return <td key={q.id}>{v != null ? Number(v).toFixed(1) : '-'}</td>;
                  })}
                </>}
          </tr>
        ))}</tbody>
      </table>
      <p className="muted small">Favourable is the share of 4s and 5s on the 1 to 5 questions. Question columns are averages out of 5.</p>
    </div>
  );
}

function ActionForm({ rounds, managerId, onClose, onSaved }: { rounds: Round[]; managerId: string | null; onClose: () => void; onSaved: () => void }) {
  const [body, setBody] = useState('');
  const [survey, setSurvey] = useState(rounds.find((r) => !r.hidden)?.id ?? '');
  const [due, setDue] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('hr', 'pulse_action_save', { p_data: { body, survey_id: survey || null, due_on: due || null, manager_id: managerId } });
        onSaved();
      } catch (err: unknown) { setError(errText(err)); }
    });
  };

  return (
    <Modal title="Log an action" onClose={onClose}>
      <form className="form" onSubmit={save}>
        {error && <ErrorNotice message={error} />}
        <label>What will you do?<textarea required maxLength={1000} rows={3} value={body} onChange={(e) => setBody(e.target.value)} placeholder="For example: move the weekly meeting so the late shift can join" /></label>
        <label>From round
          <select value={survey} onChange={(e) => setSurvey(e.target.value)}>
            <option value="">Not linked to a round</option>
            {rounds.map((r) => <option key={r.id} value={r.id}>{r.title} #{r.round} ({day(r.opens_on)})</option>)}
          </select>
        </label>
        <label>Due by<input type="date" value={due} onChange={(e) => setDue(e.target.value)} /></label>
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy || !body.trim()}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

import Link from 'next/link';
import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { compactMoney, count, plural } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';
import w from '@/styles/workforce-ai.module.css';

// The AI workforce: specialised agents that read your own data and only ever suggest.
// Anything that changes a record waits for a person, here or in Brain.
export default function WorkforceAi() {
  return <AppShell><WorkforceAiApp /></AppShell>;
}

type Stats = { made: number; open: number; accepted: number; dismissed: number; accepted_rate: number | null; value_raised: number | null; value_accepted: number | null; runs: number };
type LastRun = { id: string; at: string; status: string; message: string | null; made: number; sent_to_brain: number; duplicates: number; capped: number; ms: number | null; inputs: Record<string, any> | null; errors: any[] };
type Agent = {
  code: string; name: string; responsibility: string; data_scope: string[]; tools: string[]; approval_rule: string; cadence: string;
  mode: 'off' | 'suggest'; paused: boolean; max_per_run: number; last_run: LastRun | null; stats: Stats;
};
type Output = {
  id: string; agent: string; kind: 'proposal' | 'draft' | 'reminder'; title: string; body: string | null;
  evidence: { fact: string; number?: number | null; source?: string }[]; value: number | null; currency: string | null;
  link: string | null; brain_proposal_id: string | null; step: string | null; created_at: string;
};
type Overview = {
  role: string; money_visible: boolean; currency: string; scheduled: boolean; is_demo: boolean;
  agents: Agent[]; outputs: Output[]; runs: any[];
  brief: { date: string; headline: string; points: { area: string; text: string }[]; at: string } | null;
};

const KIND: Record<Output['kind'], string> = { proposal: 'Suggestion', draft: 'Draft', reminder: 'Reminder' };
const STEP: Record<string, string> = { enroll_in_sequence: 'Approve to add them to the sequence', assign_ticket: 'Approve to assign the ticket' };

function WorkforceAiApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [filter, setFilter] = useState('all');
  const [running, setRunning] = useState<string | null>(null);
  const { busy, run: once } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Overview>('core', 'ai_workforce_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const manager = data?.role === 'owner' || data?.role === 'admin';
  const names = useMemo(() => Object.fromEntries((data?.agents || []).map((a) => [a.code, a.name])), [data]);
  const outputs = (data?.outputs || []).filter((o) => filter === 'all' || o.agent === filter);

  const runOne = (code: string) => once(async () => {
    setRunning(code);
    try {
      const r: any = await rpc('core', 'ai_run_agent', { p_agent: code });
      if (r.status === 'failed') toast.error(r.message || 'The agent stopped with a problem');
      else toast.success(r.message || 'Done');
      await load();
    } catch (err: any) {
      toast.error(err.message);
    } finally {
      setRunning(null);
    }
  });

  const runAll = () => once(async () => {
    setRunning('all');
    try {
      const r: any = await rpc('core', 'ai_run_workforce', { p_due_only: false, p_trigger: 'manual' });
      const made = (r.runs || []).reduce((n: number, x: any) => n + (x.made || 0), 0);
      toast.success(r.status === 'skipped' ? r.message : made ? `The team found ${plural(made, 'new thing')}` : 'The team ran. Nothing new to raise.');
      await load();
    } catch (err: any) {
      toast.error(err.message);
    } finally {
      setRunning(null);
    }
  });

  const decide = (o: Output, accept: boolean) => once(async () => {
    try {
      const r: any = await rpc('core', 'ai_decide_output', { p_output: o.id, p_accept: accept, p_note: null });
      toast.success(accept ? (r.result?.message || 'Done') : 'Dismissed');
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const setAgent = (a: Agent, patch: Partial<Pick<Agent, 'mode' | 'paused'>>) => once(async () => {
    try {
      await rpc('core', 'ai_save_agent_setting', { p_agent: a.code, p_mode: patch.mode ?? a.mode, p_paused: patch.paused ?? a.paused, p_max: a.max_per_run });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const toggleSchedule = () => once(async () => {
    try {
      const r: any = await rpc('core', 'ai_set_schedule', { p_on: !data?.scheduled });
      toast.success(r.scheduled ? 'The team will run every morning' : 'Daily runs are off');
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const copy = async (text: string) => {
    try {
      await navigator.clipboard.writeText(text);
      toast.success('Copied. Paste it into the ticket to send it yourself.');
    } catch {
      toast.error('Couldn’t copy. Select the text and copy it.');
    }
  };

  if (error) {
    return <div className="stack"><div className="page-head"><h1>AI team</h1></div><ErrorNotice title="The AI team couldn’t load" message={error} onRetry={() => { setError(''); load(); }} /></div>;
  }
  if (!data) {
    return <div className="stack" role="status" aria-label="Loading the AI team"><div className="page-head"><h1>AI team</h1></div><SkeletonStats count={4} /><SkeletonText lines={3} /><SkeletonStats count={3} /><SkeletonText lines={6} /></div>;
  }

  const open = data.outputs.length;
  const totals = data.agents.reduce((t, a) => ({
    accepted: t.accepted + (a.stats?.accepted || 0), decided: t.decided + (a.stats?.accepted || 0) + (a.stats?.dismissed || 0),
    value: t.value + Number(a.stats?.value_accepted || 0)
  }), { accepted: 0, decided: 0, value: 0 });

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>AI team</h1>
          <p className="muted">Seven agents read your own numbers and suggest what to do. They never send, pay or order anything. You decide.</p>
        </div>
        {manager && (
          <div className={w.actions}>
            <button type="button" className="ghost" onClick={toggleSchedule} disabled={busy}>
              <Icon name="clock" size={14} />{data.scheduled ? 'Daily runs on' : 'Run every morning'}
            </button>
            <button type="button" className="primary" onClick={runAll} disabled={busy}>
              <Icon name="sparkle" size={14} />{running === 'all' ? 'Running…' : 'Run the team now'}
            </button>
          </div>
        )}
      </div>

      <div className="stats">
        <div className="card"><span className="muted">Waiting for you</span><strong>{count(open)}</strong></div>
        <div className="card"><span className="muted">Accepted, last 30 days</span><strong>{count(totals.accepted)}</strong></div>
        <div className="card"><span className="muted">Accept rate</span><strong>{totals.decided ? `${Math.round((100 * totals.accepted) / totals.decided)}%` : '–'}</strong></div>
        {data.money_visible && <div className="card"><span className="muted">Value accepted</span><strong>{compactMoney(totals.value, data.currency)}</strong></div>}
      </div>

      {data.money_visible && (
        <section className={`card ${w.brief}`}>
          <span className="muted">CEO brief{data.brief ? ` · ${formatDate(data.brief.date)}` : ''}</span>
          {data.brief ? (
            <>
              <p className={w.headline}>{data.brief.headline}</p>
              <ul className={w.points}>
                {data.brief.points.map((p, i) => <li key={i}><strong>{p.area}</strong>{p.text}</li>)}
              </ul>
            </>
          ) : <p className={w.duty}>No brief yet. Run the team and the CEO agent writes one from what the others found.</p>}
        </section>
      )}

      <section className="stack">
        <div className={w.itemHead}>
          <h2>Waiting for a decision</h2>
          <div className="tabs" role="tablist" aria-label="Filter by agent">
            <button type="button" role="tab" aria-selected={filter === 'all'} className={filter === 'all' ? 'active' : ''} onClick={() => setFilter('all')}>All {count(open)}</button>
            {data.agents.filter((a) => a.code !== 'ceo' && data.outputs.some((o) => o.agent === a.code)).map((a) => (
              <button key={a.code} type="button" role="tab" aria-selected={filter === a.code} className={filter === a.code ? 'active' : ''} onClick={() => setFilter(a.code)}>
                {a.name.replace(' agent', '')} {count(data.outputs.filter((o) => o.agent === a.code).length)}
              </button>
            ))}
          </div>
        </div>
        <p className="muted" aria-live="polite">{outputs.length === 1 ? '1 item waiting' : `${outputs.length} items waiting`}{filter !== 'all' ? ` from ${names[filter] || 'this agent'}` : ''}</p>
        {outputs.length === 0 ? (
          <EmptyState icon="check" tone="done" title="Nothing waiting" line="When an agent spots something, it shows up here with the numbers behind it." compact />
        ) : (
          <div className={w.items}>
            {outputs.map((o) => (
              <article key={o.id} className={w.item}>
                <div className={w.itemHead}>
                  <strong>{o.title}</strong>
                  <span className="muted">
                    <span className="badge">{KIND[o.kind]}</span> {names[o.agent]}{o.value != null && Number(o.value) !== 0 ? ` · ${compactMoney(o.value, o.currency || data.currency)}` : ''}
                  </span>
                </div>
                {o.body && <p className={w.body}>{o.body}</p>}
                {!!o.evidence?.length && (
                  <ul className={w.evidence}>
                    {o.evidence.map((e, i) => <li key={i}>{e.fact}{e.number != null ? `: ${count(e.number)}` : ''}{e.source ? ` (${e.source})` : ''}</li>)}
                  </ul>
                )}
                <div className={w.actions}>
                  {o.link && <Link href={o.link} className="button small ghost always" aria-label={`Open ${o.title}`}>Open</Link>}
                  {o.kind === 'draft' && o.body && <button type="button" className="small ghost" aria-label={`Copy reply for ${o.title}`} onClick={() => copy(o.body || '')}>Copy reply</button>}
                  {o.brain_proposal_id ? (
                    <Link href="/dashboard/brain" className="button small always">Decide in Brain</Link>
                  ) : manager && (
                    <>
                      <button type="button" className="small" aria-label={`${o.step ? 'Approve' : o.kind === 'draft' ? 'Mark as used' : 'Done'}: ${o.title}`} onClick={() => decide(o, true)} disabled={busy}>{o.step ? 'Approve' : o.kind === 'draft' ? 'Mark as used' : 'Done'}</button>
                      <button type="button" className="small ghost" aria-label={`Dismiss ${o.title}`} onClick={() => decide(o, false)} disabled={busy}>Dismiss</button>
                    </>
                  )}
                </div>
                {o.step && STEP[o.step] && <span className={w.note}>{STEP[o.step]}. Nothing happens until you do.</span>}
              </article>
            ))}
          </div>
        )}
      </section>
      <section className="stack">
        <h2>The agents</h2>
        <div className={w.agents}>
          {data.agents.map((a) => {
            const off = a.mode === 'off' || a.paused;
            return (
              <article key={a.code} className={`card ${w.agent}`}>
                <div className={w.agentHead}>
                  <h3>{a.name}</h3>
                  <span className={`badge ${off ? '' : 'good'}`}>{a.paused ? 'Paused' : a.mode === 'off' ? 'Off' : a.cadence === 'weekly' ? 'Weekly' : 'Daily'}</span>
                </div>
                <p className={w.duty}>{a.responsibility}</p>
                <p className={w.rule}>{a.approval_rule}</p>
                <div className={w.numbers}>
                  <div><b>{count(a.stats?.open)}</b><span>open</span></div>
                  <div><b>{a.stats?.accepted_rate == null ? '–' : `${a.stats.accepted_rate}%`}</b><span>accepted</span></div>
                  <div><b>{data.money_visible && a.stats?.value_raised ? compactMoney(a.stats.value_raised, data.currency) : count(a.stats?.made)}</b><span>{data.money_visible && a.stats?.value_raised ? 'value raised' : 'raised'}</span></div>
                </div>
                <span className={w.last}>
                  {a.last_run
                    ? `Last run ${formatDate(a.last_run.at)}: ${a.last_run.message || a.last_run.status}${a.last_run.duplicates ? `, ${a.last_run.duplicates} already open` : ''}${a.last_run.capped ? `, ${a.last_run.capped} held back by the limit` : ''}${a.last_run.sent_to_brain ? `, ${a.last_run.sent_to_brain} sent to Brain` : ''}`
                    : 'Hasn’t run yet'}
                </span>
                <details className={w.details}>
                  <summary>What it reads and may call</summary>
                  <p>Reads: <code>{a.data_scope.join(', ')}</code></p>
                  <p>Calls: <code>{a.tools.length ? a.tools.join(', ') : 'nothing, reminders only'}</code></p>
                  {a.last_run?.inputs && <p>Last run counted: <code>{Object.entries(a.last_run.inputs).filter(([, v]) => v !== null && typeof v !== 'object').map(([k, v]) => `${k.replace(/_/g, ' ')} ${v}`).join(' · ')}</code></p>}
                  {!!a.last_run?.errors?.length && <p>Problems: <code>{a.last_run.errors.map((e: any) => e.error || e.brain || e.step).join('; ')}</code></p>}
                </details>
                {manager && (
                  <div className={w.actions}>
                    <button type="button" className="small" onClick={() => runOne(a.code)} disabled={busy || off}>{running === a.code ? 'Running…' : 'Run now'}</button>
                    <button type="button" className="small ghost" onClick={() => setAgent(a, { paused: !a.paused })} disabled={busy}>{a.paused ? 'Resume' : 'Pause'}</button>
                    <button type="button" className="small ghost" onClick={() => setAgent(a, { mode: a.mode === 'off' ? 'suggest' : 'off' })} disabled={busy}>{a.mode === 'off' ? 'Turn on' : 'Turn off'}</button>
                  </div>
                )}
              </article>
            );
          })}
        </div>
      </section>

    </div>
  );
}

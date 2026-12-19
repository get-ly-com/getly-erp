import { useCallback, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import k from '@/styles/accounting.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';
import CloseChecklist from '@/components/CloseChecklist';
import SelfClose from '@/components/SelfClose';
import AssetLedgerCard from '@/components/AssetLedgerCard';
import DeferredRevenueRelease from '@/components/DeferredRevenueRelease';
import StockLedgerCard from '@/components/StockLedgerCard';
import MissedRecurringJournals from '@/components/MissedRecurringJournals';
import DepreciationGapsCard from '@/components/DepreciationGapsCard';
import UnpostedDocuments from '@/components/UnpostedDocuments';
import MonthEndCutoff from '@/components/MonthEndCutoff';

export default function ClosePage() {
  return <AppShell><MonthEndClose /></AppShell>;
}

type Task = { id: string; title: string; owner_id: string | null; due_day: number; due_date: string; status: 'open' | 'done' | 'reviewed';
  notes: string | null; done_by: string | null; done_at: string | null; reviewed_by: string | null; reviewed_at: string | null };
type Rec = { code: string; name: string; type: string; ledger_balance: number; prepared_ledger: number | null; supporting_balance: number | null;
  difference: number | null; stale: boolean; notes: string | null; status: 'not_started' | 'prepared' | 'reviewed';
  prepared_by: string | null; reviewed_by: string | null };
type Flux = { code: string; name: string; type: string; section: string; current: number; prior_month: number; prior_year: number;
  change_pm: number; pct_pm: number | null; change_py: number; pct_py: number | null; flagged: boolean; explanation: string | null };
type Member = { user_id: string; role: string; email: string | null };
type Data = {
  month: string; period_end: string; currency: string; lock_date: string | null;
  period: { id: string; status: 'open' | 'closed'; closed_by: string | null; closed_at: string | null } | null;
  settings: { flux_pct: number; flux_abs: number };
  members: Member[]; me: string; tasks: Task[]; recs: Rec[]; flux: Flux[];
  counts: { tasks: number; tasks_reviewed: number; recs: number; recs_reviewed: number; flagged: number; flagged_explained: number };
  progress: number; ready: boolean;
};

const lastMonth = () => {
  const d = new Date(today());
  d.setDate(1);
  d.setMonth(d.getMonth() - 1);
  return d.toISOString().slice(0, 7);
};
const pct = (v: number | null) => (v === null || v === undefined ? 'n/a' : `${(Number(v) * 100).toFixed(1)}%`);

function MonthEndClose() {
  const tenantId = useAccount()?.tenantId;
  const [month, setMonth] = useState(lastMonth());
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'tasks' | 'recs' | 'flux'>('tasks');
  const [support, setSupport] = useState<Record<string, string>>({});
  const [recNotes, setRecNotes] = useState<Record<string, string>>({});
  const [explain, setExplain] = useState<Record<string, string>>({});
  const [newTask, setNewTask] = useState('');
  const [thPct, setThPct] = useState('10');
  const [thAbs, setThAbs] = useState('1000');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Data>('accounting', 'close_overview', { p_month: `${month}-01` });
      setData(d);
      setThPct(String(Number(d.settings.flux_pct) * 100));
      setThAbs(String(d.settings.flux_abs));
      const s: Record<string, string> = {}; const n: Record<string, string> = {}; const e: Record<string, string> = {};
      d.recs.forEach((r) => { s[r.code] = r.supporting_balance === null ? '' : String(r.supporting_balance); n[r.code] = r.notes || ''; });
      d.flux.forEach((f) => { e[f.code] = f.explanation || ''; });
      setSupport(s); setRecNotes(n); setExplain(e);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [month]);

  useEffect(() => { load(); }, [load]);

  const act = (fn: string, params: Record<string, unknown>, message: string) => run(async () => {
    try {
      await rpc('accounting', fn, params);
      toast.success(message);
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonTable rows={8} columns={5} />}</div>;
  }

  const who = (id: string | null) => (id ? data.members.find((m) => m.user_id === id)?.email || 'Team member' : '');
  const period = data.period;
  const closed = period?.status === 'closed';
  const c = data.counts;
  const recsLeft = c.recs - c.recs_reviewed;
  const tasksLeft = c.tasks - c.tasks_reviewed;
  const fluxLeft = c.flagged - c.flagged_explained;
  const stale = data.recs.filter((r) => r.stale).length;

  return (
    <div className="stack">
      <AccountingNav />
      <div className="page-head">
        <div>
          <h1>Month-end close</h1>
          <p className="muted">Checklist, account reconciliations and flux review for the month ending {formatDate(data.period_end)}.
            Ledger locked through {data.lock_date ? formatDate(data.lock_date) : 'no date yet'}. Amounts in {data.currency}.</p>
        </div>
        <div className="actions">
          <label>Month <input type="month" value={month} onChange={(e) => setMonth(e.target.value)} /></label>
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={load} />}

      <CloseExceptions month={month} />
      <SelfClose />
      <AssetLedgerCard />
      <StockLedgerCard />
      <MissedRecurringJournals />
      <DepreciationGapsCard />
      <UnpostedDocuments />
      <CloseChecklist month={month} />
      {tenantId && <DeferredRevenueRelease tenant={tenantId} />}
      <MonthEndCutoff month={month} />

      {period && !closed && (tasksLeft > 0 || recsLeft > 0 || fluxLeft > 0 || stale > 0) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention before you can close</strong>
          <ul>
            {tasksLeft > 0 && <li><b>{tasksLeft}</b> checklist {tasksLeft === 1 ? 'task is' : 'tasks are'} not reviewed yet. <button type="button" className="link" onClick={() => setTab('tasks')}>Show checklist</button></li>}
            {recsLeft > 0 && <li><b>{recsLeft}</b> {recsLeft === 1 ? 'reconciliation is' : 'reconciliations are'} not reviewed yet. <button type="button" className="link" onClick={() => setTab('recs')}>Show reconciliations</button></li>}
            {stale > 0 && <li><b>{stale}</b> prepared {stale === 1 ? 'reconciliation has' : 'reconciliations have'} a changed balance and must be prepared again.</li>}
            {fluxLeft > 0 && <li><b>{fluxLeft}</b> flagged {fluxLeft === 1 ? 'change needs' : 'changes need'} an explanation. <button type="button" className="link" onClick={() => setTab('flux')}>Show flux</button></li>}
          </ul>
        </div>
      )}

      <div className="card stack">
        {!period ? (
          <div>
            <p>This month has no close yet. Starting it creates the standard checklist for your team.</p>
            <button type="button" className="primary" disabled={busy} onClick={() => act('close_start_period', { p_month: `${month}-01` }, 'Close started')}>Start close for this month</button>
          </div>
        ) : (
          <>
            <h2>{closed ? 'Closed' : 'In progress'}: {data.progress}% complete</h2>
            <div role="progressbar" aria-label="Close progress" aria-valuemin={0} aria-valuemax={100} aria-valuenow={data.progress} style={{ background: 'var(--border)', borderRadius: 6, height: 10 }}>
              <div style={{ width: `${data.progress}%`, background: closed ? 'var(--success)' : 'var(--primary)', height: 10, borderRadius: 6 }} />
            </div>
            <p className="muted">
              Tasks reviewed {c.tasks_reviewed} of {c.tasks} · Reconciliations reviewed {c.recs_reviewed} of {c.recs} · Flagged changes explained {c.flagged_explained} of {c.flagged}
            </p>
            {closed ? (
              <p>Closed by {who(period.closed_by)} on {formatDate(period.closed_at)}.{' '}
                <button type="button" className="ghost small" disabled={busy}
                  onClick={async () => (await confirmDialog('Reopen this month? It will need to be reviewed and closed again.')) && act('close_reopen', { p_period: period.id }, 'Period reopened. Move the lock date back on the Lock date page if you need to post.')}>Reopen</button></p>
            ) : (
              <div>
                <button type="button" className="primary" disabled={busy || !data.ready}
                  onClick={async () => (await confirmDialog('Complete the close and lock the ledger through this month?')) && act('close_complete', { p_period: period.id }, 'Month closed and ledger locked')}>Complete close and lock the ledger</button>
                {!data.ready && <span className="muted"> Every task and reconciliation must be reviewed and every flagged change explained first.</span>}
              </div>
            )}
          </>
        )}
      </div>

      <div className="tabs" role="tablist" aria-label="Close sections">
        {([['tasks', `Checklist ${c.tasks_reviewed}/${c.tasks}`], ['recs', `Reconciliations ${c.recs_reviewed}/${c.recs}`], ['flux', `Flux analysis${c.flagged ? ` ${c.flagged_explained}/${c.flagged}` : ''}`]] as const).map(([id, label]) => (
          <button key={id} type="button" role="tab" aria-selected={tab === id} className={tab === id ? 'active' : ''} onClick={() => setTab(id)}>{label}</button>
        ))}
      </div>

      {tab === 'tasks' && period && (
        <div className="card table-wrap" aria-live="polite">
          <h2>Checklist</h2>
          <p className="muted">Whoever marks a task done cannot also review it.</p>
          <table>
            <thead><tr><th>Task</th><th>Owner</th><th>Due</th><th>Status</th><th>Signed off</th><th /></tr></thead>
            <tbody>
              {data.tasks.map((t) => (
                <tr key={t.id}>
                  <td>{t.title}{t.notes && <div className="muted">{t.notes}</div>}</td>
                  <td>
                    <select value={t.owner_id || ''} disabled={busy || closed}
                      onChange={(e) => act('close_assign_task', { p_task: t.id, p_owner: e.target.value || null, p_due_day: t.due_day }, 'Owner updated')}>
                      <option value="">Unassigned</option>
                      {data.members.map((m) => <option key={m.user_id} value={m.user_id}>{m.email || m.user_id}</option>)}
                    </select>
                  </td>
                  <td>{formatDate(t.due_date)}</td>
                  <td>{t.status === 'open' ? 'Open' : t.status === 'done' ? 'Done, awaiting review' : 'Reviewed'}</td>
                  <td className="muted">
                    {t.done_by && <div>Done: {who(t.done_by)}</div>}
                    {t.reviewed_by && <div>Reviewed: {who(t.reviewed_by)}</div>}
                  </td>
                  <td>
                    {!closed && t.status === 'open' && <button type="button" className="small" disabled={busy}
                      onClick={() => act('close_task_action', { p_task: t.id, p_action: 'done', p_notes: null }, 'Marked done')}>Mark done</button>}
                    {!closed && t.status === 'done' && <button type="button" className="small" disabled={busy || t.done_by === data.me}
                      title={t.done_by === data.me ? 'Someone else must review your work' : ''}
                      onClick={() => act('close_task_action', { p_task: t.id, p_action: 'review' }, 'Reviewed')}>Review</button>}
                    {!closed && t.status !== 'open' && <button type="button" className="ghost small" disabled={busy}
                      onClick={() => act('close_task_action', { p_task: t.id, p_action: 'reopen' }, 'Task reopened')}>Reopen</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          {!closed && (
            <div className="actions">
              <input placeholder="Add a task" value={newTask} onChange={(e) => setNewTask(e.target.value)} />
              <button type="button" className="ghost" disabled={busy || !newTask.trim()}
                onClick={() => { act('close_add_task', { p_period: period.id, p_title: newTask, p_due_day: 5, p_owner: null }, 'Task added'); setNewTask(''); }}>Add</button>
            </div>
          )}
        </div>
      )}
      {tab === 'tasks' && !period && <p className="muted">Start the close to see the checklist.</p>}

      {tab === 'recs' && (
        <div className="card table-wrap">
          <h2>Account reconciliations</h2>
          <p className="muted">Enter the balance from your supporting document (bank statement, sub-ledger, schedule). Any difference needs a note.</p>
          <table>
            <thead><tr><th>Account</th><th className="num">Ledger balance</th><th className="num">Supporting balance</th><th className="num">Difference</th><th>Notes</th><th>Status</th><th /></tr></thead>
            <tbody>
              {data.recs.map((r) => {
                const sup = support[r.code] ?? '';
                const diff = sup === '' ? null : Number(r.ledger_balance) - Number(sup);
                return (
                  <tr key={r.code}>
                    <td>{r.code} {r.name}</td>
                    <td className="num">{money(r.ledger_balance)}</td>
                    <td className="num"><input type="number" step="0.01" aria-label={`Supporting balance for ${r.code} ${r.name}`} value={sup} disabled={!period || closed}
                      onChange={(e) => setSupport({ ...support, [r.code]: e.target.value })} /></td>
                    <td className="num">{diff === null ? '' : money(diff)}</td>
                    <td><input aria-label={`Notes for ${r.code} ${r.name}`} value={recNotes[r.code] || ''} disabled={!period || closed}
                      onChange={(e) => setRecNotes({ ...recNotes, [r.code]: e.target.value })} /></td>
                    <td>{r.stale ? 'Balance changed, prepare again' : r.status === 'not_started' ? 'Not started' : r.status === 'prepared' ? `Prepared by ${who(r.prepared_by)}` : `Reviewed by ${who(r.reviewed_by)}`}</td>
                    <td>
                      {period && !closed && <button type="button" className="small" disabled={busy || sup === ''}
                        onClick={() => act('close_save_rec', { p_period: period.id, p_code: r.code, p_supporting: Number(sup), p_notes: recNotes[r.code] || null }, 'Reconciliation prepared')}>Prepare</button>}
                      {period && !closed && r.status === 'prepared' && !r.stale && <button type="button" className="ghost small"
                        disabled={busy || r.prepared_by === data.me} title={r.prepared_by === data.me ? 'Someone else must review your work' : ''}
                        onClick={() => act('close_review_rec', { p_period: period.id, p_code: r.code }, 'Reconciliation reviewed')}>Review</button>}
                    </td>
                  </tr>
                );
              })}
              {data.recs.length === 0 && <tr><td colSpan={7} className="muted">No balance sheet accounts have a balance at this date.</td></tr>}
            </tbody>
          </table>
        </div>
      )}

      {tab === 'flux' && (
        <div className="card table-wrap">
          <h2>Flux analysis</h2>
          <p className="muted">Balance sheet lines compare closing balances; profit and loss lines compare the month's activity.
            A line is flagged when the change is at least {money(data.settings.flux_abs)} and at least {pct(data.settings.flux_pct)}, against last month or the same month last year.</p>
          <div className="actions">
            <label>Flag at % <input type="number" value={thPct} onChange={(e) => setThPct(e.target.value)} style={{ width: 80 }} /></label>
            <label>and amount <input type="number" value={thAbs} onChange={(e) => setThAbs(e.target.value)} style={{ width: 110 }} /></label>
            <button type="button" className="ghost small" disabled={busy}
              onClick={() => act('close_save_settings', { p_flux_pct: Number(thPct) / 100, p_flux_abs: Number(thAbs) }, 'Thresholds saved')}>Save thresholds</button>
          </div>
          <table className={k.collapse}>
            <thead><tr><th>Account</th><th className="num">This month</th><th className={`num ${k.lo}`}>Last month</th><th className="num">Change</th>
              <th className={`num ${k.lo}`}>Same month last year</th><th className={`num ${k.lo}`}>Change</th><th>Explanation</th></tr></thead>
            <tbody>
              {['balance_sheet', 'profit_and_loss'].map((sec) => [
                <tr key={sec}><td colSpan={7}><strong>{sec === 'balance_sheet' ? 'Balance sheet' : 'Profit and loss'}</strong></td></tr>,
                ...data.flux.filter((f) => f.section === sec).map((f) => (
                  <tr key={f.code} style={f.flagged && !f.explanation ? { background: 'var(--warning-bg)' } : undefined}>
                    <td>{f.flagged ? 'Flagged: ' : ''}{f.code} {f.name}</td>
                    <td className="num">{money(f.current)}</td>
                    <td className={`num ${k.lo}`}>{money(f.prior_month)}</td>
                    <td className="num">{money(f.change_pm)} <span className="muted">{pct(f.pct_pm)}</span></td>
                    <td className={`num ${k.lo}`}>{money(f.prior_year)}</td>
                    <td className={`num ${k.lo}`}>{money(f.change_py)} <span className="muted">{pct(f.pct_py)}</span></td>
                    <td>
                      {f.flagged || f.explanation ? (
                        <div className="actions">
                          <input aria-label={`Explanation for ${f.code} ${f.name}`} value={explain[f.code] || ''} disabled={!period || closed} placeholder={f.flagged ? 'Required' : ''}
                            onChange={(e) => setExplain({ ...explain, [f.code]: e.target.value })} />
                          {period && !closed && <button type="button" className="ghost small" disabled={busy || (explain[f.code] || '') === (f.explanation || '')}
                            onClick={() => act('close_explain_flux', { p_period: period.id, p_code: f.code, p_explanation: explain[f.code] || '' }, 'Explanation saved')}>Save</button>}
                        </div>
                      ) : null}
                    </td>
                  </tr>
                ))
              ])}
              {data.flux.length === 0 && <tr><td colSpan={7} className="muted">No activity to compare.</td></tr>}
            </tbody>
          </table>
          {!period && <p className="muted">Start the close to save explanations.</p>}
        </div>
      )}
    </div>
  );
}

type Exception = { key: string; title: string; detail: string; count: number; amount: number | null; link: string | null; severity: 'high' | 'medium' };
type Exceptions = { period_end: string; count: number; items: Exception[]; autopilot_on: boolean };

// Close exceptions (migration 8684): only what still needs a person before this month can close.
function CloseExceptions({ month }: { month: string }) {
  const [v, setV] = useState<Exceptions | null>(null);
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    let live = true;
    const end = new Date(Number(month.slice(0, 4)), Number(month.slice(5, 7)), 0);
    const p = `${end.getFullYear()}-${String(end.getMonth() + 1).padStart(2, '0')}-${String(end.getDate()).padStart(2, '0')}`;
    rpc<Exceptions>('accounting', 'close_exceptions', { p_period_end: p })
      .then((d) => { if (live) { setV(d); setFailed(false); } })
      .catch(() => { if (live) setFailed(true); });
    return () => { live = false; };
  }, [month]);

  if (failed || !v) return null;
  return (
    <section className="card stack" aria-label="What still needs you">
      <span className="muted">What still needs you</span>
      {v.count === 0 ? (
        <p style={{ margin: 0 }}>Nothing needs you for this month. You can close it.</p>
      ) : (
        <>
          <strong style={{ fontSize: 28 }}>{v.count} {v.count === 1 ? 'thing' : 'things'} to fix</strong>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {v.items.map((i) => (
              <li key={i.key} style={{ marginBottom: 6 }}>
                <strong style={{ color: i.severity === 'high' ? 'var(--danger, #b42318)' : undefined }}>{i.title}</strong>
                {' '}({i.count}{i.amount ? `, ${money(Number(i.amount))}` : ''}). {i.detail}
                {i.link && <> <a href={i.link}>Open</a></>}
              </li>
            ))}
          </ul>
        </>
      )}
      {!v.autopilot_on && <p className="muted" style={{ margin: 0 }}>Tip: turn on "Close my books each month" below. The rest then runs by itself.</p>}
    </section>
  );
}

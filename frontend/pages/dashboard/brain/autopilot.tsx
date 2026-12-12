import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { FilterPills, SortTh, useSort } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { Card } from '@/components/PlanningKit';
import Skeleton from '@/components/Skeleton';
import UiStat from '@/components/ui/Stat';
import b from '@/styles/brain.module.css';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';
import { ALL_ACTIONS, LEVEL_INFO, Level, MODULES, Risk, earnedLevel } from '@/lib/autonomy';
import AutonomyLevels from '@/components/AutonomyLevels';

// Earned Autonomy. An agent doesn't get auto-run because someone flips a switch: it earns it.
// Every proposal a person approves untouched builds trust; every edit, skip or rejection costs it.
// When an agent's record is good enough, this page recommends promoting it, with a spend limit
// taken from what people actually approved. A person still approves the promotion. One bad call
// and the page recommends taking autonomy back. The "shadow replay" shows what auto-run would have
// done on past proposals and how often it matched the human decision, so the risk is known up front.

export default function AutopilotPage() {
  return <AppShell><Autopilot /></AppShell>;
}

type AgentKey = 'collections' | 'purchasing' | 'banking' | 'triage' | 'bills' | 'expenses' | 'payroll' | 'credit' | 'stock' | 'chase' | 'renewals' | 'quotes' | 'season' | 'ship' | 'winback' | 'margin' | 'billcheck' | 'prepay' | 'markdown' | 'payready' | 'cashwatch' | 'close' | 'cash';
type Setting = { agent: AgentKey; enabled: boolean; auto_run: boolean; spend_limit: number | null; last_run: string | null };
type Proposal = {
  // Decided proposals carry item_count instead of items (4696); pending ones carry both.
  id: string; agent: AgentKey; title: string; total: number; items?: any[]; item_count?: number; status: string; created_at: string;
  decided_at: string | null; decision_note: string | null; skipped: string[]; auto: boolean;
};
type Data = { role: string; base: string; settings: Setting[]; proposals: Proposal[] };

const NAMES: Record<AgentKey, { name: string; icon: string; canAuto: boolean }> = {
  collections: { name: 'Collections', icon: 'invoice', canAuto: true },
  purchasing: { name: 'Purchasing', icon: 'inventory', canAuto: true },
  banking: { name: 'Bank matching', icon: 'finance', canAuto: true },
  triage: { name: 'Ticket triage', icon: 'chat', canAuto: true },
  bills: { name: 'Supplier bills', icon: 'invoice', canAuto: true },
  expenses: { name: 'Expense claims', icon: 'money', canAuto: false },
  payroll: { name: 'Payroll check', icon: 'hr', canAuto: false },
  credit: { name: 'Customer credit', icon: 'finance', canAuto: false },
  stock: { name: 'Stock balancing', icon: 'inventory', canAuto: true },
  chase: { name: 'Late deliveries', icon: 'inventory', canAuto: false },
  renewals: { name: 'Contract renewals', icon: 'docs', canAuto: false },
  quotes: { name: 'Cold quotes', icon: 'invoice', canAuto: false },
  season: { name: 'Seasonal buying', icon: 'inventory', canAuto: false },
  ship: { name: 'Late deliveries', icon: 'inventory', canAuto: false },
  winback: { name: 'Quiet customers', icon: 'contact', canAuto: false },
  margin: { name: 'Margin leaks', icon: 'money', canAuto: false },
  billcheck: { name: 'Bill check', icon: 'warn', canAuto: false },
  prepay: { name: 'Payments at risk', icon: 'clock', canAuto: false },
  markdown: { name: 'Slow stock', icon: 'inventory', canAuto: false },
  payready: { name: 'Payroll readiness', icon: 'hr', canAuto: false },
  cashwatch: { name: 'Cash shortfall', icon: 'bank', canAuto: false },
  close: { name: 'Month-end close', icon: 'accounting', canAuto: false },
  cash: { name: 'Spare cash', icon: 'money', canAuto: false }
};
const LEVELS = ['Suggests only', 'Trusted: ready for auto-run', 'Autopilot'] as const;
const MIN_DECISIONS = 5;   // decisions needed before an agent can be promoted
const MIN_TRUST = 85;      // trust score needed
const MIN_STREAK = 3;      // clean approvals in a row
const MINUTES_PER_ITEM = 4; // what a person spends preparing one reminder or PO line by hand

type Row = {
  key: AgentKey; s?: Setting; decided: number; clean: number; edited: number; rejected: number;
  trust: number | null; streak: number; level: 0 | 1 | 2; suggestedLimit: number | null;
  shadowMatch: number | null; shadowN: number; handled: number; minutesSaved: number; demote: boolean;
};

function score(key: AgentKey, list: Proposal[], s?: Setting): Row {
  const decided = list.filter((x) => ['approved', 'done', 'rejected', 'failed'].includes(x.status))
    .sort((a, b) => (b.decided_at || b.created_at).localeCompare(a.decided_at || a.created_at));
  const isClean = (x: Proposal) => x.status !== 'rejected' && x.status !== 'failed' && !(x.skipped?.length) && !x.decision_note;
  const clean = decided.filter(isClean).length;
  const rejected = decided.filter((x) => x.status === 'rejected' || x.status === 'failed').length;
  const edited = decided.length - clean - rejected;
  // Recent decisions count more: weight halves every 10 decisions back
  let w = 0, got = 0;
  decided.forEach((x, i) => {
    const wt = Math.pow(0.5, i / 10); w += wt;
    got += wt * (isClean(x) ? 1 : x.status === 'rejected' || x.status === 'failed' ? 0 : 0.5);
  });
  const trust = decided.length ? Math.round((got / w) * 100) : null;
  let streak = 0;
  for (const x of decided) { if (isClean(x)) streak++; else break; }
  const approvedTotals = decided.filter((x) => x.status !== 'rejected' && x.status !== 'failed').map((x) => Number(x.total) || 0).sort((a, b) => a - b);
  // Limit = the 80th-percentile approved run, so auto-run stays inside what people already accept
  const suggestedLimit = approvedTotals.length ? Math.ceil(approvedTotals[Math.floor((approvedTotals.length - 1) * 0.8)]) : null;
  // Shadow replay: auto-run would have approved everything up to the limit. Did people agree?
  const shadow = decided.filter((x) => suggestedLimit === null || (Number(x.total) || 0) <= suggestedLimit);
  const shadowMatch = shadow.length ? Math.round((shadow.filter(isClean).length / shadow.length) * 100) : null;
  const eligible = NAMES[key].canAuto && decided.length >= MIN_DECISIONS && (trust ?? 0) >= MIN_TRUST && streak >= MIN_STREAK;
  const level: 0 | 1 | 2 = s?.auto_run ? 2 : eligible ? 1 : 0;
  const demote = !!s?.auto_run && (streak === 0 && decided.length > 0 || (trust ?? 100) < MIN_TRUST - 10);
  const handled = decided.filter((x) => x.status === 'done' || x.status === 'approved').reduce((t, x) => t + (Number(x.total) || 0), 0);
  const items = decided.filter((x) => x.status !== 'rejected').reduce((t, x) => t + ((x.item_count ?? x.items?.length) || 1), 0);
  return { key, s, decided: decided.length, clean, edited, rejected, trust, streak, level, suggestedLimit, shadowMatch, shadowN: shadow.length, handled, minutesSaved: items * MINUTES_PER_ITEM, demote };
}

function Autopilot() {
  const account = useAccount();
  const manager = account?.role === 'owner' || account?.role === 'admin';
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const busy = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('planning', 'agents_overview')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  const rows = useMemo(() => !data ? [] : (Object.keys(NAMES) as AgentKey[]).map((k) =>
    score(k, data.proposals.filter((x) => x.agent === k), data.settings.find((x) => x.agent === k))), [data]);
  const base = data?.base || 'USD';
  const ladder = useSort(rows, (r, key) => (key === 'agent' ? NAMES[r.key].name : key === 'level' ? r.level : key === 'trust' ? r.trust : r.streak));
  const hours = Math.round(rows.reduce((t, r) => t + r.minutesSaved, 0) / 60);
  const handled = rows.reduce((t, r) => t + r.handled, 0);
  const onAuto = rows.filter((r) => r.level === 2).length;

  const setAuto = (r: Row, on: boolean) => busy.run(async () => {
    if (!r.s) return;
    try {
      await rpc('planning', 'save_agent_settings', { p_agent: r.key, p_enabled: true, p_auto_run: on, p_limit: on ? r.suggestedLimit : r.s.spend_limit });
      toast.success(on ? `${NAMES[r.key].name} is on autopilot` : `${NAMES[r.key].name} is back to suggesting`,
        { detail: on ? `It approves runs up to ${money(r.suggestedLimit || 0, base)} on its own. Anything bigger still waits for you.` : 'Every run waits for your approval again.' });
      load();
    } catch (err: any) { toast.error('Not changed', { detail: err.message }); }
  });

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <nav aria-label="Breadcrumb" className="muted small"><Link href="/dashboard/brain">Brain</Link> · <Link href="/dashboard/brain/agents">Agents</Link></nav>
          <h1>Earned autonomy</h1>
          <p className="muted">Agents earn the right to work on their own, one approved decision at a time. You approve every promotion, and you can take it back in one click.</p>
        </div>
      </div>

      <div className={b.headline} aria-live="polite">
        {!data ? <Skeleton width="55%" height={22} /> : (
          <p className={b.headlineMain}>
            {rows.some((r) => r.demote)
              ? <><strong className="num">{rows.filter((r) => r.demote).length}</strong> on autopilot lost trust: take autonomy back below</>
              : rows.some((r) => r.level === 1)
                ? <><strong className="num">{rows.filter((r) => r.level === 1).length}</strong> {rows.filter((r) => r.level === 1).length === 1 ? 'agent has' : 'agents have'} earned a promotion{manager ? ' waiting for you' : ''}</>
                : <><strong className="num">{onAuto}</strong> {onAuto === 1 ? 'agent is' : 'agents are'} on autopilot. Nothing needs you.</>}
          </p>
        )}
      </div>

      <ErrorNotice title="Agents didn’t load" message={error} onRetry={() => { load(); }} />
      {data && !manager && <div className="notice">Only owners and admins can promote or demote an agent.</div>}
      <p className="sr-only" role="status" aria-live="polite">{busy.busy ? 'Saving' : data ? `${onAuto} agents on autopilot` : ''}</p>

      <div className="stats">
        <Stat label="Agents on autopilot" value={data ? `${onAuto} of ${rows.filter((r) => NAMES[r.key].canAuto).length}` : null} />
        <Stat label="Value handled by agents" value={data ? money(handled, base) : null} />
        <Stat label="Hours of prep saved" value={data ? `${hours.toLocaleString()} h` : null} />
      </div>

      <AutonomyLevels />

      <Card title="Autonomy ladder" aside={`Promotion needs ${MIN_DECISIONS}+ decisions, trust ${MIN_TRUST}+ and ${MIN_STREAK} clean approvals in a row`}>
        {!data ? <div role="status" aria-label="Loading the autonomy ladder"><Skeleton height={120} /></div> : rows.every((r) => r.decided === 0) ? (
          <EmptyState compact icon="brain" title="No track record yet" line="Run the agents and decide on their proposals. Each untouched approval builds trust." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><SortTh sortKey="agent" sort={ladder.sort} onSort={ladder.toggle}>Agent</SortTh><SortTh sortKey="level" sort={ladder.sort} onSort={ladder.toggle}>Level</SortTh><SortTh sortKey="trust" sort={ladder.sort} onSort={ladder.toggle} numeric>Trust</SortTh><SortTh sortKey="streak" sort={ladder.sort} onSort={ladder.toggle} numeric className={b.hideSm}>Streak</SortTh><th className={`num ${b.hideSm}`}>Clean / edited / turned down</th><th className={`num ${b.hideSm}`}>Shadow replay</th><th className={`num ${b.hideSm}`}>Safe limit</th><th><span className="sr-only">Action</span></th></tr></thead>
              <tbody>
                {ladder.sorted.map((r) => (
                  <tr key={r.key}>
                    <td><strong><Icon name={NAMES[r.key].icon} size={14} /> {NAMES[r.key].name}</strong></td>
                    <td><span className={`badge ${r.level === 2 ? 'active' : r.level === 1 ? 'approved' : 'inactive'}`}>{NAMES[r.key].canAuto ? LEVELS[r.level] : 'Always asks you'}</span></td>
                    <td className="num">{r.trust === null ? '—' : r.trust}</td>
                    <td className={`num ${b.hideSm}`}>{r.streak}</td>
                    <td className={`num ${b.hideSm}`}>{r.clean} / {r.edited} / {r.rejected}</td>
                    <td className={`num ${b.hideSm}`} title="Share of past proposals within the safe limit that people approved untouched">{r.shadowMatch === null ? '—' : `${r.shadowMatch}% of ${r.shadowN}`}</td>
                    <td className={`num ${b.hideSm}`}>{r.suggestedLimit === null ? '—' : money(r.suggestedLimit, base)}</td>
                    <td>
                      {manager && r.level === 1 && <button className="small" disabled={busy.busy} onClick={() => setAuto(r, true)}>Approve promotion</button>}
                      {manager && r.level === 2 && <button className={`small ${r.demote ? '' : 'ghost'}`} disabled={busy.busy} onClick={() => setAuto(r, false)}>{r.demote ? 'Take back autonomy' : 'Demote'}</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      {rows.some((r) => r.demote) && (
        <div className="error" role="alert">
          <strong>Trust dropped.</strong> {rows.filter((r) => r.demote).map((r) => NAMES[r.key].name).join(', ')} is on autopilot but its latest decisions were edited or turned down. Taking autonomy back is recommended.
        </div>
      )}

      {data && <Learning manager={manager} />}

      {data && <ModuleMap rows={rows} />}

      <Card title="How trust works">
        <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
          <li>Approved untouched = full credit. Approved with items skipped or a note = half credit. Turned down or failed = none.</li>
          <li>Recent decisions count more: a decision's weight halves every 10 decisions back, so old mistakes fade and new ones show quickly.</li>
          <li>The safe limit is the 80th-percentile run people already approved, so autopilot stays inside what you accept today.</li>
          <li>Shadow replay re-runs your history as if autopilot had been on, and shows how often it would have matched you.</li>
          <li>Close and spare cash never run on their own. They move books and money, so a person always decides.</li>
        </ul>
      </Card>
    </div>
  );
}

function Stat({ label, value }: { label: string; value: string | null }) {
  return <UiStat label={label} value={value === null ? <Skeleton width="50%" height={22} /> : value} />;
}

const RISK_BADGE: Record<Risk, string> = { low: 'active', medium: 'approved', high: 'pending', critical: 'rejected' };

function ModuleMap({ rows }: { rows: Row[] }) {
  const [mod, setMod] = useState('all');
  const [risk, setRisk] = useState<'all' | Risk>('all');
  const list = MODULES.filter((m) => mod === 'all' || m.key === mod)
    .map((m) => ({ ...m, actions: m.actions.filter((x) => risk === 'all' || x.risk === risk) }))
    .filter((m) => m.actions.length);
  const count = (r: Risk) => ALL_ACTIONS.filter((x) => x.risk === r).length;
  const full = ALL_ACTIONS.filter((x) => x.ceiling === 5).length;
  return (
    <>
      <Card title="The ladder" aside="Every level is earned, and every step up needs your approval">
        <div className="stats">
          {([0, 1, 2, 3, 4, 5] as Level[]).map((l) => (
            <div key={l} className="card">
              <strong className="small">{LEVEL_INFO[l].name}</strong>
              <div className="muted small">{LEVEL_INFO[l].line}</div>
              {l >= 2 && <p className="small">Trust {LEVEL_INFO[l].trust}+ · {LEVEL_INFO[l].decisions}+ decisions · {LEVEL_INFO[l].streak} clean in a row</p>}
            </div>
          ))}
        </div>
      </Card>

      <Card title="Autonomy map: every module" aside={`${ALL_ACTIONS.length} actions in ${MODULES.length} modules · ${full} can reach full autopilot · ${count('critical')} always need a person`}>
        <div className="row" style={{ marginBottom: 'var(--s-3)' }}>
          <select aria-label="Module" value={mod} onChange={(e) => setMod(e.target.value)}>
            <option value="all">All modules</option>
            {MODULES.map((m) => <option key={m.key} value={m.key}>{m.name}</option>)}
          </select>
          <FilterPills<'all' | Risk> label="Risk" value={risk} onChange={setRisk} options={[
            { id: 'all' as const, label: 'Any risk', count: ALL_ACTIONS.length },
            ...(['low', 'medium', 'high', 'critical'] as Risk[]).map((r) => ({ id: r, label: `${r[0].toUpperCase() + r.slice(1)} risk`, count: count(r) }))
          ]} />
        </div>
        <p className="sr-only" role="status" aria-live="polite">{list.reduce((t, m) => t + m.actions.length, 0)} actions shown in {list.length} modules</p>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Module</th><th>Action</th><th>Risk</th><th>Highest level allowed</th><th>Earned now</th><th>Guardrail</th></tr></thead>
            <tbody>
              {list.length === 0 && <tr><td colSpan={6}><EmptyState compact icon="brain" title="No actions match" line="Try another module or risk level." /></td></tr>}
              {list.flatMap((m) => m.actions.map((x, i) => {
                const r = x.live ? rows.find((y) => y.key === x.live) : undefined;
                const earned = r ? (r.s?.auto_run ? Math.max(3, earnedLevel(x.ceiling, r.trust, r.decided, r.streak)) : earnedLevel(x.ceiling, r.trust, r.decided, r.streak)) as Level : null;
                return (
                  <tr key={x.id}>
                    <td>{i === 0 ? <Link href={m.path}><strong>{m.name}</strong></Link> : ''}</td>
                    <td>{x.name}</td>
                    <td><span className={`badge ${RISK_BADGE[x.risk]}`}>{x.risk}</span></td>
                    <td className="small">{LEVEL_INFO[x.ceiling].name}</td>
                    <td className="small">{earned !== null ? <strong>{LEVEL_INFO[Math.min(earned, x.ceiling) as Level].name}</strong> : <span className="muted">Not automated yet</span>}</td>
                    <td className="muted small">{x.guard}</td>
                  </tr>
                );
              }))}
            </tbody>
          </table>
        </div>
        <p className="muted small" style={{ margin: '8px 0 0' }}>Risk sets a hard cap no one can override: low up to L5, medium L4, high L3, critical L1. Money out, legal filings, signing, people decisions and access grants always stay with a person.</p>
      </Card>
    </>
  );
}

type Lesson = { id: string; agent: string; kind: 'skip' | 'prefer_vendor' | 'ineffective'; subject_label: string | null; value_label: string | null; hits: number; applied: number; status: 'learning' | 'active' | 'pinned' | 'off'; last_seen: string };
type LearnData = { lessons: Lesson[]; reasons: Record<string, number>; outcomes: { agent: string; worked: number; measured: number; avg_days: number | null }[]; weekly: { week: string; worked: number; measured: number }[] };
const REASONS: Record<string, string> = { wrong_timing: 'Wrong timing', wrong_amount: 'Wrong amount', wrong_items: 'Wrong customers or items', not_needed: 'Not needed', other: 'Something else' };
const lessonText = (l: Lesson) => {
  if (l.kind === 'skip') {
    if (l.agent === 'cashwatch') return `${l.subject_label || 'This'}: you skipped it ${l.hits} times, so it isn’t suggested again`;
    if (l.agent === 'payready') return `Don’t flag ${l.subject_label || 'this'} before payroll: you skipped it ${l.hits} times`;
    if (l.agent === 'markdown') return `Don’t mark down ${l.subject_label || 'this item'}: you skipped it ${l.hits} times`;
    if (l.agent === 'prepay') return `Don’t send early reminders to ${l.subject_label || 'this customer'}: you skipped them ${l.hits} times`;
    if (l.agent === 'billcheck') return `Don’t flag ${l.subject_label || 'this supplier'} for this again: you skipped it ${l.hits} times`;
    if (l.agent === 'margin') return `Don’t flag ${l.subject_label || 'this pricing'} as a margin leak: you skipped it ${l.hits} times`;
    if (l.agent === 'winback') return `Don’t flag ${l.subject_label || 'this customer'} as going quiet: you skipped them ${l.hits} times`;
    if (l.agent === 'ship') return `Don’t flag late orders for ${l.subject_label || 'this customer'}: you skipped them ${l.hits} times`;
    if (l.agent === 'season') return `Don’t buy ${l.subject_label || 'this item'} ahead of busy months: you skipped it ${l.hits} times`;
    if (l.agent === 'quotes') return `Don’t chase quotes for ${l.subject_label || 'this customer'}: you skipped them ${l.hits} times`;
    if (l.agent === 'renewals') return `Don’t propose ${l.subject_label || 'this contract'}: you skipped it ${l.hits} times`;
    if (l.agent === 'chase') return `Don’t chase ${l.subject_label || 'this supplier'}: you skipped them ${l.hits} times`;
    if (l.agent === 'stock') return `Don’t move ${l.subject_label || 'this item'}: you skipped it ${l.hits} times`;
    if (l.agent === 'credit') return `Don’t propose invoicing ${l.subject_label || 'this customer'}: you skipped them ${l.hits} times`;
    if (l.agent === 'payroll') return `Don’t propose ${l.subject_label || 'this pay run'}: you skipped it ${l.hits} times`;
    if (l.agent === 'expenses') return `Don’t propose claims from ${l.subject_label || 'this person'}: you skipped them ${l.hits} times`;
    if (l.agent === 'bills') return `Don’t make bills for ${l.subject_label || 'this supplier'} on its own: you skipped them ${l.hits} times`;
    if (l.agent === 'triage') return `Don’t triage tickets from ${l.subject_label || 'this customer'}: you skipped them ${l.hits} times`;
    if (l.agent === 'banking') return `Don’t auto-match ${l.subject_label || 'this bank line'}: you skipped it ${l.hits} times`;
    if (l.agent === 'close') return `Leave out of the close checklist: ${l.subject_label || 'this item'} (you skipped it ${l.hits} times)`;
    return `${l.agent === 'collections' ? 'Don’t chase' : 'Don’t reorder'} ${l.subject_label || 'this'}: you skipped it ${l.hits} times`;
  }
  if (l.kind === 'prefer_vendor') return `Buy ${l.subject_label || 'this item'} from ${l.value_label || 'your chosen supplier'}: you switched to them ${l.hits} times`;
  if (l.agent === 'purchasing') return `Reorders from ${l.subject_label || 'this supplier'} often don’t arrive within 14 days (${l.hits} times). New reorders show a warning`;
  return `Reminders don’t work for ${l.subject_label || 'this customer'} (${l.hits} with no payment). Try a call`;
};
const LESSON_BADGE: Record<Lesson['status'], string> = { learning: 'pending', active: 'active', pinned: 'approved', off: 'inactive' };
const LESSON_STATUS: Record<Lesson['status'], string> = { learning: 'Still learning', active: 'In use', pinned: 'Pinned on', off: 'Switched off' };

function Learning({ manager }: { manager: boolean }) {
  const [d, setD] = useState<LearnData | null>(null);
  const busy = useSubmit();
  const load = useCallback(() => { rpc<LearnData>('planning', 'agent_learning').then(setD).catch(() => setD(null)); }, []);
  useEffect(() => { load(); }, [load]);
  const setStatus = (l: Lesson, status: 'pinned' | 'off' | 'learning') => busy.run(async () => {
    try {
      await rpc('planning', 'set_lesson', { p_lesson: l.id, p_status: status });
      toast.success(status === 'off' ? 'Lesson switched off' : status === 'pinned' ? 'Lesson pinned on' : 'Lesson reset');
      load();
    } catch (err: any) { toast.error('Not changed', { detail: err.message }); }
  });
  if (!d) return null;
  const inUse = d.lessons.filter((l) => l.status === 'active' || l.status === 'pinned');
  const applied = d.lessons.reduce((t, l) => t + l.applied, 0);
  const reasons = Object.entries(d.reasons).sort((a, b) => b[1] - a[1]);
  const maxW = Math.max(1, ...d.weekly.map((w) => w.measured));
  return (
    <Card title="What the agents learned" aside={`${inUse.length.toLocaleString()} lessons in use · applied ${applied.toLocaleString()} times`}>
      <div className="stats" style={{ marginBottom: 'var(--s-3)' }}>
        <div>
          <div className="muted small">Results: did it work?</div>
          {d.outcomes.length === 0 ? <div className="small">Measured each morning, 3 to 14 days after the agent acts: was the invoice paid, the stock back above its reorder level, the close item cleared?</div> :
            d.outcomes.map((o) => (
              <div key={o.agent} className="small">
                <strong>{Math.round((o.worked / Math.max(1, o.measured)) * 100)}%</strong> of {o.agent} actions worked ({o.worked} of {o.measured}){o.avg_days !== null ? `, paid in ${o.avg_days} days on average` : ''}
              </div>
            ))}
          {d.weekly.length > 1 && (
            <div style={{ display: 'flex', alignItems: 'flex-end', gap: 3, height: 40, marginTop: 6 }} aria-label="Share that worked, by week">
              {d.weekly.map((w) => (
                <div key={w.week} title={`Week of ${w.week}: ${w.worked} of ${w.measured} worked`} style={{ flex: 1, height: `${(w.measured / maxW) * 100}%`, background: 'var(--border)', position: 'relative' }}>
                  <div style={{ position: 'absolute', bottom: 0, left: 0, right: 0, height: `${(w.worked / Math.max(1, w.measured)) * 100}%`, background: 'var(--accent)' }} />
                </div>
              ))}
            </div>
          )}
        </div>
        <div>
          <div className="muted small">Why proposals get turned down</div>
          {reasons.length === 0 ? <div className="small">Pick a reason when you turn one down, and it shows here.</div> :
            reasons.map(([k, n]) => <div key={k} className="small">{REASONS[k] || k}: <strong>{n.toLocaleString()}</strong></div>)}
        </div>
      </div>
      {d.lessons.length === 0 ? (
        <EmptyState compact icon="brain" title="Nothing learned yet" line="Skip the same customer, item or close task three times, or switch a supplier twice, and the agent learns it. Each lesson shows here, and you can switch it off." />
      ) : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Lesson</th><th>Agent</th><th>Status</th><th className="num">Used</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {d.lessons.map((l) => (
                <tr key={l.id}>
                  <td className="small">{lessonText(l)}</td>
                  <td className="small">{l.agent}</td>
                  <td><span className={`badge ${LESSON_BADGE[l.status]}`}>{l.kind === 'ineffective' && l.status === 'active' ? 'Suggestion' : LESSON_STATUS[l.status]}</span></td>
                  <td className="num">{l.applied.toLocaleString()}</td>
                  <td>{manager && (
                    <div className="row-actions">
                      {l.status !== 'off' && <button className="small ghost" disabled={busy.busy} onClick={() => setStatus(l, 'off')}>Switch off</button>}
                      {l.status !== 'pinned' && l.kind !== 'ineffective' && <button className="small ghost" disabled={busy.busy} onClick={() => setStatus(l, 'pinned')}>Pin on</button>}
                      {l.status === 'off' && <button className="small ghost" disabled={busy.busy} onClick={() => setStatus(l, 'learning')}>Relearn</button>}
                    </div>
                  )}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <p className="muted small" style={{ margin: '8px 0 0' }}>Lessons only shape what an agent proposes. They never raise its autonomy level or limits; that still takes your approval.</p>
    </Card>
  );
}

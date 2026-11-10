import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { Card } from '@/components/PlanningKit';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';
import { ALL_ACTIONS, LEVEL_INFO, Level, MODULES, Risk, earnedLevel } from '@/lib/autonomy';

// Earned Autonomy. An agent doesn't get auto-run because someone flips a switch: it earns it.
// Every proposal a person approves untouched builds trust; every edit, skip or rejection costs it.
// When an agent's record is good enough, this page recommends promoting it, with a spend limit
// taken from what people actually approved. A person still approves the promotion. One bad call
// and the page recommends taking autonomy back. The "shadow replay" shows what auto-run would have
// done on past proposals and how often it matched the human decision, so the risk is known up front.

export default function AutopilotPage() {
  return <AppShell><Autopilot /></AppShell>;
}

type AgentKey = 'collections' | 'purchasing' | 'close' | 'cash';
type Setting = { agent: AgentKey; enabled: boolean; auto_run: boolean; spend_limit: number | null; last_run: string | null };
type Proposal = {
  id: string; agent: AgentKey; title: string; total: number; items: any[]; status: string; created_at: string;
  decided_at: string | null; decision_note: string | null; skipped: string[]; auto: boolean;
};
type Data = { role: string; base: string; settings: Setting[]; proposals: Proposal[] };

const NAMES: Record<AgentKey, { name: string; icon: string; canAuto: boolean }> = {
  collections: { name: 'Collections', icon: 'invoice', canAuto: true },
  purchasing: { name: 'Purchasing', icon: 'inventory', canAuto: true },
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
  const items = decided.filter((x) => x.status !== 'rejected').reduce((t, x) => t + (x.items?.length || 1), 0);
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
          <p className="muted small" style={{ margin: 0 }}><Link href="/saas/brain">Brain</Link> Â· <Link href="/saas/brain/agents">Agents</Link></p>
          <h1>Earned autonomy</h1>
          <p className="muted">Agents earn the right to work on their own, one approved decision at a time. You approve every promotion, and you can take it back in one click.</p>
        </div>
      </div>

      {error && <p className="error">{error}</p>}
      {data && !manager && <p className="notice" style={{ margin: 0 }}>Only owners and admins can promote or demote an agent.</p>}

      <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit, minmax(180px, 1fr))", gap: 12 }}>
        <Stat label="Agents on autopilot" value={data ? `${onAuto} of ${rows.filter((r) => NAMES[r.key].canAuto).length}` : null} />
        <Stat label="Value handled by agents" value={data ? money(handled, base) : null} />
        <Stat label="Hours of prep saved" value={data ? `${hours} h` : null} />
      </div>

      <Card title="Autonomy ladder" aside={`Promotion needs ${MIN_DECISIONS}+ decisions, trust ${MIN_TRUST}+ and ${MIN_STREAK} clean approvals in a row`}>
        {!data ? <Skeleton height={120} /> : rows.every((r) => r.decided === 0) ? (
          <EmptyState compact icon="brain" title="No track record yet" line="Run the agents and decide on their proposals. Each untouched approval builds trust." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Agent</th><th>Level</th><th className="num">Trust</th><th className="num">Streak</th><th className="num">Clean / edited / turned down</th><th className="num">Shadow replay</th><th className="num">Safe limit</th><th /></tr></thead>
              <tbody>
                {rows.map((r) => (
                  <tr key={r.key}>
                    <td><strong><Icon name={NAMES[r.key].icon} size={14} /> {NAMES[r.key].name}</strong></td>
                    <td><span className={`badge ${r.level === 2 ? 'active' : r.level === 1 ? 'approved' : 'inactive'}`}>{NAMES[r.key].canAuto ? LEVELS[r.level] : 'Always asks you'}</span></td>
                    <td className="num">{r.trust === null ? 'â€”' : r.trust}</td>
                    <td className="num">{r.streak}</td>
                    <td className="num">{r.clean} / {r.edited} / {r.rejected}</td>
                    <td className="num" title="Share of past proposals within the safe limit that people approved untouched">{r.shadowMatch === null ? 'â€”' : `${r.shadowMatch}% of ${r.shadowN}`}</td>
                    <td className="num">{r.suggestedLimit === null ? 'â€”' : money(r.suggestedLimit, base)}</td>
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
        <p className="error" style={{ margin: 0 }}>
          <strong>Trust dropped.</strong> {rows.filter((r) => r.demote).map((r) => NAMES[r.key].name).join(', ')} is on autopilot but its latest decisions were edited or turned down. Taking autonomy back is recommended.
        </p>
      )}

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
  return (
    <section className="card">
      <p className="muted small" style={{ margin: 0 }}>{label}</p>
      {value === null ? <Skeleton width="50%" height={22} /> : <p style={{ margin: 0, fontSize: 24, fontWeight: 600 }}>{value}</p>}
    </section>
  );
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
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(150px, 1fr))', gap: 8 }}>
          {([0, 1, 2, 3, 4, 5] as Level[]).map((l) => (
            <div key={l} className="card" style={{ padding: 10 }}>
              <strong className="small">{LEVEL_INFO[l].name}</strong>
              <p className="muted small" style={{ margin: '4px 0' }}>{LEVEL_INFO[l].line}</p>
              {l >= 2 && <p className="small" style={{ margin: 0 }}>Trust {LEVEL_INFO[l].trust}+ · {LEVEL_INFO[l].decisions}+ decisions · {LEVEL_INFO[l].streak} clean in a row</p>}
            </div>
          ))}
        </div>
      </Card>

      <Card title="Autonomy map: every module" aside={`${ALL_ACTIONS.length} actions in ${MODULES.length} modules · ${full} can reach full autopilot · ${count('critical')} always need a person`}>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', marginBottom: 10 }}>
          <select value={mod} onChange={(e) => setMod(e.target.value)}>
            <option value="all">All modules</option>
            {MODULES.map((m) => <option key={m.key} value={m.key}>{m.name}</option>)}
          </select>
          <select value={risk} onChange={(e) => setRisk(e.target.value as any)}>
            <option value="all">Any risk</option>
            {(['low', 'medium', 'high', 'critical'] as Risk[]).map((r) => <option key={r} value={r}>{r[0].toUpperCase() + r.slice(1)} risk ({count(r)})</option>)}
          </select>
        </div>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Module</th><th>Action</th><th>Risk</th><th>Highest level allowed</th><th>Earned now</th><th>Guardrail</th></tr></thead>
            <tbody>
              {list.flatMap((m) => m.actions.map((x, i) => {
                const r = x.live ? rows.find((y) => y.key === x.live) : undefined;
                const earned = r ? (r.s?.auto_run ? Math.max(3, earnedLevel(x.ceiling, r.trust, r.decided, r.streak)) : earnedLevel(x.ceiling, r.trust, r.decided, r.streak)) as Level : null;
                return (
                  <tr key={x.id}>
                    <td>{i === 0 ? <Link href={m.path}><strong>{m.name}</strong></Link> : ''}</td>
                    <td>{x.name}</td>
                    <td><span className={`badge ${RISK_BADGE[x.risk]}`}>{x.risk}</span></td>
                    <td className="small">{LEVEL_INFO[x.ceiling].name}</td>
                    <td className="small">{earned !== null ? <strong>{LEVEL_INFO[Math.min(earned, x.ceiling) as Level].name}</strong> : <span className="muted">Agent coming</span>}</td>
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

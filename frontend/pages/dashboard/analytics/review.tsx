import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { Stat } from '@/components/PlanningKit';
import { SkeletonStats } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import c from '@/styles/ceo.module.css';

// Weekly review (migration 941): the agenda for the weekly operating meeting, written by rules from the plan and the
// numbers; who owns what; and the results record of every plan action that closed, so results build up over time.

type Pack = {
  base: string; since: string | null; agenda: string[];
  moves: { key: string; label: string; now: number; before: number | null; better: boolean | null }[];
  plan: { overdue: number; due_week: number; no_owner: number; wins_week: number };
  owners: { email: string; open: number; overdue: number; done_30: number }[];
};
type Results = {
  base: string;
  items: { title: string; source: string; metric: string | null; baseline: number | null; target: number | null; final: number | null; met: boolean; realised: number | null; how: string; closed_at: string }[];
  totals: { closed: number; met: number; dropped: number; realised: number; last_90: number };
  network: { companies: number; needed?: number; met_pct?: number; actions?: number };
};

type Since = { ready: boolean; base: string; note?: string; joined?: string; start?: string; now?: string; summary?: string;
  rows?: { key: string; label: string; start: number; now: number; better: boolean | null }[]; better?: number; worse?: number };

const fmt = (key: string, v: number | null, base: string) => {
  if (v === null || v === undefined) return '—';
  if (key.endsWith('_pct')) return `${v}%`;
  if (key === 'cash_runway_months') return `${v}`;
  return money(v, base);
};

function Review() {
  const account = useAccount();
  const [pack, setPack] = useState<Pack | null>(null);
  const [res, setRes] = useState<Results | null>(null);
  const [since, setSince] = useState<Since | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    if (!account?.tenantId) return;
    Promise.all([rpc<Pack>('analytics', 'review_pack'), rpc<Results>('analytics', 'plan_results')])
      .then(([p, r]) => { setPack(p); setRes(r); }).catch((e) => setError(e.message));
    rpc<Since>('analytics', 'since_start').then(setSince).catch(() => setSince(null));
  }, [account?.tenantId]);

  const head = (
    <div className="page-head">
      <div><h1>Weekly review</h1><p className="muted">The agenda for this week’s operating meeting, who owns what, and the results so far. Written by rules from your plan and your books.</p></div>
    </div>
  );
  if (error) return <div className="stack"><AnalyticsNav />{head}<ErrorNotice message={error} /></div>;
  if (!pack || !res) return <div className="stack"><AnalyticsNav />{head}<SkeletonStats /></div>;

  return (
    <div className="stack">
      <AnalyticsNav />
      {head}
      <div className="stats">
        <Stat label="Overdue actions" value={pack.plan.overdue} tone={pack.plan.overdue ? 'bad' : 'good'} />
        <Stat label="Due this week" value={pack.plan.due_week} />
        <Stat label="Actions with no owner" value={pack.plan.no_owner} tone={pack.plan.no_owner ? 'warn' : 'good'} note="Actions without an owner rarely get done" />
        <Stat label="Closed this week" value={pack.plan.wins_week} tone={pack.plan.wins_week ? 'good' : undefined} />
      </div>

      <section className="card" aria-label="Agenda">
        <h2 style={{ marginTop: 0 }}>Agenda</h2>
        <ol style={{ margin: 0, paddingLeft: 20 }}>{pack.agenda.map((x) => <li key={x} style={{ margin: '4px 0' }}>{x}</li>)}</ol>
        <p className="muted small" style={{ margin: '8px 0 0' }}>Owners of overdue actions get a reminder every Monday morning, and you get one for actions with no owner.</p>
      </section>

      {pack.moves.length > 0 && (
        <section className="card" aria-label="What moved">
          <h2 style={{ marginTop: 0 }}>What moved{pack.since ? ` since ${new Date(`${pack.since}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' })}` : ''}</h2>
          <div className={c.tableBox}>
            <table>
              <thead><tr><th>Number</th><th className="num">Then</th><th className="num">Now</th><th>Direction</th></tr></thead>
              <tbody>{pack.moves.map((m) => (
                <tr key={m.key}><td>{m.label}</td><td className="num">{fmt(m.key, m.before, pack.base)}</td><td className="num">{fmt(m.key, m.now, pack.base)}</td>
                  <td>{m.before === null ? <span className="muted">No earlier figure</span> : m.better === null ? <span className="muted">No change</span> : m.better ? <span className="badge done">Better</span> : <span className="badge danger">Worse</span>}</td></tr>
              ))}</tbody>
            </table>
          </div>
        </section>
      )}

      <section className="card" aria-label="Who owns what">
        <h2 style={{ marginTop: 0 }}>Who owns what</h2>
        {pack.owners.length === 0 ? <p className="muted">No plan actions yet.</p> : (
          <div className={c.tableBox}>
            <table>
              <thead><tr><th>Owner</th><th className="num">Open</th><th className="num">Overdue</th><th className="num">Done, 30 days</th></tr></thead>
              <tbody>{pack.owners.map((o) => (
                <tr key={o.email}><td>{o.email === 'No owner' ? <span className="muted">No owner</span> : o.email}</td><td className="num">{o.open}</td>
                  <td className="num">{o.overdue}</td><td className="num">{o.done_30}</td></tr>
              ))}</tbody>
            </table>
          </div>
        )}
      </section>

      {since && (
        <section className="card" aria-label="Since you started on Get-ly">
          <h2 style={{ marginTop: 0 }}>Since you started on Get-ly</h2>
          {!since.ready ? <p className="muted">{since.note}</p> : (
            <>
              <p style={{ marginTop: 0 }}>{since.summary}</p>
              <div className={c.tableBox}>
                <table>
                  <thead><tr><th>Number</th><th className="num">{since.start ? new Date(`${since.start}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' }) : 'Start'}</th><th className="num">Now</th><th>Direction</th></tr></thead>
                  <tbody>{(since.rows || []).map((m) => (
                    <tr key={m.key}><td>{m.label}</td><td className="num">{fmt(m.key, m.start, since.base)}</td><td className="num">{fmt(m.key, m.now, since.base)}</td>
                      <td>{m.better === null ? <span className="muted">No change</span> : m.better ? <span className="badge done">Better</span> : <span className="badge danger">Worse</span>}</td></tr>
                  ))}</tbody>
                </table>
              </div>
              <p style={{ margin: '8px 0 0' }}>
                <button type="button" className="btn ghost small" onClick={() => { navigator.clipboard?.writeText(since.summary || '').then(() => toast.success('Summary copied')).catch(() => toast.error('Could not copy')); }}>Copy summary to share</button>
              </p>
            </>
          )}
        </section>
      )}

      <section className="card" aria-label="Results so far">
        <h2 style={{ marginTop: 0 }}>Results so far</h2>
        <p className="muted small" style={{ marginTop: 0 }}>Every plan action that closes is recorded here with where it started, where it ended and the money it is estimated to have realised. Nothing is entered by hand.</p>
        <div className="stats">
          <Stat label="Actions closed" value={res.totals.closed} note={`${res.totals.last_90} in the last 90 days`} />
          <Stat label="Met their target" value={res.totals.met} />
          <Stat label="Estimated money realised" value={money(res.totals.realised, res.base)} note="Impact at stake times the share of the gap closed" />
        </div>
        {res.items.length === 0 ? <p className="muted">No actions have closed yet. Results appear here as soon as the first one does.</p> : (
          <div className={c.tableBox}>
            <table>
              <thead><tr><th>Action</th><th className="num">Started</th><th className="num">Ended</th><th className="num">Target</th><th>Result</th><th className="num">Realised</th></tr></thead>
              <tbody>{res.items.map((r, i) => (
                <tr key={`${r.title}-${i}`}><td className="wrap">{r.title}<div className="muted small">{r.how} · {new Date(r.closed_at).toLocaleDateString(undefined, { day: 'numeric', month: 'short' })}</div></td>
                  <td className="num">{r.baseline ?? '—'}</td><td className="num">{r.final ?? '—'}</td><td className="num">{r.target ?? '—'}</td>
                  <td>{r.how === 'dropped' ? <span className="badge">Dropped</span> : r.met ? <span className="badge done">Met</span> : <span className="badge">Partly</span>}</td>
                  <td className="num">{r.realised !== null ? money(r.realised, res.base) : '—'}</td></tr>
              ))}</tbody>
            </table>
          </div>
        )}
        <p className="muted small" style={{ margin: '8px 0 0' }}>
          {res.network.met_pct !== undefined
            ? `Across ${res.network.companies} companies on Get-ly, ${res.network.met_pct}% of ${res.network.actions} closed actions met their target.`
            : `Results across companies appear once ${res.network.needed} companies have closed actions (${res.network.companies} so far). Until then there is no shared figure, rather than a made-up one.`}
        </p>
      </section>
    </div>
  );
}

export default function ReviewPage() {
  return <AppShell><Review /></AppShell>;
}

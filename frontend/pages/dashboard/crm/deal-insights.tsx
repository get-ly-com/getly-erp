import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, Meter, Pill, Tabs } from '@/components/GovKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import Stat from '@/components/ui/Stat';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Deal insights (8240): pipeline health score, win/loss analysis, sales cycle and where deals get stuck.
// Rules and numbers live in the database (analytics.deal_insights). Owners, admins and accountants only.

export default function DealInsightsPage() {
  return <AppShell><DealInsights /></AppShell>;
}

type Part = { key: string; label: string; points: number | null; why: string };
type Group = { name: string; won: number; lost: number; rate: number };
type Size = { band: number; from: number; to: number; won: number; lost: number; rate: number };
type StageRow = { id: string; name: string; pipeline: string; entered: number; won: number; win_share: number | null; median_days: number | null; stays: number };
type Insights = {
  days: number;
  health: { score: number | null; band: 'healthy' | 'fair' | 'weak' | 'unknown'; parts: Part[] };
  winloss: { won: number; lost: number; rate: number | null; owners: Group[]; sources: Group[]; sizes: Size[]; reasons: { reason: string; deals: number; value: number }[] };
  cycle: { won_median_days: number | null; lost_median_days: number | null; owners: { name: string; won: number; median_days: number }[]; stages: StageRow[] };
  bottlenecks: { kind: 'slow' | 'leak'; stage: string; pipeline: string; why: string }[];
};
type Tab = 'health' | 'winloss' | 'cycle';

const BAND: Record<Insights['health']['band'], { label: string; tone: 'good' | 'warn' | 'bad' | 'muted' }> = {
  healthy: { label: 'Healthy', tone: 'good' }, fair: { label: 'Fair', tone: 'warn' }, weak: { label: 'Weak', tone: 'bad' }, unknown: { label: 'Not enough data', tone: 'muted' }
};
const PERIODS = [{ v: 90, l: 'Last 90 days' }, { v: 180, l: 'Last 6 months' }, { v: 365, l: 'Last 12 months' }, { v: 730, l: 'Last 2 years' }];
const days = (v: number | null | undefined) => (v === null || v === undefined ? '-' : `${v} day${Number(v) === 1 ? '' : 's'}`);
const pct = (v: number | null | undefined) => (v === null || v === undefined ? '-' : `${v}%`);
const tone = (v: number) => (v >= 40 ? 'good' : v >= 20 ? 'warn' : 'bad') as 'good' | 'warn' | 'bad';
const capital = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);

function DealInsights() {
  const [tab, setTab] = useState<Tab>('health');
  const [period, setPeriod] = useState(365);
  const [data, setData] = useState<Insights | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    setData(null);
    try {
      setData(await rpc<Insights>('analytics', 'deal_insights', { p_days: period }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [period]);
  useEffect(() => { load(); }, [load]);

  return (
    <div className="stack">
      <CrmNav />
      <div className="page-head">
        <div>
          <h1>Deal insights</h1>
          <p className="muted">How healthy your pipeline is, why you win and lose deals, how long deals take and where they get stuck.</p>
        </div>
        <label className="small">Period{' '}
          <select value={period} onChange={(e) => setPeriod(Number(e.target.value))}>
            {PERIODS.map((p) => <option key={p.v} value={p.v}>{p.l}</option>)}
          </select>
        </label>
      </div>
      <Tabs<Tab> value={tab} onChange={setTab} options={[
        { id: 'health', label: 'Pipeline health' }, { id: 'winloss', label: 'Wins and losses' }, { id: 'cycle', label: 'Sales cycle' }
      ]} />
      <ErrorNotice title="Deal insights didn’t load" message={error} onRetry={load} />
      {!data && !error && <div className="stack" role="status" aria-label="Loading deal insights"><SkeletonStats count={4} /><SkeletonTable rows={5} columns={4} /></div>}
      {data && tab === 'health' && <Health data={data} />}
      {data && tab === 'winloss' && <WinLoss data={data} />}
      {data && tab === 'cycle' && <Cycle data={data} />}
    </div>
  );
}

function Health({ data }: { data: Insights }) {
  const h = data.health;
  const band = BAND[h.band];
  return (
    <>
      <div className="stats">
        <Stat label="Pipeline health" value={h.score === null ? '-' : `${h.score} / 100`} tone={band.tone === 'muted' ? undefined : band.tone} note={band.label} />
        <Stat label="Win rate" value={pct(data.winloss.rate)} note={`${data.winloss.won} won, ${data.winloss.lost} lost`} />
        <Stat label="Typical time to win" value={days(data.cycle.won_median_days)} note="From deal opened to won" />
        <Stat label="Stuck points" value={data.bottlenecks.length} tone={data.bottlenecks.length ? 'warn' : undefined} note="Stages slowing deals down" />
      </div>
      <Card title="Why this score">
        <p className="muted small">Four parts, 25 points each. A part with no data is left out and the score is worked out from the rest.</p>
        <div className="table-wrap"><table>
          <thead><tr><th>Part</th><th className="num">Points</th><th>Why</th></tr></thead>
          <tbody>
            {h.parts.map((p) => (
              <tr key={p.key}>
                <td><strong>{p.label}</strong></td>
                <td className="num" style={{ minWidth: 120 }}>
                  {p.points === null ? <span className="muted">No data</span> : <>
                    <strong>{p.points}</strong> / 25
                    <Meter pct={(p.points / 25) * 100} label={`${p.label} ${p.points} of 25`} />
                  </>}
                </td>
                <td className="wrap">{p.why}</td>
              </tr>
            ))}
          </tbody>
        </table></div>
      </Card>
      <Bottlenecks data={data} />
    </>
  );
}

function Bottlenecks({ data }: { data: Insights }) {
  if (!data.bottlenecks.length) {
    return <Card title="Where deals get stuck"><p className="muted">No stage stands out as slow or leaky in this period.</p></Card>;
  }
  return (
    <Card title="Where deals get stuck">
      <ul className="stack">
        {data.bottlenecks.map((b) => (
          <li key={`${b.kind}-${b.stage}`}>
            <Pill tone={b.kind === 'slow' ? 'warn' : 'bad'}>{b.kind === 'slow' ? 'Slow stage' : 'Deals drop out'}</Pill>{' '}
            <strong>{b.stage}</strong> <span className="muted small">({b.pipeline})</span>
            <p className="small" style={{ margin: '4px 0 0' }}>{b.why}</p>
          </li>
        ))}
      </ul>
    </Card>
  );
}

function GroupTable({ title, rows, label }: { title: string; rows: Group[]; label: string }) {
  return (
    <Card title={title}>
      {rows.length === 0 ? <p className="muted">No closed deals yet.</p> : (
        <div className="table-wrap"><table>
          <thead><tr><th>{label}</th><th className="num">Won</th><th className="num">Lost</th><th className="num">Win rate</th></tr></thead>
          <tbody>
            {rows.map((r) => (
              <tr key={r.name}>
                <td>{r.name === 'Others' ? <span className="muted">Others (fewer than 3 deals each)</span> : capital(r.name)}</td>
                <td className="num">{r.won}</td><td className="num">{r.lost}</td>
                <td className="num" style={{ minWidth: 110 }}><strong>{r.rate}%</strong><Meter pct={r.rate} tone={tone(r.rate)} label={`${r.name} win rate ${r.rate}%`} /></td>
              </tr>
            ))}
          </tbody>
        </table></div>
      )}
    </Card>
  );
}

function WinLoss({ data }: { data: Insights }) {
  const w = data.winloss;
  if (w.won + w.lost === 0) {
    return <EmptyState icon="inbox" title="No deals closed in this period" line="Once deals are marked won or lost, you see why here." action={{ label: 'Go to pipeline', href: '/dashboard/crm/pipeline' }} />;
  }
  const lostTotal = w.reasons.reduce((a, r) => a + r.deals, 0);
  return (
    <>
      <div className="stats">
        <Stat label="Win rate" value={pct(w.rate)} tone={w.rate === null ? undefined : tone(w.rate)} note={`${w.won + w.lost} closed deals`} />
        <Stat label="Won" value={w.won} tone="good" />
        <Stat label="Lost" value={w.lost} tone={w.lost ? 'bad' : undefined} />
        <Stat label="Top reason for losing" value={w.reasons[0] ? capital(w.reasons[0].reason) : '-'} note={w.reasons[0] ? `${w.reasons[0].deals} deals` : 'No losses'} />
      </div>
      <Card title="Why deals are lost">
        {w.reasons.length === 0 ? <p className="muted">No lost deals in this period.</p> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Reason</th><th className="num">Deals</th><th className="num">Share</th><th className="num">Value lost</th></tr></thead>
            <tbody>
              {w.reasons.map((r) => (
                <tr key={r.reason}>
                  <td className="wrap">{capital(r.reason)}</td><td className="num">{r.deals}</td>
                  <td className="num">{Math.round((100 * r.deals) / Math.max(lostTotal, 1))}%</td><td className="num">{money(r.value)}</td>
                </tr>
              ))}
            </tbody>
          </table></div>
        )}
        {w.reasons.some((r) => r.reason === 'no reason given') && <p className="muted small">Ask your team to pick a reason when they mark a deal lost, so this list gets clearer.</p>}
      </Card>
      <GroupTable title="By salesperson" rows={w.owners} label="Salesperson" />
      <GroupTable title="By lead source" rows={w.sources} label="Source" />
      <Card title="By deal size">
        {w.sizes.length === 0 ? <p className="muted">Shows once 8 or more deals have closed.</p> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Deal size</th><th className="num">Won</th><th className="num">Lost</th><th className="num">Win rate</th></tr></thead>
            <tbody>
              {w.sizes.map((s) => (
                <tr key={s.band}>
                  <td>{money(s.from)} to {money(s.to)}</td><td className="num">{s.won}</td><td className="num">{s.lost}</td>
                  <td className="num" style={{ minWidth: 110 }}><strong>{s.rate}%</strong><Meter pct={s.rate} tone={tone(s.rate)} label={`Size band ${s.band} win rate ${s.rate}%`} /></td>
                </tr>
              ))}
            </tbody>
          </table></div>
        )}
      </Card>
    </>
  );
}

function Cycle({ data }: { data: Insights }) {
  const c = data.cycle;
  return (
    <>
      <div className="stats">
        <Stat label="Typical time to win" value={days(c.won_median_days)} note="Half of won deals took less" />
        <Stat label="Typical time to lose" value={days(c.lost_median_days)} note="Half of lost deals took less" />
        <Stat label="Open stages tracked" value={c.stages.length} />
      </div>
      <Bottlenecks data={data} />
      <Card title="Stage by stage">
        <p className="muted small">Deals opened in this period: how many reached each stage, how many of those were won, and how long deals usually stay there.</p>
        {c.stages.length === 0 ? <p className="muted">No pipeline stages yet.</p> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Stage</th><th>Pipeline</th><th className="num">Deals reached</th><th className="num">Went on to win</th><th className="num">Usual stay</th></tr></thead>
            <tbody>
              {c.stages.map((s) => (
                <tr key={s.id}>
                  <td><strong>{s.name}</strong></td><td className="muted">{s.pipeline}</td><td className="num">{s.entered}</td>
                  <td className="num">{s.win_share === null ? '-' : `${s.won} (${s.win_share}%)`}</td>
                  <td className="num">{s.median_days === null ? <span className="muted small">Needs 3 moves</span> : days(s.median_days)}</td>
                </tr>
              ))}
            </tbody>
          </table></div>
        )}
      </Card>
      <Card title="Time to win by salesperson">
        {c.owners.length === 0 ? <p className="muted">Shows for salespeople with 3 or more won deals.</p> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Salesperson</th><th className="num">Won deals</th><th className="num">Typical time to win</th></tr></thead>
            <tbody>{c.owners.map((o) => <tr key={o.name}><td>{o.name}</td><td className="num">{o.won}</td><td className="num">{days(o.median_days)}</td></tr>)}</tbody>
          </table></div>
        )}
      </Card>
    </>
  );
}

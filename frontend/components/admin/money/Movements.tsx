import { useCallback, useEffect, useRef, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import type { Env } from '@/lib/platformAdmin';
import {
  BridgeMonth, MOVE_LABEL, Movements as MovementsData, bridgeCheck, bridgeSteps, cohortCell, moneyApi, monthLabel, movementsHeadline, ratioText, usd0
} from '@/lib/platformMoney';
import a from '@/styles/access.module.css';
import { AsOf, Banner, Kpi, Section } from '../AdminKit';

// Money → Changes. How each month's revenue got from its start to its end: new customers, upgrades and returns, less
// downgrades and customers who left. A month that does not add up says so in red; it is never hidden.
// With fewer than 5 companies the counts are shown instead of a percentage.
export default function Movements({ env, onOpenContracts }: { env: Env; onOpenContracts?: () => void }) {
  const [d, setD] = useState<MovementsData | null>(null);
  const [error, setError] = useState('');
  const seq = useRef(0);
  const load = useCallback(() => {
    const mine = ++seq.current;
    setError('');
    return moneyApi.movements(env, 12)
      .then((r) => { if (mine === seq.current) setD(r); })
      .catch((err) => { if (mine === seq.current) setError(err.message); });
  }, [env]);
  useEffect(() => { setD(null); load(); }, [load]);

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!d) return <SkeletonTable rows={6} />;
  return <Body d={d} env={env} onOpenContracts={onOpenContracts} />;
}

function Body({ d, env, onOpenContracts }: { d: MovementsData; env: Env; onOpenContracts?: () => void }) {
  const months = d.months;
  const empty = months.every((m) => !m.start && !m.end && !m.new && !m.churn);
  const off = months.map((m) => ({ m, c: bridgeCheck(m) })).filter((x) => x.c.state === 'off');
  const latest = months[months.length - 1];
  // the latest finished month carries the retention numbers; the running month is still moving
  const finished = [...months].reverse().find((m) => !m.partial) || latest;

  return (
    <div className="card stack">
      <div className={a.row} style={{ justifyContent: 'space-between', alignItems: 'center' }}>
        <p style={{ margin: 0, fontWeight: 600 }}>{movementsHeadline(d)}</p>
        <AsOf asOf={d.as_of} rebuilding={d.rebuilding_from} />
      </div>
      {off.map(({ m, c }) => (
        <Banner key={m.month} tone="danger">{monthLabel(m.month)}: {c.text}. The changes below do not match the revenue kept for {m.end_day}. Do not use this month’s numbers until it is fixed.</Banner>
      ))}
      {env === 'test' && <Banner tone="warn">Test companies only. Never counted as revenue.</Banner>}

      {empty ? (
        <EmptyState compact icon="chart" title="Nothing has moved yet"
          line="Changes appear once a contract is signed and started. Upgrades, downgrades, pauses, cancellations and returns are then listed month by month."
          action={onOpenContracts ? { label: 'Add a contract', onClick: onOpenContracts } : undefined} />
      ) : (
        <>
          {latest && <BridgeCard m={latest} />}
          <Section title="Who stays" line={`${monthLabel(finished.month)}, companies paying at the start of the month. Under 5 companies the counts are shown instead of a percentage.`}>
            <div className={a.kpis}>
              <RatioKpi label="Revenue kept, not counting upgrades" r={finished.grr} />
              <RatioKpi label="Revenue kept, counting upgrades" r={finished.nrr} />
              <RatioKpi label="Companies that left" r={finished.logo_churn} as="count" bad={finished.churned_accounts > 0} />
              <RatioKpi label="Average revenue per company" r={finished.arpa} as="usd" />
              <RatioKpi label={`Kept since ${monthLabel(d.trailing_12.from_month)}, counting upgrades`} r={d.trailing_12.nrr}
                emptyHint="Needs companies paying 12 month-ends ago" />
            </div>
          </Section>
          <MonthsTable months={months} />
          <Cohorts d={d} />
          <Movers d={d} />
        </>
      )}
    </div>
  );
}

function RatioKpi({ label, r, as = 'pct', bad, emptyHint }: { label: string; r: BridgeMonth['grr']; as?: 'pct' | 'usd' | 'count'; bad?: boolean; emptyHint?: string }) {
  const t = ratioText(r, as);
  return <Kpi value={t.main} label={label} hint={r.accounts === 0 && emptyHint ? emptyHint : t.detail} bad={bad} />;
}

function BridgeCard({ m }: { m: BridgeMonth }) {
  const steps = bridgeSteps(m);
  const top = Math.max(1, m.start + m.new + m.expansion + m.reactivation, m.end);
  const check = bridgeCheck(m);
  let level = 0;
  return (
    <Section title={`How revenue changed, ${monthLabel(m.month)}${m.partial ? ' so far' : ''}`}
      line="Monthly revenue at the start, what was added, what was lost, and where it ended. Each company is compared month end to month end.">
      <figure style={{ margin: 0 }}>
        <div aria-hidden="true" style={{ display: 'flex', gap: 6, alignItems: 'flex-end', height: 120 }}>
          {steps.map((s) => {
            const h = (Math.abs(s.amount) / top) * 120;
            let bottom = 0;
            if (s.sign === 0) { level = s.amount; } else if (s.sign > 0) { bottom = level; level += s.amount; } else { level -= s.amount; bottom = level; }
            return (
              <div key={s.key} style={{ flex: 1, position: 'relative', height: 120 }} title={`${s.label}: ${usd0(s.amount)}`}>
                <div style={{ position: 'absolute', left: 0, right: 0, bottom: `${(bottom / top) * 120}px`, height: `${Math.max(2, h)}px`, borderRadius: 2,
                  background: s.sign === 0 ? 'var(--accent)' : s.sign > 0 ? 'var(--good)' : 'var(--danger)', opacity: s.amount ? 1 : 0.25 }} />
              </div>
            );
          })}
        </div>
        <div style={{ display: 'flex', gap: 6 }} className="small muted">
          {steps.map((s) => <span key={s.key} style={{ flex: 1, textAlign: 'center' }}>{s.label}<br />{s.sign < 0 ? '−' : s.sign > 0 ? '+' : ''}{usd0(s.amount)}</span>)}
        </div>
        <figcaption className={`small ${check.state === 'off' ? a.no : 'muted'}`}>{check.text}</figcaption>
        <table className="sr-only"><caption>How revenue changed, {monthLabel(m.month)}</caption><tbody>
          {steps.map((s) => <tr key={s.key}><th scope="row">{s.label}</th><td>{s.sign < 0 ? '−' : ''}{usd0(s.amount)}</td><td>{'count' in s ? `${s.count} companies` : ''}</td></tr>)}
        </tbody></table>
      </figure>
    </Section>
  );
}

function MonthsTable({ months }: { months: BridgeMonth[] }) {
  return (
    <Section title="Month by month" line="Every month’s changes, and whether they add up to the revenue kept for that day.">
      <div className="table-wrap">
        <table className="table">
          <thead><tr>
            <th scope="col">Month</th><th scope="col" className="num">Start</th><th scope="col" className="num">New</th>
            <th scope="col" className="num">Upgrades</th><th scope="col" className="num">Came back</th>
            <th scope="col" className="num">Downgrades</th><th scope="col" className="num">Left or paused</th>
            <th scope="col" className="num">End</th><th scope="col">Check</th>
          </tr></thead>
          <tbody>
            {[...months].reverse().map((m) => {
              const c = bridgeCheck(m);
              return (
                <tr key={m.month}>
                  <th scope="row">{monthLabel(m.month)}{m.partial ? ' (so far)' : ''}</th>
                  <td className="num">{usd0(m.start)}</td>
                  <td className="num">{usd0(m.new)}</td>
                  <td className="num">{usd0(m.expansion)}</td>
                  <td className="num">{usd0(m.reactivation)}</td>
                  <td className="num">{m.contraction ? `−${usd0(m.contraction)}` : usd0(0)}</td>
                  <td className="num">{m.churn ? `−${usd0(m.churn)}` : usd0(0)}</td>
                  <td className="num">{usd0(m.end)}</td>
                  <td className={c.state === 'off' ? a.no : 'muted small'}>{c.state === 'ok' ? 'Adds up' : c.text}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
    </Section>
  );
}

function Cohorts({ d }: { d: MovementsData }) {
  if (!d.cohorts.length) return null;
  const cols = d.months.map((m) => m.month);
  return (
    <Section title="Customers by the month they started" line="What each group pays now against when they started. Under 5 companies: how many still pay.">
      <div className="table-wrap">
        <table className="table">
          <thead><tr><th scope="col">First paid</th><th scope="col" className="num">Companies</th>
            {cols.map((c) => <th key={c} scope="col" className="num">{monthLabel(c)}</th>)}</tr></thead>
          <tbody>
            {d.cohorts.map((c) => (
              <tr key={c.cohort}>
                <th scope="row">{c.on_or_before ? `On or before ${monthLabel(c.cohort)}` : monthLabel(c.cohort)}</th>
                <td className="num">{c.accounts}</td>
                {cols.map((m) => {
                  const cell = c.cells.find((x) => x.month === m);
                  return <td key={m} className="num">{cell ? cohortCell(cell, c.accounts) : ''}</td>;
                })}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </Section>
  );
}

function Movers({ d }: { d: MovementsData }) {
  return (
    <Section title="Who changed" line="Every company whose monthly revenue changed in the last three months.">
      {d.movers.length === 0 ? <p className="muted small" style={{ margin: 0 }}>No changes in the last three months.</p> : (
        <div className="table-wrap">
          <table className="table">
            <thead><tr><th scope="col">Month</th><th scope="col">Company</th><th scope="col">What happened</th>
              <th scope="col" className="num">Before</th><th scope="col" className="num">After</th><th scope="col" className="num">Change</th></tr></thead>
            <tbody>
              {d.movers.map((m) => (
                <tr key={`${m.month}-${m.tenant_id}`}>
                  <td>{monthLabel(m.month)}</td>
                  <td>{m.company}</td>
                  <td>{MOVE_LABEL[m.kind]}</td>
                  <td className="num">{usd0(m.start_usd)}</td>
                  <td className="num">{usd0(m.end_usd)}</td>
                  <td className={`num ${['churn', 'contraction'].includes(m.kind) ? a.no : ''}`}>{['churn', 'contraction'].includes(m.kind) ? '−' : '+'}{usd0(m.amount_usd)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </Section>
  );
}

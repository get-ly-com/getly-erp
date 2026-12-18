import { ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Pill, Stat, num } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import g from '@/styles/governance.module.css';

// Pay equity: per job title or grade, the median pay of each gender (or nationality, or age band) and the gap
// to the largest group, plus everyone paid well above or below their group, with a rule-based "why".
// Groups and cells under 3 people are hidden. HR only. Server side: hr.pe7040_pay_equity (7040).
export default function PayEquity() {
  return <AppShell><PayEquityApp /></AppShell>;
}

type GroupBy = 'job_title' | 'grade';
type CompareBy = 'gender' | 'nationality' | 'age_band';
type Cell = { category: string; n: number; median: number; gap_pct: number | null };
type Group = { group: string; n: number; median: number; reference: string | null; hidden: number; cells: Cell[] };
type Outside = {
  employee_id: string; name: string; group: string; category: string | null; annual: number; group_median: number;
  gap_pct: number; tenure: number; hours: number | null; contract: string; why: string[];
};
type Data = { currency: string; people: number; min_size: number; range_pct: number; groups: Group[]; outside: Outside[] };

const COMPARE_LABEL: Record<CompareBy, string> = { gender: 'Gender', nationality: 'Nationality', age_band: 'Age band' };
const GROUP_LABEL: Record<GroupBy, string> = { job_title: 'Job title', grade: 'Grade' };
const GAP_WARN = 5;
const NO_REASON = 'No reason found in time here, hours or contract type. Review this pay.';

const label = (s: string | null) => (s ? s.charAt(0).toUpperCase() + s.slice(1).replace(/_/g, ' ') : 'Not given');
const pct = (v: number | null) => (v === null ? '-' : `${v > 0 ? '+' : ''}${num(v, 1)}%`);

function Page({ actions, children }: { actions?: ReactNode; children: ReactNode }) {
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div><h1>Pay equity</h1><p className="muted">Compare pay inside each job by gender or another group. Groups of fewer than 3 people are hidden to protect privacy.</p></div>
        {actions && <div className={g.actions}>{actions}</div>}
      </div>
      {children}
    </div>
  );
}

function PayEquityApp() {
  const [groupBy, setGroupBy] = useState<GroupBy>('job_title');
  const [compareBy, setCompareBy] = useState<CompareBy>('gender');
  const [range, setRange] = useState(20);
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try {
      setData(await rpc<Data>('hr', 'pe7040_pay_equity', { p_group_by: groupBy, p_compare_by: compareBy, p_range_pct: range }));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [groupBy, compareBy, range]);
  useEffect(() => { load(); }, [load]);

  const money = (v: number) => `${data?.currency || ''} ${num(v)}`.trim();

  const exportCsv = async () => {
    if (!data) return;
    const rows: (string | number | null)[][] = [[GROUP_LABEL[groupBy], COMPARE_LABEL[compareBy], 'People', 'Median pay', 'Gap to largest group %']];
    data.groups.forEach((gr) => gr.cells.forEach((c) => rows.push([gr.group, label(c.category), c.n, c.median, c.gap_pct])));
    rows.push([]);
    rows.push(['Outside the range', 'Name', COMPARE_LABEL[compareBy], 'Annual pay', 'Group median', 'Difference %', 'Years here', 'Hours a week', 'Contract', 'Why']);
    data.outside.forEach((o) => rows.push([o.group, o.name, label(o.category), o.annual, o.group_median, o.gap_pct, o.tenure, o.hours, o.contract, o.why.length ? o.why.join('; ') : NO_REASON]));
    try { await downloadCsv(`pay-equity-${groupBy}-${compareBy}`, rows); } catch (err: any) { toast.error('Could not export', { detail: err.message }); }
  };

  const actions = (
    <>
      <label className="small">Group by{' '}
        <select value={groupBy} onChange={(e) => setGroupBy(e.target.value as GroupBy)}>
          {(Object.keys(GROUP_LABEL) as GroupBy[]).map((k) => <option key={k} value={k}>{GROUP_LABEL[k]}</option>)}
        </select>
      </label>
      <label className="small">Compare{' '}
        <select value={compareBy} onChange={(e) => setCompareBy(e.target.value as CompareBy)}>
          {(Object.keys(COMPARE_LABEL) as CompareBy[]).map((k) => <option key={k} value={k}>{COMPARE_LABEL[k]}</option>)}
        </select>
      </label>
      <label className="small">Range{' '}
        <select value={range} onChange={(e) => setRange(Number(e.target.value))}>
          {[10, 15, 20, 25, 30].map((v) => <option key={v} value={v}>±{v}%</option>)}
        </select>
      </label>
      <button className="small" disabled={!data} onClick={exportCsv}>Export CSV</button>
    </>
  );

  if (!data) return <Page actions={actions}>{error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={4} /><SkeletonTable rows={6} /></>}</Page>;

  const gaps = data.groups.flatMap((gr) => gr.cells.filter((c) => c.gap_pct !== null && Math.abs(c.gap_pct) >= GAP_WARN));
  const unexplained = data.outside.filter((o) => !o.why.length).length;

  return (
    <Page actions={actions}>
      <div className="stats">
        <Stat label="People with pay" value={data.people} />
        <Stat label="Groups compared" value={data.groups.length} note={`${GROUP_LABEL[groupBy]} with ${data.min_size}+ people`} />
        <Stat label={`Gaps of ${GAP_WARN}% or more`} value={gaps.length} tone={gaps.length ? 'warn' : 'good'} />
        <Stat label="Outside the range" value={data.outside.length} tone={unexplained ? 'bad' : data.outside.length ? 'warn' : 'good'} note={unexplained ? `${unexplained} with no clear reason` : undefined} />
      </div>

      <div className="card">
        <h2>Median pay by {COMPARE_LABEL[compareBy].toLowerCase()}</h2>
        <p className="muted small">Annual pay (hourly rate × hours × 52). The gap compares each group with the largest one in the same {GROUP_LABEL[groupBy].toLowerCase()}; a positive gap means that group earns less.</p>
        {!data.groups.length ? (
          <EmptyState icon="chart" title="Nothing to compare yet" line={`Each ${GROUP_LABEL[groupBy].toLowerCase()} needs at least ${data.min_size} people with pay on file.`} />
        ) : (
          <div className="table-wrap"><table>
            <thead><tr><th>{GROUP_LABEL[groupBy]}</th><th>{COMPARE_LABEL[compareBy]}</th><th className="num">People</th><th className="num">Median pay</th><th className="num">Gap</th></tr></thead>
            <tbody>
              {data.groups.map((gr) => (
                gr.cells.length ? gr.cells.map((c, i) => (
                  <tr key={gr.group + c.category}>
                    <td>{i === 0 ? <><strong>{gr.group}</strong><div className="muted small">{gr.n} people, median {money(gr.median)}{gr.hidden ? `, ${gr.hidden} hidden` : ''}</div></> : null}</td>
                    <td>{label(c.category)}{c.category === gr.reference && <> <Pill tone="muted">largest</Pill></>}</td>
                    <td className="num">{c.n}</td>
                    <td className="num">{money(c.median)}</td>
                    <td className="num">{c.category === gr.reference ? '-' : <Pill tone={c.gap_pct !== null && Math.abs(c.gap_pct) >= GAP_WARN ? 'warn' : 'good'}>{pct(c.gap_pct)}</Pill>}</td>
                  </tr>
                )) : (
                  <tr key={gr.group}><td><strong>{gr.group}</strong><div className="muted small">{gr.n} people</div></td><td colSpan={4} className="muted small">No {COMPARE_LABEL[compareBy].toLowerCase()} group has {data.min_size} or more people, so nothing is shown.</td></tr>
                )
              ))}
            </tbody>
          </table></div>
        )}
      </div>

      <div className="card">
        <h2>Outside the range</h2>
        <p className="muted small">People paid more than {data.range_pct}% above or below the median of their {GROUP_LABEL[groupBy].toLowerCase()}. The reason is worked out from time here, contracted hours and contract type only.</p>
        {!data.outside.length ? (
          <EmptyState icon="check" title="Everyone is within the range" line="No one is paid far from the middle of their group." />
        ) : (
          <div className="table-wrap"><table>
            <thead><tr><th>Person</th><th>{GROUP_LABEL[groupBy]}</th><th>{COMPARE_LABEL[compareBy]}</th><th className="num">Pay</th><th className="num">Group median</th><th className="num">Difference</th><th>Why</th></tr></thead>
            <tbody>
              {data.outside.map((o) => (
                <tr key={o.employee_id}>
                  <td>{o.name}</td>
                  <td>{o.group}</td>
                  <td>{label(o.category)}</td>
                  <td className="num">{money(o.annual)}</td>
                  <td className="num">{money(o.group_median)}</td>
                  <td className="num"><Pill tone={o.gap_pct < 0 ? 'bad' : 'warn'}>{pct(o.gap_pct)}</Pill></td>
                  <td className="small">{o.why.length ? o.why.map((w) => <div key={w}>{w}</div>) : <Pill tone="bad">{NO_REASON}</Pill>}</td>
                </tr>
              ))}
            </tbody>
          </table></div>
        )}
      </div>
    </Page>
  );
}

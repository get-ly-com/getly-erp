import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AddToPlan from '@/components/AddToPlan';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import { SortTh, useSort } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, Stat } from '@/components/PlanningKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Staff structure and pay cost (migration 1111): pay cost by department, payroll against sales over the same months,
// spans and layers, overtime, pay outliers by job title, turnover and missing HR data. Facts from the company's own
// HR and payroll records; no savings claimed. Needs payroll access as well as the CEO view.

type Result = {
  base: string; as_of: string; enough_data: boolean;
  totals: {
    people: number; monthly: number; yearly: number; costed: number; from_payroll: number; payroll_12m: number; sales_12m: number; compare_from: string;
    payroll_pct_sales: number | null; sales_per_head: number | null; overtime_12m: number; leavers_12m: number; turnover_pct: number | null;
    layers: number; top_people: number; narrow: number; stretched: number;
  };
  departments: { department: string; people: number; monthly: number; average: number | null; share: number | null }[];
  spans: { manager: string; title: string | null; reports: number; monthly: number | null; flag: 'narrow' | 'stretched' | 'ok' }[];
  overtime: { person: string; title: string | null; overtime: number; base: number; pct: number }[];
  outliers: { person: string; title: string; monthly: number; middle: number; diff_pct: number }[];
  gaps: { no_department: string[]; no_manager: string[]; no_pay: string[] };
};

export default function StaffPage() {
  return <AppShell><Staff /></AppShell>;
}

function Staff() {
  const account = useAccount();
  const [data, setData] = useState<Result | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  // manual = the Refresh button or Try again; the status line then says when the figures were worked out
  const load = useCallback(async (manual = false) => {
    setBusy(true);
    try {
      setData(await rpc<Result>('analytics', 'staff_structure')); setError('');
      if (manual) setNotice(`Updated at ${new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}`);
    } catch (err: any) { setError(err.message); setNotice(''); } finally { setBusy(false); }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Staff structure and pay cost</h1>
          <p className="muted">What your team costs, how it is organised, and where pay or workload looks out of line. From your HR and payroll records.</p>
        </div>
        <div className="row no-print">
          <span className="muted small" role="status" aria-live="polite">{busy && data ? 'Refreshing…' : notice}</span>
          {data && <button type="button" disabled={busy} onClick={() => load(true)}>Refresh</button>}
          {data?.enough_data && <button type="button" onClick={() => window.print()}>Print or save as PDF</button>}
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => load(true)} />}
      {!data && !error && <div role="status" aria-label="Loading the staff report"><SkeletonStats /><SkeletonTable rows={5} /></div>}
      {data && !data.enough_data && <EmptyState icon="groups" title="No staff yet" line="Add your team in People to see this report." action={{ label: 'Go to People', href: '/dashboard/hr' }} />}
      {data?.enough_data && <Report d={data} />}
    </div>
  );
}

const names = (list: string[]) => (list.length > 8 ? `${list.slice(0, 8).join(', ')} and ${list.length - 8} more` : list.join(', '));

function Report({ d }: { d: Result }) {
  const t = d.totals;
  const cur = (v: number | null | undefined) => money(v ?? 0, d.base);
  const pct = t.payroll_pct_sales;
  const narrow = d.spans.filter((s) => s.flag === 'narrow');
  const stretched = d.spans.filter((s) => s.flag === 'stretched');
  const gapCount = d.gaps.no_department.length + d.gaps.no_manager.length + d.gaps.no_pay.length;

  return (
    <>
      <div className="stats">
        <Stat label="Pay cost a month" value={cur(t.monthly)} note={`${cur(t.yearly)} a year for ${t.people.toLocaleString()} ${t.people === 1 ? 'person' : 'people'}`} />
        <Stat label="Payroll as % of sales" value={pct === null ? '—' : `${pct}%`} tone={pct === null ? undefined : pct >= 100 ? 'bad' : pct >= 50 ? 'warn' : undefined}
          note={t.payroll_12m > 0 ? `Since ${t.compare_from}: ${cur(t.payroll_12m)} payroll against ${cur(t.sales_12m)} sales` : 'No approved pay runs yet'} />
        <Stat label="Sales per person, a year" value={t.sales_per_head === null ? '—' : cur(t.sales_per_head)} />
        <Stat label="Layers of management" value={t.layers.toLocaleString()} note={`${d.spans.length} manager${d.spans.length === 1 ? '' : 's'}; ${t.narrow} with 1–2 reports, ${t.stretched} with 13+`} tone={t.narrow + t.stretched > 0 ? 'warn' : undefined} />
      </div>
      {pct !== null && pct >= 100 && (
        <div className="card" role="note"><strong>You are paying more in wages than you are selling.</strong><p className="muted small">Since {t.compare_from}, payroll was {cur(t.payroll_12m)} and sales were {cur(t.sales_12m)}. Check that all sales are invoiced in ErpJoy; if they are, pay or headcount needs to come down or sales up.</p></div>
      )}
      {t.costed < t.people && <p className="muted small">{t.people - t.costed} of {t.people} people have no pay details, so the cost is understated. {t.from_payroll < t.costed ? `${t.costed - t.from_payroll} are costed from their pay profile because they have no approved pay run yet.` : ''}</p>}

      <Card title="Cost by department">
        <DepartmentTable rows={d.departments} cur={cur} />
      </Card>

      {(narrow.length > 0 || stretched.length > 0) && (
        <Card title="Managers with too few or too many people">
          <p className="muted small">A manager with one or two people often adds a layer without adding much; one with 13 or more often can&apos;t coach or check work. Neither is wrong by itself: look at why.</p>
          <div className="table-wrap"><table className="table">
            <tbody>
              {[...stretched, ...narrow].map((s) => (
                <tr key={s.manager}><td>{s.manager}<div className="muted small">{s.title || 'No job title'}</div></td>
                  <td>{s.flag === 'narrow' ? `${s.reports} direct report${s.reports === 1 ? '' : 's'}` : `${s.reports} direct reports`}</td>
                  <td className="muted small">{s.flag === 'narrow' ? 'Could the team join another manager?' : 'Could a team lead take some of these?'}</td></tr>
              ))}
            </tbody>
          </table></div>
          <AddToPlan item={{ report: 'staff', fkey: 'spans', title: 'Review managers with too few or too many people', steps: [...stretched, ...narrow].map((s) => `${s.manager}: ${s.reports} direct reports`), link: '/dashboard/analytics/staff', days: 60 }} />
        </Card>
      )}

      {d.overtime.length > 0 && (
        <Card title="People working a lot of overtime" aside={<strong>{cur(t.overtime_12m)} overtime in 12 months</strong>}>
          <p className="muted small">Overtime over 20% of base pay. Steady overtime can cost more than another hire, and it wears people out.</p>
          <div className="table-wrap"><table className="table">
            <tbody>{d.overtime.map((r) => <tr key={r.person}><td>{r.person}<div className="muted small">{r.title || 'No job title'}</div></td><td className="num">{cur(r.overtime)}</td><td className="num">{r.pct}% of base pay</td></tr>)}</tbody>
          </table></div>
          <AddToPlan item={{ report: 'staff', fkey: 'overtime', title: 'Bring steady overtime down', why: `${cur(t.overtime_12m)} overtime paid in 12 months.`, steps: ['Check whether one more hire costs less than the overtime', 'Spread work across the team', 'Approve overtime in advance'], impact: t.overtime_12m, link: '/dashboard/analytics/staff', days: 60 }} />
        </Card>
      )}

      {d.outliers.length > 0 && (
        <Card title="Pay out of line with the same job">
          <p className="muted small">People paid 25% or more above or below the middle pay for their job title (titles held by 3+ people). There may be good reasons, such as experience; check each one is deliberate.</p>
          <div className="table-wrap"><table className="table">
            <thead><tr><th>Person</th><th className="num">A month</th><th className="num">Middle for the job</th><th className="num">Difference</th></tr></thead>
            <tbody>{d.outliers.map((r) => <tr key={r.person}><td>{r.person}<div className="muted small">{r.title}</div></td><td className="num">{cur(r.monthly)}</td><td className="num">{cur(r.middle)}</td><td className="num">{r.diff_pct > 0 ? '+' : ''}{r.diff_pct}%</td></tr>)}</tbody>
          </table></div>
          <AddToPlan item={{ report: 'staff', fkey: 'pay_outliers', title: 'Check pay that is out of line with the same job', steps: d.outliers.map((r) => `${r.person} (${r.title}): ${r.diff_pct > 0 ? '+' : ''}${r.diff_pct}% against the middle`), link: '/dashboard/analytics/staff', days: 60 }} />
        </Card>
      )}

      <Card title="Turnover">
        <p>{t.leavers_12m} {t.leavers_12m === 1 ? 'person' : 'people'} left in the last 12 months{t.turnover_pct !== null ? `: ${t.turnover_pct}% of the average team` : ''}.</p>
      </Card>

      {gapCount > 0 && (
        <Card title="Missing HR details" aside={<span className="muted small">Fill these in for a full picture</span>}>
          <ul className="small">
            {d.gaps.no_department.length > 0 && <li><strong>No department:</strong> {names(d.gaps.no_department)}</li>}
            {d.gaps.no_manager.length > 0 && <li><strong>No manager:</strong> {names(d.gaps.no_manager)}</li>}
            {d.gaps.no_pay.length > 0 && <li><strong>No pay details:</strong> {names(d.gaps.no_pay)}</li>}
          </ul>
        </Card>
      )}

      <p className="muted small">As of {d.as_of}, in {d.base}. Cost per person is their latest approved pay run (gross pay plus employer contributions and benefits), turned into a monthly figure; people with no pay run use their pay profile.
        {' '}<Link href="/dashboard/analytics/customer-profit" className="no-print">Profit by customer</Link> · <Link href="/dashboard/analytics/toolkit?f=seven_s" className="no-print">McKinsey 7S</Link></p>
    </>
  );
}

type Department = Result['departments'][number];

// Pay cost by department, sortable by any column
function DepartmentTable({ rows, cur }: { rows: Department[]; cur: (v: number | null | undefined) => string }) {
  const { sorted, sort, toggle } = useSort<Department>(rows, (r, k) => r[k as keyof Department]);
  if (rows.length === 0) return <EmptyState compact icon="groups" title="No departments yet" line="Give people a department in People to see cost by team." />;
  return (
    <div className="table-wrap">
      <table className="table">
        <thead>
          <tr>
            <SortTh sortKey="department" sort={sort} onSort={toggle}>Department</SortTh>
            <SortTh sortKey="people" sort={sort} onSort={toggle} numeric>People</SortTh>
            <SortTh sortKey="monthly" sort={sort} onSort={toggle} numeric>A month</SortTh>
            <SortTh sortKey="average" sort={sort} onSort={toggle} numeric>Average each</SortTh>
            <SortTh sortKey="share" sort={sort} onSort={toggle} numeric>Share</SortTh>
          </tr>
        </thead>
        <tbody>
          {sorted.map((r) => (
            <tr key={r.department}><td>{r.department}</td><td className="num">{r.people.toLocaleString()}</td><td className="num">{cur(r.monthly)}</td>
              <td className="num">{r.average === null ? '—' : cur(r.average)}</td><td className="num">{r.share ?? 0}%</td></tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

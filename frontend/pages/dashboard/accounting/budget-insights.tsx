import { useCallback, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { Tabs, useAction } from '@/components/IndustryKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';

// Suggestions to fix this year's budget (rules on the closed months) and a drill-down from a budget line to its entries.
export default function BudgetInsights() {
  return <AppShell><InsightsApp /></AppShell>;
}

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const KIND: Record<string, string> = { trim: 'Budget too high', raise: 'Keeps going over', revenue: 'Income below plan', unbudgeted: 'Not budgeted' };

function InsightsApp() {
  const [tab, setTab] = useState<'suggest' | 'drill'>('suggest');
  const [drillAccount, setDrillAccount] = useState<{ id: string; label: string } | null>(null);
  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Budget check-up" line="Where this year’s budget no longer fits what is really happening, and the entries behind every number." />
      <Tabs value={tab} onChange={setTab} options={[['suggest', 'Suggestions'], ['drill', 'Drill down']]} />
      {tab === 'suggest'
        ? <Suggestions onDrill={(a) => { setDrillAccount(a); setTab('drill'); }} />
        : <Drill initial={drillAccount} />}
    </div>
  );
}

function Suggestions({ onDrill }: { onDrill: (a: { id: string; label: string }) => void }) {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const reload = useCallback(async () => {
    try { setData(await rpc('analytics', 'budget_suggestions')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { reload(); }, [reload]);
  const { busy, act } = useAction(reload);

  if (error) return <ErrorNotice title="Suggestions didn’t load" message={error} onRetry={reload} />;
  if (!data) return <SkeletonTable rows={4} columns={5} />;
  if (data.note || data.rows.length === 0) {
    return <div className="card"><EmptyState icon="analytics" title={data.note ? 'Too early in the year' : 'The budget fits'} line={data.note || 'No account has been far from its budget for 3 or more closed months.'} /></div>;
  }
  const apply = async (r: any) => {
    const ok = await confirmDialog(`Set ${r.code} ${r.name} to ${money(r.suggested)} a month from ${MONTHS[data.from_month - 1]} to Dec ${data.year}?`);
    if (ok) act(() => rpc('analytics', 'budget_suggestion_apply', { p_account: r.account_id, p_amount: Number(r.suggested) }), 'Budget updated');
  };
  return (
    <div className="card table-wrap">
      <h2>{data.rows.length} suggestion{data.rows.length === 1 ? '' : 's'} for {data.year}</h2>
      <p className="muted small">Rules on the closed months of this year. Applying changes only the months after this one.</p>
      <table>
        <thead><tr><th>Account</th><th>What we see</th><th className="num">Budget a month</th><th className="num">Actual a month</th><th className="num">Suggested</th><th>Why?</th><th /></tr></thead>
        <tbody>{data.rows.map((r: any) => (
          <tr key={r.account_id}>
            <td>{r.code} {r.name}</td><td>{KIND[r.kind] || r.kind}</td>
            <td className="num">{money(r.avg_budget)}</td><td className="num">{money(r.avg_actual)}</td>
            <td className="num"><strong>{money(r.suggested)}</strong>
              <div className="muted small">{Number(r.yearly_effect) >= 0 ? '+' : ''}{money(r.yearly_effect)} rest of year</div></td>
            <td className="small">{r.why}</td>
            <td><span className="row" style={{ gap: 6 }}>
              <button className="small ghost" onClick={() => onDrill({ id: r.account_id, label: `${r.code} ${r.name}` })}>Look closer</button>
              {data.can_apply && r.kind !== 'revenue' && <button className="small" disabled={busy} onClick={() => apply(r)}>Apply</button>}
            </span></td>
          </tr>
        ))}</tbody>
      </table>
    </div>
  );
}

function Drill({ initial }: { initial: { id: string; label: string } | null }) {
  const [accounts, setAccounts] = useState<any[]>([]);
  const [account, setAccount] = useState(initial?.id || '');
  const [year, setYear] = useState(Number(today().slice(0, 4)));
  const [month, setMonth] = useState<number | null>(null);
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    rpc('accounting', 'budget_requests_list').then((d: any) => setAccounts(d.accounts || [])).catch((err) => setError(err.message));
  }, []);
  const load = useCallback(async () => {
    if (!account) return setData(null);
    try { setData(await rpc('analytics', 'budget_drill', { p_account: account, p_year: year, p_month: month })); setError(''); } catch (err: any) { setError(err.message); }
  }, [account, year, month]);
  useEffect(() => { load(); }, [load]);

  return (
    <>
      <div className="report-filters">
        <label>Account
          <select value={account} onChange={(e) => { setAccount(e.target.value); setMonth(null); }}>
            <option value="">Choose…</option>
            {initial && !accounts.some((a) => a.id === initial.id) && <option value={initial.id}>{initial.label}</option>}
            {accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
          </select>
        </label>
        <label>Year<input type="number" min="2000" max="2100" value={year} onChange={(e) => { setYear(Number(e.target.value)); setMonth(null); }} /></label>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!account ? <div className="card"><EmptyState icon="analytics" title="Pick an account" line="See its budget and actual month by month, then open any month to see the entries behind it." /></div>
        : !data ? <SkeletonTable rows={6} columns={4} /> : (
          <>
            <div className="card table-wrap">
              <h2>{data.account.code} {data.account.name} in {data.year}</h2>
              <table>
                <thead><tr><th>Month</th><th className="num">Budget</th><th className="num">Actual</th><th className="num">Difference</th><th /></tr></thead>
                <tbody>{data.months.map((m: any) => {
                  const diff = data.account.type === 'revenue' ? Number(m.actual) - Number(m.budget) : Number(m.budget) - Number(m.actual);
                  return <tr key={m.month} aria-selected={month === m.month}>
                    <td>{MONTHS[m.month - 1]}</td><td className="num">{money(m.budget)}</td><td className="num">{money(m.actual)}</td>
                    <td className="num" style={{ color: diff < 0 ? 'var(--danger, #b42318)' : undefined }}>{money(diff)}</td>
                    <td><button className="small ghost" onClick={() => setMonth(month === m.month ? null : m.month)}>{month === m.month ? 'Close' : 'Entries'}</button></td>
                  </tr>;
                })}</tbody>
              </table>
              <p className="muted small">Difference: a minus means worse than budget.</p>
            </div>
            {month && (
              <div className="card table-wrap">
                <h2>{MONTHS[month - 1]} {data.year}: what makes up the actual</h2>
                {data.departments.length > 0 && (
                  <div className="row" style={{ gap: 12, flexWrap: 'wrap' }}>
                    {data.departments.map((d: any) => <span key={d.department} className="small">{d.department}: <b>{money(d.amount)}</b></span>)}
                  </div>
                )}
                {data.entries.length === 0 ? <EmptyState compact icon="analytics" title="Nothing posted this month" line="No entries hit this account in this month." /> : (
                  <table>
                    <thead><tr><th>Date</th><th>#</th><th>What</th><th>From</th><th>Department</th><th className="num">Amount</th></tr></thead>
                    <tbody>{data.entries.map((e: any, i: number) => <tr key={`${e.entry_id}-${i}`}><td>{formatDate(e.date)}</td><td>{e.number}</td><td>{e.memo}</td>
                      <td className="small">{e.source}</td><td className="small">{e.department || '–'}</td><td className="num">{money(e.amount)}</td></tr>)}</tbody>
                  </table>
                )}
              </div>
            )}
          </>
        )}
    </>
  );
}

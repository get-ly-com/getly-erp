import { createContext, useContext, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/accounting.module.css';
import {
  PageHead, Statement, StatementEmpty, StatementHeading, StatementLine, StatementSpacer, StatementTotal, StatusPill, styles
} from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import { downloadCsv } from '@/components/ShopViews';
import AgedDetail from '@/components/AgedDetail';
import Skeleton from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { api, formatDate, today } from '@/lib/api';
import { TreeAccount, costOfSalesCodes, treeRows } from '@/lib/accountTree';
import { Compare, Preset, comparisonDate, comparisonRange, mergeRows, presetRange } from '@/lib/reportPeriods';

const REPORTS = [
  { id: 'profit-and-loss', name: 'Profit and loss', dates: 'range' },
  { id: 'balance-sheet', name: 'Balance sheet', dates: 'single' },
  { id: 'cash-flow', name: 'Cash flow', dates: 'range' },
  { id: 'aged/receivable', name: 'Aged receivables', dates: 'none' },
  { id: 'aged/payable', name: 'Aged payables', dates: 'none' },
  { id: 'tax', name: 'Tax summary', dates: 'range' },
  { id: 'cost-centers', name: 'By cost center', dates: 'range' }
];

const PRESETS: [Preset, string][] = [
  ['this_month', 'This month'], ['last_month', 'Last month'], ['this_quarter', 'This quarter'],
  ['last_quarter', 'Last quarter'], ['this_year', 'This year'], ['last_year', 'Last year']
];
const COMPARABLE = ['profit-and-loss', 'balance-sheet', 'cash-flow'];

export default function Reports() {
  return <AppShell><ReportsApp /></AppShell>;
}

function ReportsApp() {
  const [reportId, setReportId] = useState(REPORTS[0].id);
  const [from, setFrom] = useState(`${today().slice(0, 4)}-01-01`);
  const [to, setTo] = useState(today());
  const [asOf, setAsOf] = useState(today());
  const [company, setCompany] = useState('');
  const [basis, setBasis] = useState<'accrual' | 'cash'>('accrual');
  const [loaded, setLoaded] = useState<{ path: string; data: any } | null>(null);
  const [error, setError] = useState('');
  const [attempt, setAttempt] = useState(0);
  const [compare, setCompare] = useState<Compare>('none');
  const [prior, setPrior] = useState<{ path: string; data: any } | null>(null);
  const [accounts, setAccounts] = useState<TreeAccount[]>([]);
  const [detail, setDetail] = useState(false);

  const report = REPORTS.find(({ id }) => id === reportId)!;
  const query = report.dates === 'range' ? `?from=${from}&to=${to}` : report.dates === 'single' ? `?as_of=${asOf}` : '';
  const cashBasis = reportId === 'profit-and-loss' && basis === 'cash';
  const path = `/api/accounting/reports/${reportId}${query}${cashBasis ? '&basis=cash' : ''}`;

  const comparing = COMPARABLE.includes(reportId) && compare !== 'none';
  let priorPath = '';
  let priorLabel = '';
  if (comparing && report.dates === 'range') {
    const range = comparisonRange(from, to, compare);
    priorPath = `/api/accounting/reports/${reportId}?from=${range.from}&to=${range.to}${cashBasis ? '&basis=cash' : ''}`;
    priorLabel = `${formatDate(range.from)} to ${formatDate(range.to)}`;
  } else if (comparing) {
    const date = comparisonDate(asOf, compare);
    priorPath = `/api/accounting/reports/${reportId}?as_of=${date}`;
    priorLabel = formatDate(date);
  }

  // Each report has its own shape, so only draw data fetched for the one on screen
  const before = priorPath && prior?.path === priorPath ? prior.data : null;
  const data = loaded?.path === path && (!priorPath || before) ? loaded.data : null;

  useEffect(() => {
    api.get('/api/me').then((me) => setCompany(me.tenant.name)).catch((err) => setError(err.message));
  }, []);

  // Only for showing sub-accounts under their parent; without it the reports list accounts one by one
  useEffect(() => {
    api.get('/api/accounting/accounts').then(setAccounts).catch(() => setAccounts([]));
  }, []);

  useEffect(() => {
    let current = true;
    api.get(path)
      .then((result) => {
        if (current) {
          setLoaded({ path, data: result });
          setError('');
        }
      })
      .catch((err) => current && setError(err.message));
    return () => {
      current = false;
    };
  }, [path, attempt]);

  useEffect(() => {
    if (!priorPath) return;
    let current = true;
    api.get(priorPath)
      .then((result) => current && setPrior({ path: priorPath, data: result }))
      .catch((err) => current && setError(err.message));
    return () => {
      current = false;
    };
  }, [priorPath, attempt]);

  const exportCsv = () => {
    // Money cells carry the raw number, so a spreadsheet can add them up
    const rows = Array.from(document.querySelectorAll<HTMLTableRowElement>('[data-report] tr'))
      .map((row) => Array.from(row.cells).map((cell) => (cell.dataset.value !== undefined
        ? Number(cell.dataset.value)
        : Array.from((cell.querySelector('a') || cell).childNodes).map((node) => node.textContent).join(' ').trim())))
      .filter((row) => row.some((cell) => cell !== ''));
    if (!rows.length) return;
    const [header, ...body] = rows;
    downloadCsv(`${reportId.replace('/', '-')}-${report.dates === 'range' ? `${from}-to-${to}` : report.dates === 'single' ? asOf : today()}.csv`, header.map(String), body);
  };

  const period = report.dates === 'range'
    ? `${formatDate(from)} to ${formatDate(to)}`
    : report.dates === 'single' ? `As of ${formatDate(asOf)}` : `As of ${formatDate(today())}`;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead className="no-print" title="Reports" line="Your financial statements, ready to print or share with your accountant.">
        <button className="always" disabled={!data} onClick={exportCsv}>Export CSV</button>
        <button className="primary always" onClick={() => window.print()}>Print or save as PDF</button>
      </PageHead>

      <div className="tabs no-print" aria-label="Choose a report">
        {REPORTS.map(({ id, name }) => (
          <button key={id} className={id === reportId ? 'active' : ''} aria-pressed={id === reportId} onClick={() => setReportId(id)}>{name}</button>
        ))}
      </div>

      {report.dates !== 'none' && (
        <div className="report-filters no-print">
          {report.dates === 'range' ? (
            <>
              <label>Period
                <select
                  value={PRESETS.find(([id]) => { const r = presetRange(id, today()); return r.from === from && r.to === to; })?.[0] || ''}
                  onChange={(e) => {
                    if (!e.target.value) return;
                    const range = presetRange(e.target.value as Preset, today());
                    setFrom(range.from);
                    setTo(range.to);
                  }}
                >
                  <option value="">Custom dates</option>
                  {PRESETS.map(([id, name]) => <option key={id} value={id}>{name}</option>)}
                </select>
              </label>
              <label>From<input type="date" value={from} onChange={(e) => e.target.value && setFrom(e.target.value)} /></label>
              <label>To<input type="date" value={to} onChange={(e) => e.target.value && setTo(e.target.value)} /></label>
            </>
          ) : (
            <label>As of<input type="date" value={asOf} onChange={(e) => e.target.value && setAsOf(e.target.value)} /></label>
          )}
          {COMPARABLE.includes(reportId) && (
            <label>Compare with
              <select value={compare} onChange={(e) => setCompare(e.target.value as Compare)}>
                <option value="none">Nothing</option>
                <option value="previous">{report.dates === 'single' ? 'Previous month end' : 'Previous period'}</option>
                <option value="last_year">Last year</option>
              </select>
            </label>
          )}
          {reportId === 'profit-and-loss' && (
            <label>Basis
              <select value={basis} onChange={(e) => setBasis(e.target.value as 'accrual' | 'cash')}>
                <option value="accrual">Accrual (when invoiced and billed)</option>
                <option value="cash">Cash (when paid)</option>
              </select>
            </label>
          )}
        </div>
      )}

      {reportId.startsWith('aged') && (
        <div className="report-filters no-print">
          <Segmented label="How much to show" value={detail ? 'each' : 'totals'} onChange={(value) => setDetail(value === 'each')}
            options={[{ value: 'totals', label: reportId === 'aged/payable' ? 'By vendor' : 'By customer' }, { value: 'each', label: reportId === 'aged/payable' ? 'Each bill' : 'Each invoice' }]} />
        </div>
      )}

      <ErrorNotice title="This report didn’t load" message={error} onRetry={() => setAttempt((n) => n + 1)} />

      {reportId === 'balance-sheet' && data && !data.balanced && (
        <div className={`card ${k.attention} no-print`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul><li>The balance sheet is out of balance as of {formatDate(asOf)}. Assets don’t equal liabilities plus equity, so check the journal for one-sided or unbalanced entries before sharing it.</li></ul>
        </div>
      )}

      <div className="card table-wrap" aria-live="polite">
        <div className={styles.statementHead}>
          <div>
            <h2>{company ? `${company} · ` : ''}{report.name}{cashBasis && ' (cash basis)'}</h2>
            <p className="muted">{period}{priorLabel && `, compared with ${priorLabel}`}</p>
          </div>
          {reportId === 'balance-sheet' && data && (
            <StatusPill status={data.balanced ? 'paid' : 'overdue'} label={data.balanced ? 'In balance' : 'Out of balance'} />
          )}
        </div>
        {cashBasis && <p className="muted">Sales and bills count when they are paid, in proportion to what was paid. Write-offs and credit notes move no money, so they are left out. Other entries, such as depreciation, count on their date.</p>}
        {!data ? (
          <div role="status" aria-label="Loading report" style={{ display: 'grid', gap: 10, paddingTop: 8 }}>
            {[42, 70, 64, 76, 50, 68, 58].map((width, index) => (
              <div key={index} style={{ display: 'flex', justifyContent: 'space-between', gap: 16, paddingLeft: index % 3 === 0 ? 0 : 28 }}>
                <Skeleton width={`${width}%`} height={index % 3 === 0 ? 11 : 13} />
                <Skeleton width={90} height={13} />
              </div>
            ))}
          </div>
        ) : (
          <div data-report>
            <Chart.Provider value={accounts}>
            <DrillPeriod.Provider value={cashBasis ? null : report.dates === 'range' ? { from, to } : { to: asOf }}>
            {reportId === 'profit-and-loss' && <ProfitAndLoss data={data} before={before} />}
            {reportId === 'balance-sheet' && <BalanceSheet data={data} before={before} />}
            {reportId === 'cash-flow' && <CashFlow data={data} before={before} />}
            </DrillPeriod.Provider>
            </Chart.Provider>
            {reportId.startsWith('aged') && (detail
              ? <AgedDetail key={reportId} payable={reportId === 'aged/payable'} />
              : <Aged data={data} payable={reportId === 'aged/payable'} />)}
            {reportId === 'tax' && <TaxSummary data={data} />}
            {reportId === 'cost-centers' && <ByCostCenter rows={data} />}
          </div>
        )}
      </div>
    </div>
  );
}

// Clicking an account line opens its ledger for the same period, so the total there matches the figure.
// Off (null) for cash-basis reports, where the accrual ledger would not tie out.
type Period = { from?: string; to?: string } | null;
const DrillPeriod = createContext<Period>(null);
const Chart = createContext<TreeAccount[]>([]);
const ledgerLink = (row: any, period: Period) => {
  if (!row.account_id || !period) return undefined;
  const q = new URLSearchParams({ account: row.account_id });
  if (period.from) q.set('from', period.from);
  if (period.to) q.set('to', period.to);
  return `/dashboard/accounting/ledger?${q.toString()}`;
};

// With a comparison every money row reads: this period, the other period, the change
const cells = (before: any, now: unknown, then: unknown) =>
  before ? [Number(now), Number(then), Math.round((Number(now) - Number(then)) * 100) / 100] : [Number(now)];
const columnsFor = (before: any) => (before ? ['', 'This period', 'Compared', 'Change'] : ['', 'Amount']);

function AccountRows({ rows, previous, empty }: { rows: any[]; previous?: any[]; empty?: string }) {
  const period = useContext(DrillPeriod);
  const accounts = useContext(Chart);
  const shown = previous ? mergeRows(rows, previous) : rows;
  if (!shown.length) return <StatementEmpty text={empty || 'Nothing in this period'} span={previous ? 4 : 2} />;
  return (
    <>
      {treeRows(shown, accounts).map(({ kind, depth, row }) => (kind === 'total' ? (
        <StatementTotal key={`total-${depth}-${row.name}`} depth={depth} label={row.name} values={cells(previous, row.amount, row.previous)} />
      ) : (
        <StatementLine key={`${row.code || ''}-${row.name}`} depth={depth} code={row.account_id ? row.code : undefined} label={row.name}
          href={kind === 'line' ? ledgerLink(row, period) : undefined} values={kind === 'line' ? cells(previous, row.amount, row.previous) : []} />
      )))}
    </>
  );
}

function ProfitAndLoss({ data, before }: { data: any; before: any }) {
  const hasCostOfSales = Number(data.cost_of_sales) !== 0 || Number(before?.cost_of_sales || 0) !== 0;
  const span = before ? 4 : 2;
  const costCodes = costOfSalesCodes(useContext(Chart));
  const pick = (source: any, costOfSales: boolean) =>
    source?.expenses.filter(({ code }: any) => costCodes.has(code) === costOfSales);
  const total = (label: string, field: string, grand?: boolean) => (
    <StatementTotal grand={grand} label={label} values={cells(before, data[field], before?.[field])} />
  );
  return (
    <Statement columns={columnsFor(before)}>
      <StatementHeading title="Revenue" span={span} />
      <AccountRows rows={data.revenue} previous={before?.revenue} empty="No revenue in this period" />
      {total('Total revenue', 'total_revenue')}
      {hasCostOfSales && (
        <>
          <StatementHeading title="Cost of sales" span={span} />
          <AccountRows rows={pick(data, true)} previous={pick(before, true)} />
          {total('Gross profit', 'gross_profit')}
        </>
      )}
      <StatementHeading title="Expenses" span={span} />
      <AccountRows rows={hasCostOfSales ? pick(data, false) : data.expenses} previous={hasCostOfSales ? pick(before, false) : before?.expenses} empty="No expenses in this period" />
      {total('Total expenses', 'total_expenses')}
      <StatementSpacer span={span} />
      {total(Number(data.net_income) < 0 ? 'Net loss' : 'Net income', 'net_income', true)}
    </Statement>
  );
}

function BalanceSheet({ data, before }: { data: any; before: any }) {
  const span = before ? 4 : 2;
  const claims = (source: any) => Number(source?.total_liabilities || 0) + Number(source?.total_equity || 0);
  const total = (label: string, field: string, grand?: boolean) => (
    <StatementTotal grand={grand} label={label} values={cells(before, data[field], before?.[field])} />
  );
  return (
    <Statement columns={columnsFor(before)}>
      <StatementHeading title="Assets" span={span} />
      <AccountRows rows={data.assets} previous={before?.assets} empty="No assets" />
      {total('Total assets', 'total_assets', true)}
      <StatementSpacer span={span} />
      <StatementHeading title="Liabilities" span={span} />
      <AccountRows rows={data.liabilities} previous={before?.liabilities} empty="No liabilities" />
      {total('Total liabilities', 'total_liabilities')}
      <StatementHeading title="Equity" span={span} />
      <AccountRows rows={data.equity} previous={before?.equity} empty="No equity accounts" />
      <StatementLine label="Earnings to date" values={cells(before, data.earnings, before?.earnings)} />
      {total('Total equity', 'total_equity')}
      <StatementSpacer span={span} />
      <StatementTotal grand label="Total liabilities and equity" values={cells(before, claims(data), claims(before))} />
    </Statement>
  );
}

function CashFlow({ data, before }: { data: any; before: any }) {
  const span = before ? 4 : 2;
  const line = (label: string, field: string) => <StatementLine label={label} values={cells(before, data[field], before?.[field])} />;
  const total = (label: string, field: string, grand?: boolean) => (
    <StatementTotal grand={grand} label={label} values={cells(before, data[field], before?.[field])} />
  );
  return (
    <Statement columns={columnsFor(before)}>
      <StatementHeading title="Operating activities" span={span} />
      <AccountRows rows={data.operating} previous={before?.operating} empty="No operating cash movements" />
      {total('Cash from operations', 'total_operating')}
      <StatementHeading title="Investing activities" span={span} />
      <AccountRows rows={data.investing} previous={before?.investing} empty="No investing cash movements" />
      {total('Cash from investing', 'total_investing')}
      <StatementHeading title="Financing activities" span={span} />
      <AccountRows rows={data.financing} previous={before?.financing} empty="No financing cash movements" />
      {total('Cash from financing', 'total_financing')}
      <StatementHeading title="Cash" span={span} />
      {line('Opening cash', 'opening')}
      {line('Net change', 'net_change')}
      <StatementSpacer span={span} />
      {total('Closing cash', 'closing', true)}
    </Statement>
  );
}

function ByCostCenter({ rows }: { rows: any[] }) {
  const sum = (field: string) => rows.reduce((total, row) => total + Number(row[field] || 0), 0);
  return (
    <Statement columns={['Cost center', 'Revenue', 'Expenses', 'Net']}>
      {rows.length === 0 && <StatementEmpty text="No activity in this period" span={4} />}
      {rows.map((row) => (
        <StatementLine key={row.code} code={row.code} label={row.name} values={[row.revenue, row.expenses, row.net]} />
      ))}
      {rows.length > 0 && <StatementTotal grand label="Total" values={[sum('revenue'), sum('expenses'), sum('net')]} />}
    </Statement>
  );
}

function TaxSummary({ data }: { data: any }) {
  return (
    <Statement columns={['', 'Amount']}>
      <StatementHeading title="This period" />
      <StatementLine label="Tax collected on sales" values={[data.collected]} />
      <StatementLine label="Tax paid on purchases" values={[data.on_purchases]} />
      <StatementTotal label="Net tax for the period" values={[data.net]} />
      <StatementHeading title="Payments" />
      <StatementLine label="Paid to the tax office in the period" values={[data.paid]} />
      <StatementSpacer />
      <StatementTotal grand label="Tax owed at the end of the period" values={[data.balance]} />
    </Statement>
  );
}

function Aged({ data, payable }: { data: any; payable: boolean }) {
  const values = (row: any) => [row.not_due, row.days_1_30, row.days_31_60, row.days_61_90, row.days_over_90, row.total];

  return (
    <Statement columns={[payable ? 'Vendor' : 'Customer', 'Not due', '1 to 30 days', '31 to 60 days', '61 to 90 days', 'Over 90 days', 'Total']}>
      {data.rows.length === 0 && <StatementEmpty text={payable ? 'You owe nothing right now' : 'Nobody owes you anything right now'} span={7} />}
      {data.rows.map((row: any) => <StatementLine key={row.party_id} label={row.name} values={values(row)} blankZero />)}
      {data.rows.length > 0 && <StatementTotal grand label="Total" values={values(data.totals)} />}
    </Statement>
  );
}

import { useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead, styles } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import { Tabs, useAccountingData, useAction } from '@/components/IndustryKit';
import { SkeletonTable } from '@/components/Skeleton';
import { downloadCsv } from '@/lib/csv';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Statutory statements for public bodies in IPSAS and GASB layouts, from your own books.
export default function PublicStatements() {
  return <AppShell><StatementsApp /></AppShell>;
}

const LINE: Record<string, string> = {
  cash: 'Cash and cash equivalents', receivables: 'Receivables', inventories: 'Inventories', other_current_assets: 'Prepayments and other current assets',
  ppe: 'Property, plant and equipment', other_noncurrent_assets: 'Other non-current assets', payables: 'Payables and accruals', borrowings: 'Borrowings',
  other_liabilities: 'Other liabilities', net_assets: 'Net assets / equity', tax_revenue: 'Taxes and rates', transfers_revenue: 'Grants and transfers received',
  exchange_revenue: 'Fees, charges and sales', other_revenue: 'Interest and other revenue', employee_costs: 'Employee costs', supplies: 'Supplies and services',
  depreciation: 'Depreciation and amortisation', grants_paid: 'Grants and transfers paid', finance_costs: 'Finance costs', other_expenses: 'Other expenses'
};

function StatementsApp() {
  const [fy, setFy] = useState<number | null>(null);
  const { data, error, reload } = useAccountingData<any>('ps_statements', { p_fy: fy });
  const { busy, act } = useAction(reload);
  const [tab, setTab] = useState<'ipsas' | 'gasb' | 'budget' | 'mapping'>('ipsas');

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Statements didn’t load" message={error} onRetry={reload} /> : <SkeletonTable rows={8} columns={2} />}</div>;
  const L = (k: string) => data.lines[k] || { closing: 0, movement: 0 };
  const row = (label: string, value: number, strong = false) => <tr key={label}>{strong ? <><th>{label}</th><th className="num">{money(value)}</th></> : <><td>{label}</td><td className="num">{money(value)}</td></>}</tr>;
  const assetLines = ['cash', 'receivables', 'inventories', 'other_current_assets', 'ppe', 'other_noncurrent_assets'];
  const liabLines = ['payables', 'borrowings', 'other_liabilities'];
  const revLines = ['tax_revenue', 'transfers_revenue', 'exchange_revenue', 'other_revenue'];
  const expLines = ['employee_costs', 'supplies', 'depreciation', 'grants_paid', 'finance_costs', 'other_expenses'];
  const t = data.totals; const g = data.gasb;
  const unrestricted = t.net_assets - (g.capital_assets - g.capital_debt) - g.restricted;
  const cfBy = (a: string) => data.cash_flow.filter((x: any) => x.activity === a);
  const outOfBalance = Math.abs(Number(t.assets) - Number(t.liabilities) - Number(t.net_assets)) >= 0.005;
  const overBudget = data.budget_vs_actual.filter((b: any) => Number(b.final) > 0 && Number(b.actual) > Number(b.final));

  const exportAll = () => {
    const rows: (string | number)[][] = [['Statement', 'Line', 'Amount']];
    assetLines.forEach((k) => rows.push(['Financial position', LINE[k], L(k).closing]));
    liabLines.forEach((k) => rows.push(['Financial position', LINE[k], -L(k).closing]));
    rows.push(['Financial position', 'Net assets', t.net_assets]);
    revLines.forEach((k) => rows.push(['Financial performance', LINE[k], -L(k).movement]));
    expLines.forEach((k) => rows.push(['Financial performance', LINE[k], L(k).movement]));
    rows.push(['Financial performance', 'Surplus / (deficit)', t.surplus]);
    data.cash_flow.forEach((c: any) => rows.push(['Cash flow', `${c.activity} ${c.direction}: ${LINE[c.line] || c.line}`, c.amount]));
    data.budget_vs_actual.forEach((b: any) => rows.push(['Budget vs actual', `${b.fund} ${b.account} (final ${b.final}, actual ${b.actual})`, b.difference]));
    downloadCsv(`statements-${data.fiscal_year}.csv`, rows);
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Statutory statements" line={`${data.organisation} · fiscal year ${data.fiscal_year} (${formatDate(data.from)} to ${formatDate(data.to)}). Prepared from your books as the basis for the audited statements.`}>
        <label className="small">Fiscal year <input type="number" value={fy ?? data.fiscal_year} onChange={(e) => setFy(Number(e.target.value))} style={{ width: 90 }} /></label>
        <button onClick={exportAll}>Download CSV</button>
      </PageHead>
      {(outOfBalance || overBudget.length > 0) && (
        <div className={`card ${styles.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {outOfBalance && <li>Assets less liabilities ({money(Number(t.assets) - Number(t.liabilities))}) don’t equal net assets ({money(t.net_assets)}). Check the account lines.</li>}
            {overBudget.length > 0 && <li>{overBudget.length} {overBudget.length === 1 ? 'appropriation is' : 'appropriations are'} over the final budget. <button type="button" className="small" onClick={() => setTab('budget')}>See budget vs actual</button></li>}
          </ul>
        </div>
      )}
      <Tabs value={tab} onChange={setTab} options={[['ipsas', 'IPSAS'], ['gasb', 'GASB'], ['budget', 'Budget vs actual (IPSAS 24)'], ['mapping', 'Account lines']]} />

      {tab === 'ipsas' && <>
        <div className="card"><h2>Statement of financial position</h2><table><tbody>
          {assetLines.map((k) => row(LINE[k], L(k).closing))}{row('Total assets', t.assets, true)}
          {liabLines.map((k) => row(LINE[k], -L(k).closing))}{row('Total liabilities', t.liabilities, true)}
          {row('Net assets', t.net_assets, true)}</tbody></table></div>
        <div className="card"><h2>Statement of financial performance</h2><table><tbody>
          <tr><th colSpan={2}>Revenue from non-exchange transactions</th></tr>{['tax_revenue', 'transfers_revenue'].map((k) => row(LINE[k], -L(k).movement))}
          <tr><th colSpan={2}>Revenue from exchange transactions</th></tr>{['exchange_revenue', 'other_revenue'].map((k) => row(LINE[k], -L(k).movement))}
          {row('Total revenue', t.revenue, true)}{expLines.map((k) => row(LINE[k], L(k).movement))}{row('Total expenses', t.expenses, true)}
          {row('Surplus / (deficit) for the year', t.surplus, true)}</tbody></table></div>
        <div className="card"><h2>Statement of changes in net assets</h2><table><tbody>
          {row('Net assets at the start of the year', t.opening_net_assets)}{row('Surplus / (deficit)', t.surplus)}{row('Other movements in equity', t.other_equity_movements)}
          {row('Net assets at the end of the year', t.net_assets, true)}</tbody></table></div>
        <div className="card"><h2>Cash flow statement (direct method)</h2><table><tbody>
          {['operating', 'investing', 'financing', 'transfers between cash accounts'].map((a) => cfBy(a).length > 0 && [
            <tr key={a}><th colSpan={2}>{a[0].toUpperCase() + a.slice(1)} activities</th></tr>,
            ...cfBy(a).map((c: any) => row(`${c.direction === 'receipts' ? 'Receipts' : 'Payments'}: ${LINE[c.line] || c.line}`, c.amount)),
            row(`Net ${a}`, cfBy(a).reduce((n: number, c: any) => n + Number(c.amount), 0), true)])}
          {row('Cash at the start of the year', data.cash_opening)}{row('Cash at the end of the year', data.cash_closing, true)}</tbody></table></div>
      </>}

      {tab === 'gasb' && <>
        <div className="card"><h2>Statement of net position</h2><table><tbody>
          {row('Total assets', t.assets)}{row('Total liabilities', t.liabilities)}
          {row('Net investment in capital assets', g.capital_assets - g.capital_debt)}{row('Restricted', g.restricted)}{row('Unrestricted', unrestricted)}
          {row('Total net position', t.net_assets, true)}</tbody></table></div>
        <div className="card table-wrap"><h2>Statement of activities</h2>
          <table><thead><tr><th>Function / fund</th><th className="num">Expenses</th><th className="num">Charges for services</th><th className="num">Grants and contributions</th><th className="num">Net (expense) revenue</th></tr></thead>
            <tbody>{g.activities.map((a: any) => <tr key={a.function}><td>{a.function}</td><td className="num">{money(a.expenses)}</td><td className="num">{money(a.charges_for_services)}</td><td className="num">{money(a.grants_and_contributions)}</td><td className="num">{money(a.net)}</td></tr>)}
              <tr><td>General revenues (taxes, interest, other)</td><td /><td /><td /><td className="num">{money(g.general_revenues)}</td></tr></tbody></table></div>
        <div className="card table-wrap"><h2>Governmental funds</h2>
          <table><thead><tr><th>Fund</th><th className="num">Revenues</th><th className="num">Expenditures</th><th className="num">Fund balance</th></tr></thead>
            <tbody>{g.funds.map((f: any) => <tr key={f.fund}><td>{f.fund}<div className="muted small">{f.kind}</div></td><td className="num">{money(f.revenues)}</td><td className="num">{money(f.expenditures)}</td><td className="num">{money(f.fund_balance)}</td></tr>)}</tbody></table></div>
      </>}

      {tab === 'budget' && (
        <div className="card table-wrap">
          {data.budget_vs_actual.length === 0 ? <EmptyState compact icon="accounting" title="No appropriations for this year" line="Budget lines for public funds show here against actual spend." /> : (
          <table className={styles.collapse}><thead><tr><th>Fund</th><th>Account</th><th className={`num ${styles.lo}`}>Original budget</th><th className="num">Final budget</th><th className="num">Actual</th><th className="num">Difference</th></tr></thead>
            <tbody>{data.budget_vs_actual.map((b: any, i: number) => <tr key={i}><td>{b.fund}</td><td>{b.account}</td><td className={`num ${styles.lo}`}>{money(b.original)}</td><td className="num">{money(b.final)}</td><td className="num">{money(b.actual)}</td><td className="num">{money(b.difference)}{Number(b.final) > 0 && Number(b.actual) > Number(b.final) && <> <span className="badge overdue">Over</span></>}</td></tr>)}</tbody></table>
          )}
        </div>
      )}

      {tab === 'mapping' && (
        <div className="card table-wrap">
          <p className="muted small">Each account sits on one statement line. A line is guessed from the account’s type and name; change any you disagree with.</p>
          <table><thead><tr><th>Account</th><th className="num">Balance</th><th>Line</th></tr></thead>
            <tbody>{data.accounts.filter((a: any) => Number(a.closing) !== 0 || Number(a.movement) !== 0).map((a: any) => (
              <tr key={a.account_id}><td>{a.code} {a.name}</td><td className="num">{money(a.closing)}</td>
                <td><select aria-label={`Statement line for ${a.code} ${a.name}`} value={a.line} disabled={!data.can_edit || busy} onChange={(e) => act(() => rpc('accounting', 'ps_stmt_map_save', { p_rows: [{ account_id: a.account_id, line: e.target.value }] }), 'Line changed')}>
                  {Object.entries(LINE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></td></tr>
            ))}</tbody></table>
        </div>
      )}
    </div>
  );
}

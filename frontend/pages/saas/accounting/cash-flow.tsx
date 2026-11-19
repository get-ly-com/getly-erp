import { useCallback, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function CashFlowPage() {
  return <AppShell><CashFlow /></AppShell>;
}

type Line = { key: string; section: string; label: string; amount: number };
type Account = { code: string; name: string; type: string; debits: number; credits: number;
  debit_line: string; credit_line: string; overridden: boolean };
type Statement = {
  from: string; to: string; currency: string; lines: Line[];
  operating: number; investing: number; financing: number; net_change: number;
  opening_cash: number; closing_cash: number; reconciliation_difference: number;
  non_cash: { new_leases: number; rou_assets: number; lease_liabilities: number };
  accounts: Account[]; line_options: { key: string; label: string; section: string }[];
};
type Week = { week: number; start: string; end: string; opening: number; receipts: number; recurring: number;
  payables: number; leases: number; payroll: number; manual: number; net: number; closing: number };
type Forecast = { start: string; end: string; currency: string; opening_cash: number; payroll_estimate: number;
  weeks: Week[]; lowest: { week: number; start: string; closing: number } | null;
  adjustments: { id: string; on_date: string; description: string; amount: number }[] };

const SECTIONS: { key: string; title: string; total: keyof Statement }[] = [
  { key: 'operating', title: 'Cash flows from operating activities', total: 'operating' },
  { key: 'investing', title: 'Cash flows from investing activities', total: 'investing' },
  { key: 'financing', title: 'Cash flows from financing activities', total: 'financing' }
];

function yearStart() {
  return `${today().slice(0, 4)}-01-01`;
}

function CashFlow() {
  const [tab, setTab] = useState<'statement' | 'forecast'>('statement');
  return (
    <div className="stack">
      <AccountingNav />
      <div className="row">
        <button className={tab === 'statement' ? 'primary' : ''} onClick={() => setTab('statement')}>Statement of cash flows</button>
        <button className={tab === 'forecast' ? 'primary' : ''} onClick={() => setTab('forecast')}>13-week cash forecast</button>
      </div>
      {tab === 'statement' ? <StatementView /> : <ForecastView />}
    </div>
  );
}

function StatementView() {
  const [from, setFrom] = useState(yearStart());
  const [to, setTo] = useState(today());
  const [data, setData] = useState<Statement | null>(null);
  const [error, setError] = useState('');
  const [showMap, setShowMap] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc<Statement>('accounting', 'cash_flow_statement', { p_from: from, p_to: to }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [from, to]);

  useEffect(() => { load(); }, [load]);

  const saveMap = (code: string, debitLine: string, creditLine: string) => run(async () => {
    try {
      await rpc('accounting', 'save_cash_flow_mapping', { p_code: code, p_debit_line: debitLine, p_credit_line: creditLine });
      toast.success('Classification saved');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const resetMap = (code: string) => run(async () => {
    try {
      await rpc('accounting', 'save_cash_flow_mapping', { p_code: code, p_debit_line: '', p_credit_line: '' });
      toast.success('Reset to default');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <div className="stack">
      <div className="card row">
        <label>From <input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
        <label>To <input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
        <button onClick={() => window.print()}>Print</button>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!data ? <SkeletonTable rows={10} columns={2} /> : (
        <>
          <div className="card">
            <h2>Statement of cash flows</h2>
            <p className="muted">{formatDate(data.from)} to {formatDate(data.to)} · {data.currency} · indirect method (IAS 7)</p>
            <table>
              <tbody>
                {SECTIONS.map((s) => (
                  <SectionRows key={s.key} title={s.title}
                    lines={data.lines.filter((l) => l.section === s.key && (Number(l.amount) !== 0 || l.key === 'pbt'))}
                    total={Number(data[s.total])} />
                ))}
                <tr><td><strong>Net increase / (decrease) in cash</strong></td><td className="num"><strong>{money(data.net_change)}</strong></td></tr>
                <tr><td>Cash at the start of the period</td><td className="num">{money(data.opening_cash)}</td></tr>
                <tr><td><strong>Cash at the end of the period</strong></td><td className="num"><strong>{money(data.opening_cash + Number(data.net_change))}</strong></td></tr>
                <tr><td>Cash per ledger at the end of the period</td><td className="num">{money(data.closing_cash)}</td></tr>
                <tr>
                  <td>Reconciliation difference</td>
                  <td className="num" style={{ color: Number(data.reconciliation_difference) === 0 ? undefined : 'crimson' }}>
                    {money(data.reconciliation_difference)}{Number(data.reconciliation_difference) === 0 ? ' (balanced)' : ''}
                  </td>
                </tr>
              </tbody>
            </table>
          </div>

          <div className="card">
            <h3>Non-cash investing and financing transactions</h3>
            {data.non_cash.new_leases === 0 ? <p className="muted">No new leases in this period.</p> : (
              <p>{data.non_cash.new_leases} new lease(s) recognised: right-of-use assets of {money(data.non_cash.rou_assets)} and
                lease liabilities of {money(data.non_cash.lease_liabilities)}. These did not involve cash and are excluded from investing and financing.</p>
            )}
          </div>

          <div className="card">
            <div className="row">
              <h3>How accounts are classified</h3>
              <button onClick={() => setShowMap(!showMap)}>{showMap ? 'Hide' : 'Show'}</button>
            </div>
            {showMap && (
              <>
                <p className="muted">Every account other than cash goes to a line. Increases (debits) and decreases (credits) can go to different lines,
                  for example fixed asset purchases versus disposals.</p>
                <table>
                  <thead><tr><th>Account</th><th className="num">Debits</th><th className="num">Credits</th><th>Debits go to</th><th>Credits go to</th><th /></tr></thead>
                  <tbody>
                    {data.accounts.map((a) => (
                      <tr key={a.code}>
                        <td>{a.code} {a.name}</td>
                        <td className="num">{money(a.debits)}</td>
                        <td className="num">{money(a.credits)}</td>
                        <td>
                          <select value={a.debit_line} disabled={busy} onChange={(e) => saveMap(a.code, e.target.value, a.credit_line)}>
                            {data.line_options.map((o) => <option key={o.key} value={o.key}>{o.label}</option>)}
                          </select>
                        </td>
                        <td>
                          <select value={a.credit_line} disabled={busy} onChange={(e) => saveMap(a.code, a.debit_line, e.target.value)}>
                            {data.line_options.map((o) => <option key={o.key} value={o.key}>{o.label}</option>)}
                          </select>
                        </td>
                        <td>{a.overridden && <button disabled={busy} onClick={() => resetMap(a.code)}>Reset</button>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </>
            )}
          </div>
        </>
      )}
    </div>
  );
}

function SectionRows({ title, lines, total }: { title: string; lines: Line[]; total: number }) {
  return (
    <>
      <tr><td colSpan={2}><strong>{title}</strong></td></tr>
      {lines.map((l) => (
        <tr key={l.key}><td style={{ paddingLeft: 24 }}>{l.label}</td><td className="num">{money(l.amount)}</td></tr>
      ))}
      <tr><td><strong>Net cash from {title.replace('Cash flows from ', '')}</strong></td><td className="num"><strong>{money(total)}</strong></td></tr>
    </>
  );
}

function ForecastView() {
  const [data, setData] = useState<Forecast | null>(null);
  const [error, setError] = useState('');
  const [onDate, setOnDate] = useState(today());
  const [description, setDescription] = useState('');
  const [amount, setAmount] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc<Forecast>('accounting', 'cash_forecast_13w', {}));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);

  useEffect(() => { load(); }, [load]);

  const add = () => run(async () => {
    try {
      await rpc('accounting', 'add_cash_forecast_adjustment', { p_on_date: onDate, p_description: description, p_amount: Number(amount) });
      toast.success('Adjustment added');
      setDescription('');
      setAmount('');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const remove = (id: string) => run(async () => {
    try {
      await rpc('accounting', 'delete_cash_forecast_adjustment', { p_id: id });
      toast.success('Adjustment removed');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (!data) return error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonTable rows={13} columns={9} />;

  const low = data.lowest;
  return (
    <div className="stack">
      {error && <ErrorNotice message={error} onRetry={load} />}
      <div className="card">
        <h2>13-week cash forecast</h2>
        <p className="muted">{formatDate(data.start)} to {formatDate(data.end)} · {data.currency}. Starts from today's cash of {money(data.opening_cash)}.
          Customer and supplier balances are placed in the week they fall due (overdue items in week 1). Payroll is estimated
          at {money(data.payroll_estimate)} a month from recent pay runs.</p>
        {low && (
          <p style={{ color: Number(low.closing) < 0 ? 'crimson' : undefined }}>
            Lowest point: <strong>{money(low.closing)}</strong> in week {low.week} (from {formatDate(low.start)}).
          </p>
        )}
        <div style={{ overflowX: 'auto' }}>
          <table>
            <thead>
              <tr><th>Week</th><th className="num">Opening</th><th className="num">Customer receipts</th><th className="num">Recurring invoices</th>
                <th className="num">Supplier payments</th><th className="num">Lease payments</th><th className="num">Payroll</th>
                <th className="num">Adjustments</th><th className="num">Net</th><th className="num">Closing</th></tr>
            </thead>
            <tbody>
              {data.weeks.map((w) => (
                <tr key={w.week} style={low && low.week === w.week ? { fontWeight: 600 } : undefined}>
                  <td>{w.week} · {formatDate(w.start)}</td>
                  <td className="num">{money(w.opening)}</td>
                  <td className="num">{money(w.receipts)}</td>
                  <td className="num">{money(w.recurring)}</td>
                  <td className="num">{money(w.payables)}</td>
                  <td className="num">{money(w.leases)}</td>
                  <td className="num">{money(w.payroll)}</td>
                  <td className="num">{money(w.manual)}</td>
                  <td className="num">{money(w.net)}</td>
                  <td className="num" style={{ color: Number(w.closing) < 0 ? 'crimson' : undefined }}>{money(w.closing)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>

      <div className="card">
        <h3>Manual adjustments</h3>
        <p className="muted">Add expected cash not in the ledger yet: a loan, a big sale, a tax bill. Use a negative amount for money going out.</p>
        <div className="row">
          <label>Date <input type="date" value={onDate} onChange={(e) => setOnDate(e.target.value)} /></label>
          <label>Description <input value={description} maxLength={200} onChange={(e) => setDescription(e.target.value)} /></label>
          <label>Amount <input type="number" step="0.01" value={amount} onChange={(e) => setAmount(e.target.value)} /></label>
          <button className="primary" disabled={busy || !description.trim() || !Number(amount)} onClick={add}>Add</button>
        </div>
        {data.adjustments.length > 0 && (
          <table>
            <thead><tr><th>Date</th><th>Description</th><th className="num">Amount</th><th /></tr></thead>
            <tbody>
              {data.adjustments.map((a) => (
                <tr key={a.id}>
                  <td>{formatDate(a.on_date)}</td><td>{a.description}</td><td className="num">{money(a.amount)}</td>
                  <td><button disabled={busy} onClick={() => remove(a.id)}>Remove</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}

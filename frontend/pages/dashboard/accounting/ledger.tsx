import Link from 'next/link';
import { useRouter } from 'next/router';
import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { Amount, PageHead, styles } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { api, formatDate, isUuid } from '@/lib/api';
import { rpc } from '@/lib/db';

type Line = {
  entry_id: string; entry_number: number; entry_date: string; memo: string | null; source_type: string | null;
  debit: number; credit: number; balance: number;
  invoice_id: string | null; invoice_number: string | null; bill_id: string | null; bill_number: string | null;
};
type Drill = { account: { id: string; code: string; name: string }; from: string | null; to: string | null; opening: number; debit: number; credit: number; line_count: number; lines: Line[] };

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const dateParam = (value: unknown) => (typeof value === 'string' && DATE.test(value) ? value : '');

const SOURCE: Record<string, string> = {
  invoice: 'Invoice', invoice_cost: 'Cost of sale', revenue: 'Revenue', credit_note: 'Credit note', payment: 'Payment',
  bill: 'Bill', vendor_credit: 'Supplier credit', expense: 'Expense', manual: 'Manual journal', bank: 'Bank',
  payroll: 'Payroll', depreciation: 'Depreciation', asset: 'Asset',
};

function SourceLink({ line }: { line: Line }) {
  const label = SOURCE[line.source_type || ''] || (line.source_type || 'Journal').replace(/_/g, ' ');
  if (line.invoice_id) {
    return <Link href={`/dashboard/accounting/invoice/${line.invoice_id}`}>{label}{line.invoice_number ? ` · ${line.invoice_number}` : ''}</Link>;
  }
  if (line.bill_id) {
    return <Link href={`/dashboard/accounting/bills?open=${line.bill_id}`}>{label}{line.bill_number ? ` · ${line.bill_number}` : ''}</Link>;
  }
  return <span className="muted">{label}</span>;
}

export default function Ledger() {
  return <AppShell><LedgerApp /></AppShell>;
}

function LedgerApp() {
  const router = useRouter();
  const [accounts, setAccounts] = useState<any[]>([]);
  const [data, setData] = useState<Drill | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const [tick, setTick] = useState(0);
  const [q, setQ] = useState('');
  const accountId = isUuid(router.query.account) ? String(router.query.account) : '';
  const from = dateParam(router.query.from);
  const to = dateParam(router.query.to);

  useEffect(() => {
    api.get('/api/accounting/accounts').then(setAccounts).catch((err) => setError(err.message));
  }, [tick]);

  useEffect(() => {
    if (!accountId) return;
    setLoading(true);
    rpc<Drill>('accounting', 'ledger_drill', { p_account: accountId, p_from: from || null, p_to: to || null })
      .then((result) => { setData(result); setError(''); })
      .catch((err) => setError(err.message))
      .finally(() => setLoading(false));
  }, [accountId, from, to, tick]);

  const setQuery = (patch: Record<string, string>) => {
    const next: Record<string, string> = { account: accountId, from, to, ...patch };
    Object.keys(next).forEach((key) => { if (!next[key]) delete next[key]; });
    router.replace({ pathname: router.pathname, query: next });
  };

  const rows = data?.lines || [];
  const needle = q.trim().toLowerCase();
  const shown = needle
    ? rows.filter((row) => `${row.entry_number} ${row.memo || ''} ${row.invoice_number || ''} ${row.bill_number || ''}`.toLowerCase().includes(needle))
    : rows;
  const closing = data ? Math.round((Number(data.opening) + Number(data.debit) - Number(data.credit)) * 100) / 100 : 0;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="General ledger" line="Every line posted to one account, with the running balance. Click an entry or its document to see where a figure came from." />

      <div className="report-filters">
        <label style={{ width: 320 }}>Account
          <select value={accountId} onChange={(e) => setQuery({ account: e.target.value })}>
            <option value="">Choose an account</option>
            {accounts.map((account) => <option key={account.id} value={account.id}>{account.code} {account.name}</option>)}
          </select>
        </label>
        <label>From
          <input type="date" value={from} onChange={(e) => setQuery({ from: e.target.value })} />
        </label>
        <label>To
          <input type="date" value={to} onChange={(e) => setQuery({ to: e.target.value })} />
        </label>
        {(from || to) && <button type="button" className="ghost small" onClick={() => setQuery({ from: '', to: '' })}>All dates</button>}
      </div>

      <ErrorNotice title="The ledger didn’t load" message={error} onRetry={() => { setError(''); setTick((n) => n + 1); }} />

      {!accountId && (
        <div className="card">
          <EmptyState icon="search" title="Choose an account" line="Pick one above to see everything posted to it." />
        </div>
      )}

      {accountId && (loading || !data ? <SkeletonTable rows={8} columns={7} /> : (
        <div className="card table-wrap" aria-live="polite">
          <p className="muted">
            {from || to ? <>From {from ? formatDate(from) : 'the start'} to {to ? formatDate(to) : 'today'}. </> : null}
            {data.line_count} {data.line_count === 1 ? 'line' : 'lines'}{data.line_count > rows.length ? `, latest ${rows.length} shown` : ''}.
          </p>
          {rows.length === 0 && Number(data.opening) === 0 ? (
            <EmptyState compact icon="accounting" title="No activity on this account" line={from || to ? 'Nothing posted in these dates.' : 'Lines show up here as soon as something posts to it.'} />
          ) : (
            <>
            {rows.length > 8 && (
              <div className={styles.listBar}>
                <label className={styles.search}><span className="sr-only">Search lines</span>
                  <input type="search" placeholder="Search entry, description or document number" value={q} onChange={(e) => setQ(e.target.value)} />
                </label>
                {needle && <span className="muted small">{shown.length} of {rows.length} lines</span>}
              </div>
            )}
            <table className={styles.collapse}>
              <thead>
                <tr><th className={styles.lo}>#</th><th>Date</th><th>Description</th><th>From</th><th className="num">Debit</th><th className="num">Credit</th><th className="num">Balance</th></tr>
              </thead>
              <tbody>
                {!needle && <tr className={styles.totalRow}>
                  <td colSpan={6}>Closing balance{to ? ` at ${formatDate(to)}` : ''}</td>
                  <td className="num"><Amount value={closing} strong /></td>
                </tr>}
                {shown.map((row, index) => (
                  <tr key={`${row.entry_id}-${index}`}>
                    <td className={styles.lo}><Link href={`/dashboard/accounting/journal?q=${row.entry_number}`} title="Open this journal entry">{row.entry_number}</Link></td>
                    <td>{formatDate(row.entry_date)}</td>
                    <td className="wrap">{row.memo}</td>
                    <td><SourceLink line={row} /></td>
                    <td className="num"><Amount value={row.debit} blankZero /></td>
                    <td className="num"><Amount value={row.credit} blankZero /></td>
                    <td className="num"><Amount value={row.balance} /></td>
                  </tr>
                ))}
                {!needle && from && <tr className={styles.totalRow}>
                  <td colSpan={4}>Opening balance at {formatDate(from)}</td>
                  <td className="num" /><td className="num" />
                  <td className="num"><Amount value={data.opening} /></td>
                </tr>}
                {!needle && <tr className={styles.totalRow}>
                  <td colSpan={4}>Total for {from || to ? 'these dates' : 'all dates'}</td>
                  <td className="num"><Amount value={data.debit} /></td>
                  <td className="num"><Amount value={data.credit} /></td>
                  <td className="num" />
                </tr>}
              </tbody>
            </table>
            {shown.length === 0 && needle && (
              <EmptyState compact icon="search" title="No lines match" line="Try another search." action={{ label: 'Clear search', onClick: () => setQ('') }} />
            )}
            </>
          )}
        </div>
      ))}
    </div>
  );
}

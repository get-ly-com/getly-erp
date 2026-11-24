import { useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import FieldError from '@/components/FieldError';
import {
  PageHead, Statement, StatementEmpty, StatementHeading, StatementLine, StatementSpacer, StatementTotal, StatusPill, styles
} from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import { SkeletonTable } from '@/components/Skeleton';
import Link from 'next/link';
import { api, formatDate, today } from '@/lib/api';
import k from '@/styles/accounting.module.css';

// The order a trial balance is read in, with plain names for each group
const GROUPS = [
  ['asset', 'Assets'],
  ['liability', 'Liabilities'],
  ['equity', 'Equity'],
  ['revenue', 'Revenue'],
  ['expense', 'Expenses']
];

const cents = (value: number) => Math.round(value * 100);

export default function TrialBalance() {
  return <AppShell><TrialBalanceApp /></AppShell>;
}

function TrialBalanceApp() {
  const [asOf, setAsOf] = useState(today);
  const [rows, setRows] = useState<any[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [tick, setTick] = useState(0);
  const [q, setQ] = useState('');

  useEffect(() => {
    setLoading(true);
    api.get(`/api/accounting/trial-balance?as_of=${asOf}`)
      .then((data) => {
        setRows(data.rows);
        setError('');
      })
      .catch((err) => setError(err.message))
      .finally(() => setLoading(false));
  }, [asOf, tick]);

  // Each account shows on one side, by its net balance
  const balances = rows.map((row) => {
    const net = Number(row.debit) - Number(row.credit);
    return { ...row, debitBalance: net > 0 ? net : 0, creditBalance: net < 0 ? -net : 0 };
  });
  const totalOf = (list: any[], field: 'debitBalance' | 'creditBalance') =>
    list.reduce((sum, row) => sum + cents(row[field]), 0) / 100;
  const balanced = totalOf(balances, 'debitBalance') === totalOf(balances, 'creditBalance');

  const known = GROUPS.map(([type]) => type);
  const needle = q.trim().toLowerCase();
  const matches = (row: any) => !needle || `${row.code} ${row.name}`.toLowerCase().includes(needle);
  const groups = [
    ...GROUPS.map(([type, name]) => ({ name, rows: balances.filter((row) => row.type === type && matches(row)) })),
    { name: 'Other', rows: balances.filter((row) => !known.includes(row.type) && matches(row)) }
  ].filter((group) => group.rows.length > 0);
  const diff = Math.abs(totalOf(balances, 'debitBalance') - totalOf(balances, 'creditBalance'));

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Trial balance" line="Every account's balance on one date. Debits and credits should come out equal.">
        {!loading && !error && rows.length > 0 && (
          <StatusPill status={balanced ? 'paid' : 'overdue'} label={balanced ? 'In balance' : 'Out of balance'} />
        )}
      </PageHead>

      <div className="report-filters">
        <label>As of<input type="date" value={asOf} onChange={(e) => e.target.value && setAsOf(e.target.value)} /></label>
        {rows.length > 8 && <label className={k.search}><span className="sr-only">Search accounts</span>
          <input type="search" placeholder="Search account code or name" value={q} onChange={(e) => setQ(e.target.value)} /></label>}
      </div>

      <ErrorNotice title="Trial balance didn’t load" message={error} onRetry={() => setTick((n) => n + 1)} />

      {!loading && !error && rows.length > 0 && !balanced && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            <li>Debits and credits differ by <b>{diff.toFixed(2)}</b> as of {formatDate(asOf)}. Find the entry that does not balance in the <Link href="/dashboard/accounting/journal">journal</Link>.</li>
          </ul>
        </div>
      )}

      {loading ? <SkeletonTable rows={10} columns={3} /> : (
        <div className="card table-wrap" aria-live="polite">
          <div className={styles.statementHead}>
            <div>
              <h2>Trial balance</h2>
              <p className="muted">As of {formatDate(asOf)}</p>
            </div>
          </div>
          <Statement columns={['Account', 'Debit', 'Credit']}>
            {groups.length === 0 && <StatementEmpty text={needle ? 'No accounts match your search' : 'Nothing has been posted yet'} span={3} />}
            {groups.map((group) => (
              <TrialGroup key={group.name} name={group.name} rows={group.rows} debit={totalOf(group.rows, 'debitBalance')} credit={totalOf(group.rows, 'creditBalance')} />
            ))}
            <StatementSpacer span={3} />
            <StatementTotal grand label="Total" values={[totalOf(balances, 'debitBalance'), totalOf(balances, 'creditBalance')]} />
          </Statement>
          {needle && <p className="muted small">Searching for “{q.trim()}”. The grand total is for every account.</p>}
          {!balanced && (
            <FieldError block>
              Debits and credits differ by {Math.abs(totalOf(balances, 'debitBalance') - totalOf(balances, 'creditBalance')).toFixed(2)}. Check the journal for an entry that does not balance.
            </FieldError>
          )}
        </div>
      )}
    </div>
  );
}

function TrialGroup({ name, rows, debit, credit }: { name: string; rows: any[]; debit: number; credit: number }) {
  return (
    <>
      <StatementHeading title={name} span={3} />
      {rows.map((row) => (
        <StatementLine
          key={row.account_id}
          code={row.code}
          label={row.name}
          href={`/dashboard/accounting/ledger?account=${row.account_id}`}
          values={[row.debitBalance, row.creditBalance]}
          blankZero
        />
      ))}
      <StatementTotal label={`Total ${name.toLowerCase()}`} values={[debit, credit]} />
    </>
  );
}

import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import {
  PageHead,
  Statement,
  StatementEmpty,
  StatementHeading,
  StatementLine,
  StatementSpacer,
  StatementTotal,
  styles,
} from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { api, formatDate, money } from '@/lib/api';
import { rpcMaybe } from '@/lib/db';

type Item = { id: string; entry_number: number; entry_date: string; memo: string | null; amount: number };
type Report = {
  account_id: string;
  account: string;
  statement_date: string;
  statement_balance: number;
  finished_at: string;
  previous_date: string | null;
  opening: number;
  money_in: number;
  money_out: number;
  cleared: Item[];
  uncleared_total: number;
  uncleared: Item[];
  added_later: number;
  added_later_total: number;
  book_balance: number;
};

export default function ReconciliationReportPage() {
  return (
    <AppShell>
      <ReconciliationReport />
    </AppShell>
  );
}

function ReconciliationReport() {
  const router = useRouter();
  const id = typeof router.query.id === 'string' ? router.query.id : '';
  const [report, setReport] = useState<Report | null | undefined>(undefined);
  const [company, setCompany] = useState('');
  const [error, setError] = useState('');
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    api
      .get('/api/me')
      .then((me) => setCompany(me.tenant.name))
      .catch(() => setCompany(''));
  }, []);

  useEffect(() => {
    if (!id) return;
    let current = true;
    rpcMaybe<Report>('accounting', 'reconciliation_report', { p_id: id })
      .then((result) => {
        if (current) {
          setReport(result);
          setError('');
        }
      })
      .catch((err) => current && setError(err.message));
    return () => {
      current = false;
    };
  }, [id, attempt]);

  // The ledger opens on that day; the journal page only holds the latest entries
  const ledger = (item: Item) =>
    `/dashboard/accounting/ledger?account=${report?.account_id}&from=${item.entry_date}&to=${item.entry_date}`;
  const lines = (items: Item[], empty: string) =>
    items.length === 0 ? (
      <StatementEmpty text={empty} span={3} />
    ) : (
      items.map((item) => (
        <StatementLine
          key={item.id}
          code={formatDate(item.entry_date)}
          label={item.memo || `Entry ${item.entry_number}`}
          href={ledger(item)}
          values={[item.amount > 0 ? item.amount : null, item.amount < 0 ? -item.amount : null].map((v) => v ?? 0)}
          blankZero
        />
      ))
    );

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead
        className="no-print"
        title="Reconciliation report"
        line="What cleared, and what was still waiting on the bank, when this statement was reconciled."
      >
        <Link className="button" href="/dashboard/accounting/banking">
          Back to banking
        </Link>
        <button className="primary always" disabled={!report} onClick={() => window.print()}>
          Print or save as PDF
        </button>
      </PageHead>

      <ErrorNotice title="The report didn’t load" message={error} onRetry={() => setAttempt((n) => n + 1)} />
      {report === undefined && !error && <SkeletonTable rows={8} columns={3} />}
      {report === null && (
        <div className="card">
          <EmptyState icon="search" title="Reconciliation not found" line="It may belong to another company." />
        </div>
      )}

      {report && (
        <div className="card table-wrap">
          <div className={styles.statementHead}>
            <div>
              <h2>
                {company ? `${company} · ` : ''}
                {report.account}
              </h2>
              <p className="muted">
                Reconciled to {formatDate(report.statement_date)}, finished {formatDate(report.finished_at)}
              </p>
            </div>
          </div>
          <Statement columns={['', 'Amount']}>
            <StatementLine
              label={
                report.previous_date
                  ? `Balance from the ${formatDate(report.previous_date)} statement`
                  : 'Opening balance'
              }
              values={[report.opening]}
            />
            <StatementLine label="Money in that cleared" values={[report.money_in]} />
            <StatementLine label="Money out that cleared" values={[report.money_out]} />
            <StatementTotal label="Statement balance" values={[report.statement_balance]} />
            <StatementLine label="Not cleared yet" values={[report.uncleared_total]} />
            <StatementTotal
              grand
              label={`Balance in the books at ${formatDate(report.statement_date)}`}
              values={[report.book_balance]}
            />
          </Statement>
          {report.added_later > 0 && (
            <p className="muted">
              {report.added_later} {report.added_later === 1 ? 'entry' : 'entries'} dated on or before this statement{' '}
              {report.added_later === 1 ? 'was' : 'were'} added after it was finished, worth{' '}
              {money(report.added_later_total)}. {report.added_later === 1 ? 'It is' : 'They are'} not included.
            </p>
          )}
          <Statement columns={['', 'Money in', 'Money out']}>
            <StatementHeading title="Cleared" span={3} />
            {lines(report.cleared, 'Nothing cleared on this statement')}
            <StatementSpacer span={3} />
            <StatementHeading title="Not cleared yet" span={3} />
            {lines(report.uncleared, 'Everything had cleared')}
          </Statement>
        </div>
      )}
    </div>
  );
}

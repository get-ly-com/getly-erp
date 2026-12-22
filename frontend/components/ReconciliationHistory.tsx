import Link from 'next/link';
import { useEffect, useState } from 'react';
import { Amount } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

type Past = { id: string; statement_date: string; statement_balance: number; finished_at: string };

// Finished reconciliations of one bank account, each opening its report. Hidden until there is one.
export default function ReconciliationHistory({ accountId, refreshKey }: { accountId: string; refreshKey: number }) {
  const [past, setPast] = useState<Past[]>([]);
  const [error, setError] = useState('');

  useEffect(() => {
    let current = true;
    rpc<Past[]>('accounting', 'reconciliation_history', { p_account: accountId })
      .then((list) => {
        if (current) {
          setPast(Array.isArray(list) ? list : []);
          setError('');
        }
      })
      .catch((err) => current && setError(err.status === 501 ? '' : err.message));
    return () => {
      current = false;
    };
  }, [accountId, refreshKey]);

  if (error) return <ErrorNotice title="Past reconciliations didn’t load" message={error} />;
  if (!past.length) return null;
  return (
    <div className="card table-wrap">
      <h2>Finished reconciliations</h2>
      <table>
        <thead>
          <tr>
            <th>Statement date</th>
            <th className="num">Statement balance</th>
            <th>Finished</th>
            <th />
          </tr>
        </thead>
        <tbody>
          {past.map((r) => (
            <tr key={r.id}>
              <td>{formatDate(r.statement_date)}</td>
              <td className="num">
                <Amount value={r.statement_balance} />
              </td>
              <td>{formatDate(r.finished_at)}</td>
              <td className="num">
                <Link className="button small" href={`/dashboard/accounting/reconciliation/${r.id}`}>
                  Open report
                </Link>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

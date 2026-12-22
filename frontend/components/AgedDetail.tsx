import Link from 'next/link';
import { useEffect, useState } from 'react';
import { Statement, StatementEmpty, StatementHeading, StatementLine, StatementTotal } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

type Doc = {
  id: string;
  number: string;
  reference: string | null;
  party_id: string;
  party: string;
  doc_date: string;
  due_date: string | null;
  amount: number;
  balance: number;
  days: number;
};
type Detail = { count: number; total: number; rows: Doc[] };

const late = (days: number) =>
  days === 0 ? 'Due today' : days < 0 ? 'Not due' : `${days} ${days === 1 ? 'day' : 'days'} late`;
const link = (doc: Doc, payable: boolean) =>
  payable ? `/dashboard/accounting/bills?open=${doc.id}` : `/dashboard/accounting/invoice/${doc.id}`;

// Each unpaid bill (or invoice) behind the aged totals, for everyone or for one party
export default function AgedDetail({
  payable,
  party,
  compact,
}: {
  payable: boolean;
  party?: string;
  compact?: boolean;
}) {
  const [data, setData] = useState<Detail | null>(null);
  const [error, setError] = useState('');
  const [off, setOff] = useState(false);
  const [attempt, setAttempt] = useState(0);
  const noun = payable ? 'bill' : 'invoice';

  useEffect(() => {
    let current = true;
    rpc<Detail>('accounting', 'aged_detail', { p_kind: payable ? 'payable' : 'receivable', p_party: party || null })
      .then((result) => {
        if (current) {
          setData(result);
          setError('');
        }
      })
      .catch((err) => {
        if (current) {
          setOff(err.status === 501);
          setError(err.message);
        }
      });
    return () => {
      current = false;
    };
  }, [payable, party, attempt]);

  if (off) return <p className="muted">{error}.</p>;
  if (error)
    return <ErrorNotice title={`The ${noun}s didn’t load`} message={error} onRetry={() => setAttempt((n) => n + 1)} />;
  if (!data) return <SkeletonTable rows={4} columns={compact ? 3 : 6} />;

  if (compact) {
    return data.rows.length === 0 ? (
      <p className="muted">Nothing unpaid.</p>
    ) : (
      <>
        <table>
          <thead>
            <tr>
              <th>{payable ? 'Bill' : 'Invoice'}</th>
              <th>Due</th>
              <th className="num">Still owed</th>
            </tr>
          </thead>
          <tbody>
            {data.rows.map((doc) => (
              <tr key={doc.id}>
                <td>
                  <Link href={link(doc, payable)}>{doc.number}</Link>
                  {doc.reference && <div className="muted small">{doc.reference}</div>}
                </td>
                <td>
                  {doc.due_date ? formatDate(doc.due_date) : 'No due date'}
                  <div className="muted small">{late(doc.days)}</div>
                </td>
                <td className="num">{money(doc.balance)}</td>
              </tr>
            ))}
          </tbody>
        </table>
        <p className="muted small">Amounts are in your main currency.</p>
      </>
    );
  }

  const parties = data.rows.reduce<{ id: string; name: string; docs: Doc[] }[]>((list, doc) => {
    const last = list[list.length - 1];
    return last?.id === doc.party_id
      ? [...list.slice(0, -1), { ...last, docs: [...last.docs, doc] }]
      : [...list, { id: doc.party_id, name: doc.party, docs: [doc] }];
  }, []);
  const buckets = (doc: Doc) =>
    [
      doc.days <= 0,
      doc.days >= 1 && doc.days <= 30,
      doc.days >= 31 && doc.days <= 60,
      doc.days >= 61 && doc.days <= 90,
      doc.days > 90,
    ].map((inside) => (inside ? Number(doc.balance) : 0));
  const sum = (docs: Doc[]) =>
    docs.reduce(
      (totals, doc) => [...buckets(doc), Number(doc.balance)].map((v, i) => Math.round((totals[i] + v) * 100) / 100),
      [0, 0, 0, 0, 0, 0],
    );

  return (
    <>
      <Statement
        columns={[
          payable ? 'Bill' : 'Invoice',
          'Not due',
          '1 to 30 days',
          '31 to 60 days',
          '61 to 90 days',
          'Over 90 days',
          'Total',
        ]}
      >
        {parties.length === 0 && (
          <StatementEmpty
            text={payable ? 'You owe nothing right now' : 'Nobody owes you anything right now'}
            span={7}
          />
        )}
        {parties.map((p) => (
          <PartyRows key={p.id} name={p.name} docs={p.docs} payable={payable} buckets={buckets} totals={sum(p.docs)} />
        ))}
        {parties.length > 0 && data.count === data.rows.length && (
          <StatementTotal grand label="Total" values={sum(data.rows)} />
        )}
      </Statement>
      {data.count > data.rows.length && (
        <p className="muted">
          Showing the first {data.rows.length} of {data.count} {noun}s. All of them come to {money(data.total)}.
        </p>
      )}
    </>
  );
}

function PartyRows({
  name,
  docs,
  payable,
  buckets,
  totals,
}: {
  name: string;
  docs: Doc[];
  payable: boolean;
  buckets: (doc: Doc) => number[];
  totals: number[];
}) {
  return (
    <>
      <StatementHeading title={name} span={7} />
      {docs.map((doc) => (
        <StatementLine
          key={doc.id}
          blankZero
          href={link(doc, payable)}
          values={[...buckets(doc), doc.balance]}
          label={`${doc.number}${doc.reference ? ` (${doc.reference})` : ''}, ${doc.due_date ? `due ${formatDate(doc.due_date)}` : `dated ${formatDate(doc.doc_date)}`}`}
        />
      ))}
      <StatementTotal label={`Total ${name}`} values={totals} />
    </>
  );
}

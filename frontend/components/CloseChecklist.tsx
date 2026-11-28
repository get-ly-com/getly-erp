import Link from 'next/link';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

type Item = {
  key: string; label: string; status: 'done' | 'blocking' | 'not_applicable'; count: number | null;
  amount: number | null; detail: string; link: string;
};
type Checklist = {
  period_start: string; period_end: string; currency: string; lock_date: string | null; locked: boolean;
  blocking: number; ready_to_lock: boolean; items: Item[];
};

const STATUS: Record<Item['status'], string> = { done: 'Done', blocking: 'Blocking', not_applicable: 'Not applicable' };
const COLOR: Record<Item['status'], string> = { done: 'var(--success)', blocking: 'var(--danger)', not_applicable: 'var(--muted)' };

// Month-end checks read from the books (accounting.close_checklist). Hides itself if the function isn't there.
export default function CloseChecklist({ month }: { month: string }) {
  const [data, setData] = useState<Checklist | null>(null);
  const [hidden, setHidden] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Checklist>('accounting', 'close_checklist', { p_period_end: `${month}-01` })
      .then((d) => { if (live) { setData(d); setHidden(false); } })
      .catch(() => { if (live) setHidden(true); });
    return () => { live = false; };
  }, [month]);

  if (hidden || !data) return null;

  return (
    <div className="card stack">
      <div>
        <h2>Checks from the books</h2>
        <p className="muted">
          For the month ending {formatDate(data.period_end)}.{' '}
          {data.locked ? 'The ledger is locked through this month.'
            : data.ready_to_lock ? 'Nothing is blocking. Lock the period to finish.'
            : `${data.blocking} ${data.blocking === 1 ? 'check is' : 'checks are'} blocking the close.`}
        </p>
      </div>
      <table>
        <thead>
          <tr><th>Check</th><th>Status</th><th className="num">Count</th><th className="num">Amount</th><th>Detail</th><th /></tr>
        </thead>
        <tbody>
          {data.items.map((i) => (
            <tr key={i.key}>
              <td>{i.label}</td>
              <td><span style={{ color: COLOR[i.status], fontWeight: 600 }}>{STATUS[i.status]}</span></td>
              <td className="num">{i.count ?? ''}</td>
              <td className="num">{i.amount === null || i.amount === undefined ? '' : money(Number(i.amount), data.currency)}</td>
              <td className="muted small">{i.detail}</td>
              <td>{i.status === 'blocking' && i.link && <Link className="small" href={i.link}>Fix</Link>}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

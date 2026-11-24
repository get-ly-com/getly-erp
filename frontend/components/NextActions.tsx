import Link from 'next/link';
import { useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import styles from '@/styles/core.module.css';

// What to do next for one contact or employee, worked out from every app (core.next_actions):
// overdue invoices, unanswered tickets, stalled deals, expiring quotes, approvals, renewals.
// Shows nothing at all when there is nothing to do, so it never adds noise to a record.

type NextAction = { tone: 'bad' | 'warn' | 'info'; module: string; title: string; detail: string; amount: number | null; href: string };

export default function NextActions({ kind, id }: { kind: 'contact' | 'employee'; id: string }) {
  const [rows, setRows] = useState<NextAction[]>([]);

  useEffect(() => {
    let live = true;
    rpc<NextAction[]>('core', 'next_actions', { p_kind: kind, p_id: id })
      .then((data) => { if (live) setRows(data || []); })
      .catch(() => { if (live) setRows([]); });
    return () => { live = false; };
  }, [kind, id]);

  if (rows.length === 0) return null;
  return (
    <section className={`card ${styles.next}`} aria-labelledby="next-actions-title">
      <h2 id="next-actions-title"><Icon name="sparkle" size={16} /> Do next</h2>
      <ul>
        {rows.map((row, index) => (
          <li key={`${row.href}-${index}`} className={styles[row.tone]}>
            <Link href={row.href}>
              <strong>{row.tone !== 'info' && <span className="sr-only">{row.tone === 'bad' ? 'Urgent: ' : 'Soon: '}</span>}{row.title}</strong>
              <span className="muted small">{row.module} · {row.detail}</span>
            </Link>
            {row.amount !== null && row.amount !== undefined && <span className={styles.amount}>{money(row.amount)}</span>}
          </li>
        ))}
      </ul>
    </section>
  );
}

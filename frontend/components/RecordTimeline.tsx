import Link from 'next/link';
import { useEffect, useMemo, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import styles from '@/styles/core.module.css';

// Everything that happened to one contact or employee, from every module, in one feed.
// The rows come from core.record_timeline, which checks access itself.
//   <RecordTimeline kind="contact" id={contact.id} />

export type TimelineRow = { at: string; module: string; kind: string; title: string; detail: string | null; status: string | null; amount: number | null; href: string };

const LINE = {
  contact: 'Deals, quotes, tickets, bookings, field jobs, invoices, orders, subscriptions and projects for this person, from every app.',
  employee: 'Leave, expense claims, advances, trips and certificates for this person, from every app.'
};

export default function RecordTimeline({ kind, id, name }: { kind: 'contact' | 'employee'; id: string; name?: string }) {
  const [rows, setRows] = useState<TimelineRow[] | null>(null);
  const [error, setError] = useState('');
  const [module, setModule] = useState('all');

  useEffect(() => {
    let live = true;
    setRows(null);
    rpc<TimelineRow[]>('core', 'record_timeline', { p_kind: kind, p_id: id, p_limit: 200 })
      .then((data) => { if (live) { setRows(data || []); setError(''); } })
      .catch((err) => { if (live) setError(err.message); });
    return () => { live = false; };
  }, [kind, id]);

  const modules = useMemo(() => Array.from(new Set((rows || []).map((row) => row.module))), [rows]);
  const shown = (rows || []).filter((row) => module === 'all' || row.module === module);

  return (
    <section className="card" aria-labelledby="record-timeline-title">
      <div className={styles.head}>
        <div>
          <h2 id="record-timeline-title">Across all apps</h2>
          <p className="muted small">{LINE[kind]}</p>
        </div>
        {modules.length > 1 && (
          <div className={styles.chips} role="group" aria-label="Show one app">
            <button type="button" className={`small ${module === 'all' ? 'primary' : 'ghost'}`} aria-pressed={module === 'all'} onClick={() => setModule('all')}>All {rows?.length}</button>
            {modules.map((name) => (
              <button key={name} type="button" className={`small ${module === name ? 'primary' : 'ghost'}`} aria-pressed={module === name} onClick={() => setModule(name)}>{name}</button>
            ))}
          </div>
        )}
      </div>
      {error && <p className="error">{error}</p>}
      {!rows && !error && <SkeletonTable rows={4} />}
      {rows && rows.length === 0 && (
        <EmptyState compact icon="clock" title="Nothing in other apps yet"
          line={`When ${name ? name.split(' ')[0] : 'they'} ${kind === 'contact' ? 'buys, books, opens a ticket or gets an invoice' : 'books leave, claims an expense or finishes a course'}, it shows here.`} />
      )}
      {shown.length > 0 && (
        <ol className={styles.feed}>
          {shown.map((row, index) => (
            <li key={`${row.href}-${row.at}-${index}`}>
              <span className={styles.module}>{row.module}</span>
              <div className={styles.body}>
                <Link href={row.href}><strong>{row.title}</strong></Link>
                <span className="muted small">{[row.kind, row.detail].filter(Boolean).join(' · ')}</span>
              </div>
              <div className={styles.meta}>
                {row.amount !== null && row.amount !== undefined && <span className={styles.amount}>{money(row.amount)}</span>}
                {row.status && <span className={`badge ${row.status}`}>{row.status.replace(/_/g, ' ')}</span>}
                <time className="muted small" dateTime={row.at}>{formatDate(row.at)}</time>
              </div>
            </li>
          ))}
        </ol>
      )}
    </section>
  );
}

import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// Overdue tasks by owner (migration 7240): every task and follow-up past its due date, by person and by module.
// Owners, admins and accountants only; for anyone else, before 7240 is applied, or when nothing is late, nothing is drawn.

type Owner = {
  user_id: string | null; email: string | null; member: boolean; overdue: number; late: number; very_late: number; stuck: number;
  oldest_days: number; avg_days: number; modules: Record<string, number> | null;
};
type Item = { source: string; module: string; id: string; title: string; owner_email: string | null; due_on: string; days_late: number; band: 'late' | 'very_late' | 'stuck'; link: string };
type Data = {
  totals: { overdue: number; late: number; very_late: number; stuck: number; owners: number; no_owner: number; left_company: number };
  owners: Owner[]; modules: { module: string; overdue: number; owners: number; oldest_days: number }[]; items: Item[];
};

const who = (o: { user_id: string | null; email: string | null }) => (o.user_id ? o.email ?? 'Unknown user' : 'No owner');
const days = (n: number) => `${n} day${n === 1 ? '' : 's'}`;

export default function OverdueTasksByOwner({ tenant }: { tenant: string }) {
  const [d, setD] = useState<Data | null>(null);
  const [open, setOpen] = useState(false);

  useEffect(() => {
    let live = true;
    setD(null);
    rpc<Data>('analytics', 'ot7240_overdue_tasks').then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || !d.totals.overdue) return null;
  const t = d.totals;
  const old = t.very_late + t.stuck;

  return (
    <section className="card stack" id="overdue-tasks" aria-label="Overdue tasks by owner">
      <span className="muted">Overdue tasks by owner</span>
      <strong style={{ fontSize: 28, color: old ? 'var(--danger, #b42318)' : undefined }}>{t.overdue} past due</strong>
      <p className="muted" style={{ margin: 0 }}>
        {old} more than a week late{t.stuck ? `, ${t.stuck} over 30 days` : ''} · {t.owners} {t.owners === 1 ? 'person' : 'people'}
        {t.no_owner ? ` · ${t.no_owner} with no owner` : ''}
        {t.left_company ? ` · ${t.left_company} owned by people no longer in the company` : ''}
      </p>
      <p className="muted" style={{ margin: 0 }}>
        By module: {d.modules.slice(0, 6).map((m) => `${m.module} ${m.overdue}`).join(', ')}
      </p>
      <table className="table" style={{ width: '100%' }}>
        <thead>
          <tr><th style={{ textAlign: 'left' }}>Owner</th><th>Past due</th><th>7+ days</th><th>Oldest</th><th style={{ textAlign: 'left' }}>Where</th></tr>
        </thead>
        <tbody>
          {d.owners.slice(0, 8).map((o) => (
            <tr key={o.user_id ?? 'none'}>
              <td>{who(o)}{o.user_id && !o.member ? ' (left)' : ''}</td>
              <td style={{ textAlign: 'center' }}>{o.overdue}</td>
              <td style={{ textAlign: 'center' }}>{o.very_late + o.stuck}</td>
              <td style={{ textAlign: 'center' }}>{days(o.oldest_days)}</td>
              <td className="muted">{Object.entries(o.modules ?? {}).sort((a, b) => b[1] - a[1]).map(([m, n]) => `${m} ${n}`).join(', ')}</td>
            </tr>
          ))}
        </tbody>
      </table>
      <button type="button" className="btn btn-ghost" onClick={() => setOpen((v) => !v)} aria-expanded={open}>
        {open ? 'Hide the oldest tasks' : 'Show the oldest tasks'}
      </button>
      {open && (
        <ul style={{ margin: 0, paddingLeft: 18 }}>
          {d.items.slice(0, 15).map((i) => (
            <li key={`${i.source}-${i.id}-${i.owner_email ?? ''}`}>
              <Link href={i.link}>{i.title}</Link>{' '}
              <span className="muted">· {i.module} · {i.owner_email ?? 'No owner'} · {days(i.days_late)} late</span>
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}

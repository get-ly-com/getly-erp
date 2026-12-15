import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Idle user seats (migration 6700): people with access who have not signed in or changed anything for 30+ days, with a
// remove or keep suggestion. Advice only: removing is still done from the member list below. Owners and admins only;
// for anyone else, before 6700 is applied, or when nobody is idle, nothing is drawn.

type Seat = {
  user_id: string; email: string; role: string; idle_days: number; never_active: boolean;
  last_seen: string | null; suggestion: 'remove' | 'keep'; reason: string; can_remove: boolean;
};
type Seats = { days: number; sentence: string; idle_count: number; remove_count: number; members: Seat[] };

export default function IdleUserSeats({ tenant }: { tenant?: string }) {
  const [d, setD] = useState<Seats | null>(null);

  useEffect(() => {
    let live = true;
    setD(null);
    rpc<Seats>('analytics', 'idle_user_seats').then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || !d.idle_count) return null;

  return (
    <section className="card stack" id="idle-seats" aria-label="Idle user seats">
      <span><NewTag /><span className="muted">Idle user seats</span></span>
      <strong style={{ fontSize: 20 }}>
        {d.remove_count > 0 ? `${d.remove_count} ${d.remove_count === 1 ? 'person' : 'people'} could be removed` : 'Nobody needs removing yet'}
      </strong>
      <p style={{ margin: 0 }}>{d.sentence}</p>
      <ul className="stack" style={{ listStyle: 'none', margin: 0, padding: 0 }}>
        {d.members.map((m) => (
          <li key={m.user_id} style={{ display: 'grid', gap: 2 }}>
            <span>
              <strong>{m.email}</strong> <span className="muted">({m.role})</span>{' '}
              <span className={`badge ${m.suggestion === 'remove' ? 'pending' : ''}`}>{m.suggestion === 'remove' ? 'Remove?' : 'Keep'}</span>
            </span>
            <span className="muted" style={{ margin: 0 }}>
              {m.never_active ? 'Never signed in or did anything' : `Last seen ${formatDate(m.last_seen as string)}`}
              {' · '}{m.reason}
              {m.suggestion === 'remove' && !m.can_remove ? ' Only the owner can remove an admin.' : ''}
            </span>
          </li>
        ))}
      </ul>
      <p className="muted" style={{ margin: 0 }}>Nothing is removed for you. Use Remove in the member list below.</p>
    </section>
  );
}

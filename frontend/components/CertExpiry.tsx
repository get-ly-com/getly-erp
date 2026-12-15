import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { formatDate } from '@/lib/api';

// Training and certificate expiry (migration 6370): licences, certificates and training that run out within 90 days,
// and who is booked on work that needs one that has lapsed. HR managers, owners and admins only; for anyone else,
// or before 6370 is applied, nothing is drawn.

type Item = { person: string; name: string; source: string; expires_on: string; days_left: number; bucket: 'expired' | 'd30' | 'd60' | 'd90' };
type Conflict = { person: string; source: 'job' | 'rota' | 'guard'; label: string; on_date: string; need: string; cert: string; cert_expires: string; state: 'expired' | 'lapses_first' };
type Data = {
  tracked_items: number; sentence: string; counts: { expired: number; d30: number; d60: number; d90: number };
  items: Item[]; conflict_count: number; conflicts: Conflict[];
};

const BUCKETS: { key: Item['bucket']; label: string; danger?: boolean }[] = [
  { key: 'expired', label: 'Expired', danger: true }, { key: 'd30', label: 'Within 30 days' },
  { key: 'd60', label: '31 to 60 days' }, { key: 'd90', label: '61 to 90 days' }
];

export default function CertExpiry({ tenant }: { tenant?: string }) {
  const [d, setD] = useState<Data | null>(null);

  useEffect(() => {
    let live = true;
    setD(null);
    rpc<Data>('hr', 'cert_expiry').then((x) => live && setD(x)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || (d.tracked_items === 0 && d.conflict_count === 0)) return null;
  const total = d.counts.expired + d.counts.d30 + d.counts.d60 + d.counts.d90;
  const bad = d.counts.expired > 0 || d.conflict_count > 0;

  return (
    <section className="card stack" id="certs" aria-label="Training and certificate expiry">
      <span><NewTag /><span className="muted">Training and certificate expiry</span></span>
      <p style={{ margin: 0, color: bad ? 'var(--danger, #b42318)' : undefined }}>{d.sentence}</p>

      <div className="stats">
        {BUCKETS.map((b) => (
          <div className="card" key={b.key}>
            <div className="stat-label">{b.label}</div>
            <div className="stat-value" style={{ color: b.danger && d.counts[b.key] > 0 ? 'var(--danger, #b42318)' : undefined }}>{d.counts[b.key]}</div>
          </div>
        ))}
      </div>

      {d.conflict_count > 0 && (
        <div className="stack">
          <strong>Booked on work they are not certified for</strong>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {d.conflicts.map((c, i) => (
              <li key={`${c.source}-${c.label}-${c.cert}-${i}`}>
                {c.person}: {c.label} on {formatDate(c.on_date)} needs {c.need}.{' '}
                <span className="muted">{c.cert} {c.state === 'expired' ? 'expired' : 'runs out'} {formatDate(c.cert_expires)}.</span>
              </li>
            ))}
          </ul>
          {d.conflict_count > d.conflicts.length && <span className="muted">and {d.conflict_count - d.conflicts.length} more</span>}
        </div>
      )}

      {total > 0 && (
        <table>
          <thead><tr><th>Person</th><th>Licence, certificate or training</th><th>Expires</th><th>Days left</th></tr></thead>
          <tbody>
            {d.items.slice(0, 12).map((i, n) => (
              <tr key={`${i.person}-${i.name}-${n}`}>
                <td>{i.person}</td><td>{i.name}</td><td>{formatDate(i.expires_on)}</td>
                <td style={{ color: i.days_left < 0 ? 'var(--danger, #b42318)' : undefined }}>{i.days_left < 0 ? `${-i.days_left} days ago` : i.days_left}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      {total > 12 && <span className="muted">Showing the first 12 of {total}.</span>}
    </section>
  );
}

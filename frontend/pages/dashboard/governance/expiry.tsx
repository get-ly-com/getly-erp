import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import GovernanceNav from '@/components/GovernanceNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Expiry Keeper (migration 5331): staff documents, training certificates, licences and company dates, and stock lots
// on one list, plus an optional weekly email to owners.

export default function Expiry() {
  return <AppShell><ExpiryApp /></AppShell>;
}

type Item = { kind: string; title: string; who: string | null; expires_on: string; days_left: number; status: 'expired' | 'urgent' | 'soon' | 'later'; href: string; id: string };
type List = { days: number; expired: number; urgent: number; soon: number; weekly_email: boolean; items: Item[] };

const LABEL: Record<Item['status'], string> = { expired: 'Expired', urgent: 'Within 2 weeks', soon: 'Within a month', later: 'Later' };
const BADGE: Record<Item['status'], string> = { expired: 'failed', urgent: 'failed', soon: 'pending', later: 'draft' };

function ExpiryApp() {
  const [days, setDays] = useState(60);
  const [d, setD] = useState<List | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [kind, setKind] = useState('');

  const load = useCallback(async () => {
    try { setD(await rpc<List>('core', 'expiry_list', { p_days: days })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [days]);
  useEffect(() => { load(); }, [load]);

  const toggleEmail = async () => {
    if (!d) return;
    setBusy(true);
    try {
      await rpc('core', 'expiry_settings_save', { p_weekly_email: !d.weekly_email });
      toast.success(d.weekly_email ? 'Weekly email turned off' : 'Weekly email turned on', { detail: d.weekly_email ? undefined : 'Owners get it on Monday mornings when something expires within 30 days.' });
      await load();
    } catch (err: any) { toast.error('Could not change it', { detail: err.message }); }
    finally { setBusy(false); }
  };

  const head = (
    <div className="page-head"><div>
      <h1>Expiry keeper</h1>
      <p className="muted">Everything with an end date in one place: staff passports, visas, permits and licences, training certificates, company licences and filings, and stock lots. Add dates where they belong (staff documents, key dates, stock) and they show up here.</p>
    </div></div>
  );
  if (error) return <div className="stack"><GovernanceNav />{head}<ErrorNotice title="The expiry list didn’t load" message={error} onRetry={load} /></div>;
  if (!d) return <div className="stack"><GovernanceNav />{head}<SkeletonTable rows={6} columns={4} /></div>;

  const kinds = Array.from(new Set(d.items.map((i) => i.kind))).sort();
  const shown = kind ? d.items.filter((i) => i.kind === kind) : d.items;

  return (
    <div className="stack">
      <GovernanceNav />
      {head}
      <section className="card row" style={{ justifyContent: 'space-between', flexWrap: 'wrap', gap: 12 }}>
        <div className="row" style={{ gap: 20 }}>
          <div><strong style={{ fontSize: 22, color: d.expired ? 'var(--danger, #b42318)' : undefined }}>{d.expired}</strong><div className="muted small">expired</div></div>
          <div><strong style={{ fontSize: 22 }}>{d.urgent}</strong><div className="muted small">within 2 weeks</div></div>
          <div><strong style={{ fontSize: 22 }}>{d.soon}</strong><div className="muted small">within a month</div></div>
        </div>
        <button type="button" className={d.weekly_email ? 'ghost' : 'primary'} disabled={busy} onClick={toggleEmail}>
          {d.weekly_email ? 'Turn off weekly email' : 'Email me every Monday'}
        </button>
      </section>
      <div className="row" style={{ gap: 12, flexWrap: 'wrap' }}>
        <label>Show the next{' '}
          <select value={days} onChange={(e) => setDays(Number(e.target.value))}>{[30, 60, 90, 180, 365].map((n) => <option key={n} value={n}>{n} days</option>)}</select>
        </label>
        {kinds.length > 1 && (
          <label>Type{' '}
            <select value={kind} onChange={(e) => setKind(e.target.value)}><option value="">All</option>{kinds.map((k) => <option key={k} value={k}>{k}</option>)}</select>
          </label>
        )}
      </div>
      {shown.length === 0 ? (
        <EmptyState title="Nothing expiring" line={`Nothing expired in the last 30 days or expires in the next ${d.days} days.`} />
      ) : (
        <div className="table-wrap"><table>
          <thead><tr><th>Expires</th><th>What</th><th>Whose</th><th>Type</th><th /></tr></thead>
          <tbody>{shown.map((i) => (
            <tr key={`${i.kind}-${i.id}`}>
              <td>{formatDate(i.expires_on)}<div><span className={`badge ${BADGE[i.status]}`}>{i.days_left < 0 ? `${-i.days_left} days ago` : i.days_left === 0 ? 'Today' : LABEL[i.status]}</span></div></td>
              <td>{i.title}</td>
              <td>{i.who || <span className="muted">Company</span>}</td>
              <td>{i.kind}</td>
              <td><Link href={i.href}>Open</Link></td>
            </tr>))}</tbody>
        </table></div>
      )}
    </div>
  );
}

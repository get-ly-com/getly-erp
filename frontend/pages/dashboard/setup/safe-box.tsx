import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Safe Box (migration 5362): who signed in from where, new devices, people without two-step sign-in, big or
// out-of-hours exports and a single owner. Owners get an email about the serious ones each morning.

export default function SafeBox() {
  return <AppShell><SafeBoxApp /></AppShell>;
}

type Finding = { kind: string; severity: 'high' | 'medium' | 'low'; who: string | null; detail: string; at: string | null; fingerprint: string; reviewed: boolean; review_note: string | null };
type Person = { who: string; role: string; last: string | null; sign_ins_30d: number; addresses: number; devices: number; two_step: boolean };
type Box = { findings: Finding[]; open: number; open_high: number; people: Person[]; last_export: { at: string | null; by: string | null }; backups: string };

const when = (iso: string | null) => (iso ? new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }) : '—');

function SafeBoxApp() {
  const [b, setB] = useState<Box | null>(null);
  const [error, setError] = useState('');
  const [showReviewed, setShowReviewed] = useState(false);

  const load = useCallback(async () => {
    try { setB(await rpc<Box>('core', 'safe_box', {})); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const markFine = async (f: Finding) => {
    const note = window.prompt('What was it? (optional)', '') ?? null;
    if (note === null) return;
    try { await rpc('core', 'safe_box_review', { p_fingerprint: f.fingerprint, p_note: note }); toast.success('Marked as fine'); load(); }
    catch (err: any) { toast.error(err.message); }
  };

  const head = (
    <div className="page-head"><div>
      <h1>Safe Box</h1>
      <p className="muted">Who signs in to your company and from where, new devices, people without two-step sign-in, and data exports. Owners get an email each morning about anything serious.</p>
    </div></div>
  );
  if (error) return <div className="stack">{head}<ErrorNotice title="Safe Box didn’t load" message={error} onRetry={load} /></div>;
  if (!b) return <div className="stack">{head}<SkeletonTable rows={5} columns={4} /></div>;

  const findings = showReviewed ? b.findings : b.findings.filter((f) => !f.reviewed);
  return (
    <div className="stack">
      {head}
      <div className="card stack">
        <p>{b.open === 0 ? 'Nothing needs your attention.' : <><strong className={b.open_high ? 'text-danger' : undefined}>{b.open} thing{b.open === 1 ? '' : 's'} to check</strong>{b.open_high > 0 && ` · ${b.open_high} serious`}</>}</p>
        <p className="muted">{b.backups} Last full export: {b.last_export?.at ? `${formatDate(b.last_export.at)} by ${b.last_export.by || 'someone'}` : 'never'} · <Link href="/dashboard/setup/export">Export everything</Link> · <Link href="/dashboard/backups">Backups</Link></p>
      </div>

      <div className="card stack">
        <div className="row" style={{ justifyContent: 'space-between', alignItems: 'baseline' }}>
          <h3 style={{ margin: 0 }}>To check</h3>
          <label><input type="checkbox" checked={showReviewed} onChange={(e) => setShowReviewed(e.target.checked)} /> Show ones marked fine</label>
        </div>
        {findings.length === 0 ? <p className="muted">Nothing here.</p> : (
          <div className="table-wrap"><table>
            <thead><tr><th>How serious</th><th>Who</th><th>What</th><th>When</th><th /></tr></thead>
            <tbody>{findings.map((f) => (
              <tr key={f.fingerprint}>
                <td><span className={`badge ${f.severity === 'high' ? 'badge-danger' : f.severity === 'medium' ? 'badge-warning' : ''}`}>{f.severity}</span></td>
                <td>{f.who || '—'}</td>
                <td>{f.detail}{f.review_note && <div className="muted small">Marked fine: {f.review_note}</div>}</td>
                <td>{when(f.at)}</td>
                <td>{!f.reviewed && (f.kind === 'new_device' || f.kind === 'export') && <button onClick={() => markFine(f)}>It was fine</button>}
                  {!f.reviewed && f.kind === 'no_mfa' && <Link href="/dashboard/setup/roles">Team</Link>}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </div>

      <div className="card stack">
        <h3 style={{ margin: 0 }}>Sign-ins in the last 30 days</h3>
        <div className="table-wrap"><table>
          <thead><tr><th>Person</th><th>Role</th><th>Last sign-in</th><th className="num">Sign-ins</th><th className="num">Addresses</th><th className="num">Devices</th><th>Two-step</th></tr></thead>
          <tbody>{b.people.map((p) => (
            <tr key={p.who}>
              <td>{p.who}</td><td>{p.role}</td><td>{when(p.last)}</td>
              <td className="num">{p.sign_ins_30d}</td><td className="num">{p.addresses}</td><td className="num">{p.devices}</td>
              <td>{p.two_step ? 'On' : <span className="text-danger">Off</span>}</td>
            </tr>
          ))}</tbody>
        </table></div>
      </div>
    </div>
  );
}

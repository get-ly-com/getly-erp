import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import styles from '@/styles/core.module.css';

// Public page a guarding company shares with its client: their sites, incidents, patrols and guard hours.
type Portal = { company: string; client: string; days: number;
  sites: { name: string; address: string | null; hours: number; shifts: number; scans: number; missed_patrols: number; on_duty_now: boolean }[];
  incidents: { site: string; occurred_at: string; severity: string; title: string; details: string | null; status: string; closed_note: string | null; closed_at: string | null }[] };
const when = (v: string) => new Date(v).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });

export default function GuardingPortal() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [days, setDays] = useState(30);
  const [data, setData] = useState<Portal | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    if (!token) return;
    getSupabase().rpc('guarding_portal', { p_token: token, p_days: days }).then(({ data: d, error: e }) => (e ? setError(e.message) : setData(d as Portal)));
  }, [token, days]);
  return (
    <main className={styles.portal}>
      <Head><title>{data ? `${data.client}: security report` : 'Security report'}</title><meta name="robots" content="noindex" /></Head>
      {!data && !error && <p className="muted">Loading…</p>}
      {!data && error && <div className="card"><h1>This link doesn’t work</h1><p className="muted">{error}. Ask your security provider for a new link.</p></div>}
      {data && (
        <div className="stack">
          <header>
            <p className="muted small">{data.company}</p>
            <h1>Security report for {data.client}</h1>
            <label>Period<select value={days} onChange={(e) => setDays(Number(e.target.value))}><option value={7}>Last 7 days</option><option value={30}>Last 30 days</option><option value={90}>Last 90 days</option></select></label>
          </header>
          <section className="card">
            <div className="table-wrap"><table>
              <thead><tr><th>Site</th><th>Guard hours</th><th>Shifts</th><th>Patrol scans</th><th>Missed rounds</th><th>Now</th></tr></thead>
              <tbody>{data.sites.map((s) => <tr key={s.name}><td>{s.name}<div className="muted small">{s.address || ''}</div></td><td>{s.hours}</td><td>{s.shifts}</td><td>{s.scans}</td><td>{s.missed_patrols}</td><td>{s.on_duty_now ? 'Guard on duty' : '—'}</td></tr>)}</tbody>
            </table></div>
          </section>
          <section className="card stack">
            <h2>Incidents</h2>
            {data.incidents.length === 0 ? <p className="muted">No incidents in this period.</p> : data.incidents.map((i, n) => (
              <div key={n}>
                <p><strong>{i.title}</strong> <span className={`badge ${i.severity === 'high' ? 'overdue' : i.severity === 'medium' ? 'pending' : 'active'}`}>{i.severity}</span> <span className="badge">{i.status === 'open' ? 'Open' : 'Closed'}</span></p>
                <p className="muted small">{i.site}, {when(i.occurred_at)}</p>
                {i.details && <p>{i.details}</p>}
                {i.closed_note && <p className="muted">Outcome: {i.closed_note}</p>}
              </div>
            ))}
          </section>
        </div>
      )}
    </main>
  );
}

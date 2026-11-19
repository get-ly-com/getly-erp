import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import styles from '@/styles/core.module.css';

// Public grants register. No account needed: the link is the key, and only awards the
// organisation marked public are shown. People are listed as "Individual recipient".

type Award = { number: string; recipient: string; programme: string | null; purpose: string; fund: string; amount: number; awarded_on: string; paid: number; status: string };
type Register = { organisation: string; title: string; currency: string; awards: Award[] };

export default function GrantsRegister() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [data, setData] = useState<Register | null>(null);
  const [error, setError] = useState('');
  const [query, setQuery] = useState('');

  useEffect(() => {
    if (!token) return;
    (async () => {
      const { data: result, error: err } = await getSupabase().schema('accounting').rpc('ps_public_grants', { p_token: token });
      if (err) setError(err.message || 'That didn’t work. Please try again.');
      else setData(result as Register);
    })();
  }, [token]);

  const q = query.trim().toLowerCase();
  const shown = (data?.awards || []).filter((a) => !q || [a.recipient, a.purpose, a.programme, a.fund, a.number].some((v) => (v || '').toLowerCase().includes(q)));
  const total = shown.reduce((n, a) => n + Number(a.amount), 0);

  return (
    <main className={styles.portal}>
      <Head><title>{data ? `${data.title}: ${data.organisation}` : 'Grants register'}</title></Head>
      {!data && !error && <p className="muted">Loading…</p>}
      {!data && error && <div className="card"><h1>This register isn’t available</h1><p className="muted">{error}.</p></div>}
      {data && (
        <div className="stack">
          <header>
            <p className="muted small">{data.organisation}</p>
            <h1>{data.title}</h1>
            <p className="muted">Grants awarded by {data.organisation}. {shown.length} grant{shown.length === 1 ? '' : 's'}, {money(total, data.currency)} in total.</p>
          </header>
          <label>Search<input value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Recipient, purpose or programme" /></label>
          {shown.length === 0 ? <div className="card"><p className="muted">No grants to show.</p></div> : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Date</th><th>Recipient</th><th>Purpose</th><th>Fund</th><th>Awarded</th><th>Paid</th></tr></thead>
                <tbody>{shown.map((a) => (
                  <tr key={a.number}><td>{formatDate(a.awarded_on)}<div className="muted small">{a.number}</div></td><td>{a.recipient}</td>
                    <td>{a.purpose}{a.programme && <div className="muted small">{a.programme}</div>}</td><td>{a.fund}</td>
                    <td>{money(a.amount, data.currency)}</td><td>{money(a.paid, data.currency)}</td></tr>
                ))}</tbody>
              </table>
            </div>
          )}
        </div>
      )}
    </main>
  );
}

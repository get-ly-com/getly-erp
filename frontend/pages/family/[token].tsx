import Head from 'next/head';
import { useRouter } from 'next/router';
import { Fragment, useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';

// Private family page a parent opens from the link their nursery (or any business) shared.
// No account needed: the link is the key, it expires, and it only shows this family's
// register entries and invoices.

type Rec = { type_name: string; number: number; title: string | null; status: string; created_at: string; fields: { label: string; value: string }[] };
type Inv = { number: string; date: string; due: string | null; amount: number; balance: number; currency: string | null; status: string; pay_token: string | null };
type Family = { company: string; for: string | null; expires: string; records: Rec[]; invoices: Inv[] };

const money = (n: number, c: string | null) => {
  try { return new Intl.NumberFormat(undefined, { style: 'currency', currency: c || 'USD' }).format(n); } catch { return n.toFixed(2); }
};

export default function FamilyPage() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [data, setData] = useState<Family | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    if (!token) return;
    getSupabase().rpc('ir_family', { p_token: token }).then(({ data: d, error: e }) => {
      if (e) setError(e.message || 'This link is not valid'); else setData(d as Family);
    }, () => setError('This link is not valid'));
  }, [token]);

  const owing = (data?.invoices || []).filter((i) => Number(i.balance) > 0);

  return (
    <main style={{ maxWidth: 720, margin: '0 auto', padding: '32px 16px', minHeight: '100vh' }}>
      <Head><title>{data ? `${data.company} · Family page` : 'Family page'}</title><meta name="robots" content="noindex" /></Head>
      {error ? (
        <div className="card" style={{ maxWidth: 480, margin: '80px auto', textAlign: 'center' }}>
          <h1>Link not available</h1>
          <p className="muted">{error}. Ask {data?.company || 'the business'} for a new link.</p>
        </div>
      ) : !data ? <p className="muted" style={{ textAlign: 'center', marginTop: 80 }}>Loading…</p> : (
        <div className="stack">
          <header>
            <p className="muted" style={{ margin: 0 }}>{data.company}</p>
            <h1 style={{ margin: '4px 0' }}>{data.for ? `Hello ${data.for}` : 'Your family page'}</h1>
            <p className="muted small" style={{ margin: 0 }}>This private page works until {formatDate(data.expires)}.</p>
          </header>

          <section className="card stack">
            <h2 style={{ margin: 0 }}>Fees</h2>
            {owing.length === 0 ? <p className="muted">Nothing to pay right now. Thank you.</p> : owing.map((i) => (
              <div key={i.number} style={{ display: 'flex', justifyContent: 'space-between', gap: 12, alignItems: 'center', flexWrap: 'wrap' }}>
                <div>
                  <strong>{i.number}</strong> · {money(Number(i.balance), i.currency)} to pay
                  {i.due && <span className="muted small"> · due {formatDate(i.due)}</span>}
                </div>
                {i.pay_token ? <a className="button" href={`/pay/${i.pay_token}`}>Pay</a> : <span className="muted small">Ask us how to pay</span>}
              </div>
            ))}
            {data.invoices.some((i) => Number(i.balance) <= 0) && (
              <details>
                <summary className="small">Paid invoices</summary>
                <ul className="small">
                  {data.invoices.filter((i) => Number(i.balance) <= 0).map((i) => (
                    <li key={i.number}>{i.number} · {formatDate(i.date)} · {money(Number(i.amount), i.currency)} paid</li>
                  ))}
                </ul>
              </details>
            )}
          </section>

          <section className="stack">
            <h2 style={{ margin: 0 }}>Daily updates</h2>
            {data.records.length === 0 ? <p className="muted">No updates yet.</p> : data.records.map((r) => (
              <article key={`${r.type_name}-${r.number}`} className="card">
                <p className="muted small" style={{ margin: 0 }}>{r.type_name} · {formatDate(r.created_at)}</p>
                {r.title && <h3 style={{ margin: '4px 0 8px' }}>{r.title}</h3>}
                <dl style={{ display: 'grid', gridTemplateColumns: 'max-content 1fr', gap: '4px 12px', margin: 0 }}>
                  {r.fields.map((f) => (
                    <Fragment key={f.label}><dt className="muted">{f.label}</dt><dd style={{ margin: 0, whiteSpace: 'pre-wrap' }}>{f.value}</dd></Fragment>
                  ))}
                </dl>
              </article>
            ))}
          </section>
        </div>
      )}
    </main>
  );
}

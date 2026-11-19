import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/core.module.css';

// Public page a tenant opens from the private link on their lease. No account needed: the link is
// the key, and it only shows this one lease. A repair request becomes a field service job.

type Portal = {
  company: string; tenant: string; unit: string; address: string | null; rent: number; due_day: number; currency: string;
  balance: number; overdue: number; deposit_held: number;
  invoices: { number: string; period: string; due_date: string; amount: number; open: number; status: string }[];
  repairs: { number: number; title: string; status: string; created_at: string }[];
};

const call = async (name: string, args: Record<string, unknown>) => {
  const { data, error } = await getSupabase().schema('accounting').rpc(name, args);
  if (error) throw new Error(error.message || 'That didn’t work. Please try again.');
  return data;
};

const JOB: Record<string, string> = { new: 'Received', scheduled: 'Booked in', travelling: 'On the way', on_site: 'Being fixed', completed: 'Done', cancelled: 'Closed' };

export default function TenantPortal() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [data, setData] = useState<Portal | null>(null);
  const [error, setError] = useState('');
  const [sent, setSent] = useState<number | null>(null);
  const [form, setForm] = useState({ title: '', description: '', urgent: false });
  const { busy, run } = useSubmit();

  const load = () => call('portal_tenant', { p_token: token }).then((d: Portal) => setData(d)).catch((err) => setError(err.message));
  useEffect(() => { if (token) load(); }, [token]);

  const fmt = (n: number) => {
    try { return Number(n).toLocaleString(undefined, { style: 'currency', currency: data?.currency || 'USD' }); }
    catch { return Number(n).toFixed(2); }
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        setError('');
        const r = await call('portal_tenant_repair', { p_token: token, p_data: form });
        setSent(Number(r?.number));
        setForm({ title: '', description: '', urgent: false });
        await load();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <main className={styles.portal}>
      <Head><title>{data ? `Your tenancy with ${data.company}` : 'Your tenancy'}</title><meta name="robots" content="noindex" /></Head>
      {!data && !error && <p className="muted">Loading…</p>}
      {!data && error && <div className="card"><h1>This link doesn’t work</h1><p className="muted">{error}. Ask your landlord to send you a new link.</p></div>}
      {data && (
        <div className="stack">
          <header>
            <p className="muted small">{data.company}</p>
            <h1>Hello {data.tenant}</h1>
            <p className="muted">{data.unit}{data.address ? ` · ${data.address}` : ''} · Rent {fmt(data.rent)} a month, due on day {data.due_day}</p>
          </header>

          <div className="stats">
            <div className="card"><span className="muted small">You owe</span><strong>{fmt(data.balance)}</strong>{Number(data.overdue) > 0 && <span className="small">{fmt(data.overdue)} is past due</span>}</div>
            <div className="card"><span className="muted small">Deposit held for you</span><strong>{fmt(data.deposit_held)}</strong></div>
          </div>

          <div className="card table-wrap">
            <h2>Rent invoices</h2>
            {data.invoices.length === 0 ? <p className="muted">No invoices yet.</p> : (
              <table>
                <thead><tr><th>Invoice</th><th>Due</th><th className="num">Amount</th><th className="num">Still to pay</th></tr></thead>
                <tbody>
                  {data.invoices.map((i) => (
                    <tr key={i.number}><td>{i.number}</td><td>{formatDate(i.due_date)}</td><td className="num">{fmt(i.amount)}</td>
                      <td className="num">{Number(i.open) > 0 ? <strong>{fmt(i.open)}</strong> : 'Paid'}</td></tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>

          <form className="card stack" onSubmit={submit}>
            <h2>Ask for a repair</h2>
            {sent !== null && <p role="status"><strong>Thanks, we have your request (job {sent}).</strong> <span className="muted">We’ll be in touch to book a time.</span></p>}
            <label>What needs fixing?<input required maxLength={120} placeholder="Kitchen tap is leaking" value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} /></label>
            <label>More detail (optional)<textarea rows={3} maxLength={3000} placeholder="Where it is, when it started, best times to visit" value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} /></label>
            <label className="small"><input type="checkbox" checked={form.urgent} onChange={(e) => setForm({ ...form, urgent: e.target.checked })} /> It’s urgent (water, heating, security)</label>
            {error && <p className="error">{error}</p>}
            <div><button className="primary" disabled={busy}>Send request</button></div>
          </form>

          {data.repairs.length > 0 && (
            <div className="card">
              <h2>Your requests</h2>
              {data.repairs.map((r) => <div key={r.number} className="small">{formatDate(r.created_at.slice(0, 10))} · {r.title} · <strong>{JOB[r.status] || r.status}</strong></div>)}
            </div>
          )}
          <p className="muted small">Sent through Get-ly on behalf of {data.company}. Only people with this link can see this page.</p>
        </div>
      )}
    </main>
  );
}

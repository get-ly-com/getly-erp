import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import p from '@/styles/public.module.css';

// Public: a customer's private field service page. No login; the link itself is the key.
const TOKEN = /^[0-9a-f]{64}$/;
const STATUS: Record<string, string> = { new: 'Asked for', scheduled: 'Booked', travelling: 'On the way', on_site: 'Technician on site' };
const failure = (err: any) => (err?.code === 'P0001' ? err.message : 'Something went wrong. Please try again.');

export default function FieldPortal() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [data, setData] = useState<any>(null);
  const [missing, setMissing] = useState('');
  const [form, setForm] = useState({ problem: '', equipment_id: '', agreement_id: '', phone: '', address: '', urgent: false });
  const [sent, setSent] = useState<any>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  const load = () => getSupabase().schema('field').rpc('portal_by_token', { p_token: token }).then(({ data: d, error: err }) => {
    if (err) setMissing(failure(err));
    else if (!d) setMissing('This link is not available. Ask the company for a new one.');
    else setData(d);
  });
  useEffect(() => {
    if (!router.isReady) return;
    if (!TOKEN.test(token)) { setMissing('This link is not available. Ask the company for a new one.'); return; }
    load();
  }, [router.isReady, token]);

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    setBusy(true); setError('');
    const { data: d, error: err } = await getSupabase().schema('field').rpc('portal_request', {
      p_token: token, p_data: { ...form, urgent: form.urgent ? 'true' : 'false' }
    });
    setBusy(false);
    if (err) { setError(failure(err)); return; }
    setSent(d);
    setForm({ problem: '', equipment_id: '', agreement_id: '', phone: '', address: '', urgent: false });
    load();
  };

  return (
    <div className={p.page}>
      <Head><title>{data ? `${data.company} · Your service` : 'Your service'}</title><meta name="robots" content="noindex" /></Head>
      <div className={p.narrow} style={{ display: 'grid', gap: 16 }}>
        {missing ? <div className={`${p.panel} ${p.message}`}><h3>{missing}</h3></div> : !data ? (
          <div className={p.panel}>Loading…</div>
        ) : (
          <>
            <div className={p.panel}>
              <p className="muted" style={{ margin: 0 }}>{data.company}</p>
              <h1 style={{ margin: '4px 0' }}>Hello {data.customer}</h1>
              <p className="muted" style={{ margin: 0 }}>This private page works until {data.expires_on}.</p>
            </div>

            <div className={p.panel}>
              <h2>Coming up</h2>
              {data.upcoming.length === 0 ? <p className="muted">No visits booked.</p> : data.upcoming.map((j: any) => (
                <p key={j.number}><strong>{j.title}</strong> ({j.number}) · {STATUS[j.status] || j.status}
                  {j.date ? ` · ${j.date}${j.from ? ` ${j.from}` : ''}${j.to ? `–${j.to}` : ''}` : ' · date to be agreed'}
                  {' '}<a href={`/job/${j.token}`}>Follow</a></p>
              ))}
            </div>

            {data.agreements.length > 0 && (
              <div className={p.panel}>
                <h2>Your service agreements</h2>
                {data.agreements.map((a: any) => (
                  <p key={a.id}><strong>{a.title}</strong>
                    {a.allowance?.visits_left != null && ` · ${a.allowance.visits_left} of ${a.allowance.visits_allowed} visits left`}
                    {a.allowance?.hours_left != null && ` · ${a.allowance.hours_left} of ${a.allowance.hours_allowed} hours left`}
                    {a.allowance?.period_ends && ` (until ${a.allowance.period_ends})`}
                    {a.next_visit && ` · next visit ${a.next_visit}`}</p>
                ))}
              </div>
            )}

            <div className={p.panel}>
              <h2>Your equipment</h2>
              {data.equipment.length === 0 ? <p className="muted">None on record.</p> : data.equipment.map((e: any) => (
                <p key={e.id}><strong>{[e.make, e.model, e.kind].filter(Boolean).join(' ')}</strong>
                  {e.serial_number && ` · serial ${e.serial_number}`}{e.location && ` · ${e.location}`}
                  {e.last_service_on && ` · last service ${e.last_service_on}`}{e.next_service_on && ` · next due ${e.next_service_on}`}
                  {e.warranty_ends && ` · warranty until ${e.warranty_ends}`}</p>
              ))}
            </div>

            <div className={p.panel}>
              <h2>Ask for a visit</h2>
              {sent && <p><strong>Thanks. We have your request ({sent.number}).</strong> We will be in touch to book a time.</p>}
              <form onSubmit={submit} style={{ display: 'grid', gap: 10 }}>
                <label>What needs doing?<textarea required minLength={5} maxLength={2000} value={form.problem} onChange={(e) => setForm({ ...form, problem: e.target.value })} /></label>
                {data.equipment.length > 0 && (
                  <label>Which equipment?<select value={form.equipment_id} onChange={(e) => setForm({ ...form, equipment_id: e.target.value })}>
                    <option value="">Not sure / other</option>
                    {data.equipment.map((e: any) => <option key={e.id} value={e.id}>{[e.make, e.model, e.kind].filter(Boolean).join(' ')}</option>)}
                  </select></label>
                )}
                {data.agreements.length > 0 && (
                  <label>Under an agreement?<select value={form.agreement_id} onChange={(e) => setForm({ ...form, agreement_id: e.target.value })}>
                    <option value="">No</option>
                    {data.agreements.map((a: any) => <option key={a.id} value={a.id}>{a.title}</option>)}
                  </select></label>
                )}
                <label>Phone to reach you (optional)<input maxLength={40} value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} /></label>
                <label>Address if different (optional)<input maxLength={500} value={form.address} onChange={(e) => setForm({ ...form, address: e.target.value })} /></label>
                <label><input type="checkbox" checked={form.urgent} onChange={(e) => setForm({ ...form, urgent: e.target.checked })} /> It is urgent</label>
                {error && <p role="alert" style={{ color: 'var(--danger, #b00020)' }}>{error}</p>}
                <button className="button" disabled={busy}>{busy ? 'Sending…' : 'Send request'}</button>
              </form>
            </div>

            {data.history.length > 0 && (
              <div className={p.panel}>
                <h2>Past visits</h2>
                {data.history.map((j: any) => (
                  <p key={j.number}><strong>{j.date}</strong> · {j.title} <a href={`/job/${j.token}`}>Details</a>
                    {j.work_summary && <><br /><span className="muted">{j.work_summary}</span></>}</p>
                ))}
              </div>
            )}
          </>
        )}
      </div>
    </div>
  );
}

import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import p from '@/styles/public.module.css';

// Public: a job offered to an outside contractor. No login; the link only opens this one job.
const TOKEN = /^[0-9a-f]{64}$/;
const STATUS: Record<string, string> = {
  offered: 'Offered to you', accepted: 'You accepted', declined: 'You turned it down', on_the_way: 'You are on the way',
  on_site: 'You are on site', done: 'Done'
};
const failure = (err: any) => (err?.code === 'P0001' ? err.message : 'Something went wrong. Please try again.');

export default function ContractorJob() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [job, setJob] = useState<any>(null);
  const [missing, setMissing] = useState('');
  const [note, setNote] = useState('');
  const [notes, setNotes] = useState('');
  const [minutes, setMinutes] = useState('');
  const [amount, setAmount] = useState('');
  const [reference, setReference] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  const field = () => getSupabase().schema('field');
  useEffect(() => {
    if (!router.isReady) return;
    if (!TOKEN.test(token)) { setMissing('This link is not available.'); return; }
    field().rpc('contractor_by_token', { p_token: token }).then(({ data, error: err }) => {
      if (err) setMissing(failure(err));
      else if (!data) setMissing('This link is not available. The offer may have been taken back or run out.');
      else setJob(data);
    });
  }, [router.isReady, token]);

  const call = async (name: string, args: Record<string, unknown>) => {
    setBusy(true); setError('');
    const { data, error: err } = await field().rpc(name, { p_token: token, ...args });
    setBusy(false);
    if (err) setError(failure(err));
    else if (data) setJob(data);
  };
  const respond = (action: string) => call('contractor_respond', { p_action: action, p_note: note });
  const complete = (event: FormEvent) => { event.preventDefault(); call('contractor_complete', { p_notes: notes, p_minutes: minutes ? Number(minutes) : null }); };
  const bill = (event: FormEvent) => { event.preventDefault(); call('contractor_bill', { p_amount: Number(amount), p_reference: reference }); };

  return (
    <div className={p.page}>
      <Head><title>{job ? `${job.title} · ${job.company}` : 'Job offer'}</title><meta name="robots" content="noindex" /></Head>
      <div className={p.narrow} style={{ display: 'grid', gap: 16 }}>
        {missing ? <div className={`${p.panel} ${p.message}`}><h3>{missing}</h3></div> : !job ? <div className={p.panel}>Loading…</div> : (
          <>
            <div className={p.panel}>
              <p className="muted" style={{ margin: 0 }}>{job.company} · {job.number} · for {job.contractor}</p>
              <h1 style={{ margin: '4px 0' }}>{job.title}</h1>
              <p><strong>{STATUS[job.status] || job.status}</strong></p>
              {job.message && <p>{job.message}</p>}
              <p>{job.job_type && <>{job.job_type} · </>}{job.priority !== 'normal' && <>Priority {job.priority} · </>}
                {job.date ? `${job.date}${job.from ? ` ${job.from}` : ''}${job.to ? `–${job.to}` : ''}` : 'Date to be agreed'}</p>
              {job.site_address && <p>Address: {job.site_address}</p>}
              <p>Customer: {job.customer_name}{job.customer_phone && <> · <a href={`tel:${job.customer_phone}`}>{job.customer_phone}</a></>}</p>
              {job.rate != null && <p>Rate: {job.rate} per {job.rate_unit}</p>}
              {job.description && <p style={{ whiteSpace: 'pre-wrap' }}>{job.description}</p>}
            </div>

            {error && <div className={p.panel} role="alert"><strong>{error}</strong></div>}

            {job.status === 'offered' && (
              <div className={p.panel} style={{ display: 'grid', gap: 10 }}>
                <label>Note to the office (optional)<input maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} /></label>
                <div style={{ display: 'flex', gap: 8 }}>
                  <button className="button" disabled={busy} onClick={() => respond('accept')}>Accept the job</button>
                  <button className="button ghost" disabled={busy} onClick={() => respond('decline')}>Turn it down</button>
                </div>
              </div>
            )}

            {['accepted', 'on_the_way', 'on_site'].includes(job.status) && (
              <div className={p.panel} style={{ display: 'grid', gap: 10 }}>
                <div style={{ display: 'flex', gap: 8 }}>
                  {job.status === 'accepted' && <button className="button ghost" disabled={busy} onClick={() => respond('on_the_way')}>I am on the way</button>}
                  {job.status !== 'on_site' && <button className="button ghost" disabled={busy} onClick={() => respond('on_site')}>I am on site</button>}
                </div>
                <form onSubmit={complete} style={{ display: 'grid', gap: 10 }}>
                  <h2>Finish the job</h2>
                  <label>What did you do?<textarea required minLength={5} maxLength={4000} value={notes} onChange={(e) => setNotes(e.target.value)} /></label>
                  <label>Time spent (minutes)<input type="number" min={0} max={10080} value={minutes} onChange={(e) => setMinutes(e.target.value)} /></label>
                  <button className="button" disabled={busy}>Mark as done</button>
                </form>
              </div>
            )}

            {job.status === 'done' && (
              <div className={p.panel} style={{ display: 'grid', gap: 10 }}>
                <p><strong>Your notes:</strong> {job.completion_notes}</p>
                {job.bill_status === 'entered' ? <p>Your bill of {job.bill_amount} has been entered by the office.</p> : (
                  <form onSubmit={bill} style={{ display: 'grid', gap: 10 }}>
                    <h2>Send your bill</h2>
                    {job.bill_amount != null && <p className="muted">Sent: {job.bill_amount}{job.bill_reference ? ` (${job.bill_reference})` : ''}. You can correct it until the office enters it.</p>}
                    <label>Amount<input type="number" min={0.01} step="0.01" required value={amount} onChange={(e) => setAmount(e.target.value)} /></label>
                    <label>Your invoice number (optional)<input maxLength={100} value={reference} onChange={(e) => setReference(e.target.value)} /></label>
                    <button className="button" disabled={busy}>Send bill</button>
                  </form>
                )}
              </div>
            )}
          </>
        )}
      </div>
    </div>
  );
}

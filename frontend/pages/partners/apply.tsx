import { useState } from 'react';
import Head from 'next/head';
import { KINDS } from '@/lib/partnerScale';
import { COUNTRIES } from '@/lib/shieldScreen';
import { getSupabase } from '@/lib/supabase';

// Public page: anyone worldwide can apply to sell ErpJoy. No sign-in needed.
const EMPTY = { kind: '', company_name: '', contact_name: '', email: '', phone: '', website: '', country: '', sales_staff: '', current_clients: '', erp_experience: 'no', trades: '', pitch: '' };

export default function PartnerApply() {
  const [f, setF] = useState(EMPTY);
  const [busy, setBusy] = useState(false);
  const [result, setResult] = useState('');
  const [error, setError] = useState('');
  const set = (k: keyof typeof EMPTY) => (e: { target: { value: string } }) => setF({ ...f, [k]: e.target.value });

  const submit = async (e: React.FormEvent) => {
    e.preventDefault();
    setBusy(true); setError('');
    const payload = { ...f, country: f.country.trim().toUpperCase(),
      trades: f.trades.split(',').map((t) => t.trim()).filter(Boolean),
      sales_staff: Number(f.sales_staff) || 0, current_clients: Number(f.current_clients) || 0 };
    const { data, error: err } = await getSupabase().schema('distribution').rpc('apply', { p: payload });
    setBusy(false);
    if (err) { setError(err.message || 'Something went wrong. Please try again.'); return; }
    const s = (data as { status: string })?.status;
    setResult(s === 'approved' ? "You're in. We've approved you as a Referral partner. We'll email you how to sign in."
      : s === 'already_applied' ? 'We already have an application from this email. We will be in touch.'
      : 'Thanks. Your application is in review and we will reply by email.');
  };

  return (
    <main style={{ maxWidth: 640, margin: '40px auto', padding: 16, fontFamily: 'system-ui, sans-serif' }}>
      <Head><title>Become an ErpJoy partner</title></Head>
      <h1>Become an ErpJoy partner</h1>
      <p>For accountants, consultants, resellers and anyone who knows business owners. You start at 10% of what each customer pays in their first year. Higher levels earn up to 40%, and a share of later years too.</p>
      {result ? <p role="status"><b>{result}</b></p> : (
        <form onSubmit={submit} style={{ display: 'grid', gap: 10 }}>
          <label>What do you do?<select required value={f.kind} onChange={set('kind')}><option value="">Choose one</option>{Object.entries(KINDS).map(([v, t]) => <option key={v} value={v}>{t}</option>)}</select></label>
          <label>Company name<input required value={f.company_name} onChange={set('company_name')} /></label>
          <label>Your name<input value={f.contact_name} onChange={set('contact_name')} /></label>
          <label>Email<input required type="email" value={f.email} onChange={set('email')} /></label>
          <label>Phone<input value={f.phone} onChange={set('phone')} /></label>
          <label>Website<input type="url" placeholder="https://" value={f.website} onChange={set('website')} /></label>
          <label>Country<select required value={f.country} onChange={set('country')} suppressHydrationWarning><option value="">Choose your country</option>{COUNTRIES.map((c) => <option key={c.code} value={c.code} suppressHydrationWarning>{c.name}</option>)}</select></label>
          <label>Sales staff<input type="number" min={0} value={f.sales_staff} onChange={set('sales_staff')} /></label>
          <label>Business clients you serve today<input type="number" min={0} value={f.current_clients} onChange={set('current_clients')} /></label>
          <label>Have you sold business software before?
            <select value={f.erp_experience} onChange={set('erp_experience')}><option value="no">No</option><option value="yes">Yes</option></select></label>
          <label>Trades you know (comma separated)<input placeholder="retail, cleaning, clinics" value={f.trades} onChange={set('trades')} /></label>
          <label>Why you?<textarea rows={4} maxLength={2000} value={f.pitch} onChange={set('pitch')} /></label>
          {error && <p role="alert">{error}</p>}
          <button type="submit" disabled={busy}>{busy ? 'Sending…' : 'Apply'}</button>
        </form>
      )}
    </main>
  );
}

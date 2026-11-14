import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';

// Public page: book a parking space online. No sign-in. Payment is taken on arrival.
const pub = async (fn: string, args: Record<string, unknown>): Promise<any> => {
  const { data, error } = await getSupabase().schema('commerce').rpc(fn, args);
  if (error) throw new Error(error.message);
  return data;
};

const money = (v: number, cur: string) => {
  try { return new Intl.NumberFormat(undefined, { style: 'currency', currency: cur }).format(v); } catch { return `${cur} ${v}`; }
};

export default function ParkBooking() {
  const router = useRouter();
  const tenant = router.query.tenant as string | undefined;
  const [info, setInfo] = useState<any>(null);
  const [problem, setProblem] = useState('');
  const [f, setF] = useState({ lot: '', plate: '', name: '', phone: '', email: '', starts_at: '', ends_at: '' });
  const [price, setPrice] = useState<number | null>(null);
  const [done, setDone] = useState<any>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (!tenant) return;
    pub('pk_public_lots', { p_tenant: tenant }).then((d: any) => { setInfo(d); setF((x) => ({ ...x, lot: d?.lots?.[0]?.id || '' })); }).catch(() => setProblem('This booking page is not available.'));
  }, [tenant]);

  useEffect(() => {
    setPrice(null);
    if (!tenant || !f.lot || !f.starts_at || !f.ends_at) return;
    const t = setTimeout(() => {
      pub('pk_public_quote', { p_tenant: tenant, p_lot: f.lot, p_from: new Date(f.starts_at).toISOString(), p_to: new Date(f.ends_at).toISOString() })
        .then((p: any) => setPrice(Number(p))).catch(() => setPrice(null));
    }, 300);
    return () => clearTimeout(t);
  }, [tenant, f.lot, f.starts_at, f.ends_at]);

  const set = (k: string, v: string) => setF((x) => ({ ...x, [k]: v }));
  const book = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true); setProblem('');
    try {
      setDone(await pub('pk_public_book', { p_tenant: tenant, p_lot: f.lot,
        p_data: { ...f, starts_at: new Date(f.starts_at).toISOString(), ends_at: new Date(f.ends_at).toISOString() } }));
    } catch (err: any) { setProblem(err.message); } finally { setBusy(false); }
  };

  return (
    <main style={{ maxWidth: 520, margin: '0 auto', padding: 16, fontFamily: 'system-ui, sans-serif' }}>
      <Head><title>Book parking</title></Head>
      <h1>{info?.company ? `Book parking at ${info.company}` : 'Book parking'}</h1>
      {problem && <p style={{ color: '#b42318' }}>{problem}</p>}
      {done ? (
        <div>
          <h2>You&apos;re booked</h2>
          <p>Booking code <b style={{ fontSize: 20, letterSpacing: 2 }}>{done.code}</b> for {done.plate} at {done.lot}.</p>
          <p>{new Date(done.starts_at).toLocaleString()} to {new Date(done.ends_at).toLocaleString()}. Price {money(Number(done.price), info.currency)}, paid when you arrive.</p>
          <p>Drive up as normal. Your vehicle number is recognised at the gate.</p>
        </div>
      ) : info && info.lots.length === 0 ? (
        <p>Online booking isn&apos;t open right now.</p>
      ) : info && (
        <form onSubmit={book} style={{ display: 'grid', gap: 12 }}>
          <label>Car park<br /><select value={f.lot} onChange={(e) => set('lot', e.target.value)} required>{info.lots.map((l: any) => <option key={l.id} value={l.id}>{l.name}</option>)}</select></label>
          <label>Arriving<br /><input type="datetime-local" required value={f.starts_at} onChange={(e) => set('starts_at', e.target.value)} /></label>
          <label>Leaving<br /><input type="datetime-local" required value={f.ends_at} onChange={(e) => set('ends_at', e.target.value)} /></label>
          <label>Vehicle number<br /><input required value={f.plate} onChange={(e) => set('plate', e.target.value)} /></label>
          <label>Your name<br /><input required value={f.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Phone<br /><input value={f.phone} onChange={(e) => set('phone', e.target.value)} /></label>
          <label>Email<br /><input type="email" value={f.email} onChange={(e) => set('email', e.target.value)} /></label>
          {price != null && <p>Price: <b>{money(price, info.currency)}</b></p>}
          <button type="submit" disabled={busy}>{busy ? 'Booking…' : 'Book'}</button>
        </form>
      )}
    </main>
  );
}

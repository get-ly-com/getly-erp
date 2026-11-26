import { FormEvent, useEffect, useState } from 'react';
import { fmtDate, fmtMoney, publicRpc, PublicShell, usePublicData } from '@/components/PublicPage';

// Online insurance quote: pick a product, answer a few questions, see the price, leave details and accept.
export default function QuotePage() {
  const { token, data, error } = usePublicData<any>('ins_public_catalog');
  const [form, setForm] = useState<any>({ answers: {} });
  const [price, setPrice] = useState<any | null>(null);
  const [saved, setSaved] = useState<any | null>(null);
  const [note, setNote] = useState('');
  const product = data?.products.find((p: any) => p.id === form.product_id);

  useEffect(() => {
    setPrice(null);
    if (!product || !form.sum_insured || product.questions.some((q: any) => !form.answers[q.id])) return;
    const t = setTimeout(async () => {
      try { setPrice(await publicRpc('ins_public_quote', { p_token: token, p_data: form, p_save: false })); setNote(''); } catch (err: any) { setNote(err.message); }
    }, 300);
    return () => clearTimeout(t);
  }, [JSON.stringify(form)]);

  const save = async (e: FormEvent) => {
    e.preventDefault();
    try { setSaved(await publicRpc('ins_public_quote', { p_token: token, p_data: form, p_save: true })); setNote(''); } catch (err: any) { setNote(err.message); }
  };
  const accept = async () => {
    try { await publicRpc('ins_public_accept', { p_quote_token: saved.quote_token }); setSaved({ ...saved, accepted: true }); } catch (err: any) { setNote(err.message); }
  };

  return (
    <PublicShell title={data ? `${data.company}: get a quote` : 'Get a quote'} error={error} loading={!data}>
      {data && (
        <div className="stack">
          <header><p className="muted small">{data.company}</p><h1>Get a quote</h1></header>
          {saved ? (
            <div className="card">
              <h2>Quote {saved.number}: {fmtMoney(saved.premium, data.currency)}</h2>
              <p className="small">Valid until {fmtDate(saved.valid_until)}.</p>
              {saved.accepted ? <p>Thank you. We will contact you to start your cover.</p> : <button className="primary" onClick={accept}>Accept this quote</button>}
            </div>
          ) : (
            <form className="card" onSubmit={save}>
              <label>Cover<select required value={form.product_id || ''} onChange={(e) => setForm({ ...form, product_id: e.target.value, answers: {} })}><option value="">Choose…</option>
                {data.products.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
              {product?.description && <p className="small muted">{product.description}</p>}
              {product && <>
                <label>Amount to insure<input required type="number" min="1" value={form.sum_insured || ''} onChange={(e) => setForm({ ...form, sum_insured: e.target.value })} /></label>
                {product.questions.map((q: any) => (
                  <label key={q.id}>{q.question}<select required value={form.answers[q.id] || ''} onChange={(e) => setForm({ ...form, answers: { ...form.answers, [q.id]: e.target.value } })}>
                    <option value="">Choose…</option>{q.options.map((o: string) => <option key={o} value={o}>{o}</option>)}</select></label>
                ))}
              </>}
              {price && <p><strong>{fmtMoney(price.premium, data.currency)}</strong> for {price.months} months</p>}
              {price && <>
                <label>Your name<input required value={form.name || ''} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
                <label>Email<input required type="email" value={form.email || ''} onChange={(e) => setForm({ ...form, email: e.target.value })} /></label>
                <label>Phone<input value={form.phone || ''} onChange={(e) => setForm({ ...form, phone: e.target.value })} /></label>
                <button className="primary">Save my quote</button>
              </>}
              {note && <p className="error small">{note}</p>}
            </form>
          )}
        </div>
      )}
    </PublicShell>
  );
}

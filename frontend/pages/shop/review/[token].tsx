import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';
import { lookProps, useShopLook } from '@/lib/shopLook';

// Public: a buyer opens this from the review request email. The token in the link is the only key,
// and it only reaches the products in that one order.
const call = async (name: string, args: Record<string, unknown>) => {
  const { data, error } = await getSupabase().schema('commerce').rpc(name, args);
  if (error) throw new Error(error.code === 'P0001' ? error.message : 'Something went wrong. Please try again.');
  return data as any;
};

type Item = { item_id: string; name: string; photo_url: string | null; rating: number | null; title: string | null; body: string | null };
type Form = { shop: string; slug: string | null; order_number: number; name: string | null; answered: boolean; items: Item[] };
type Answer = { rating: number; title: string; body: string };

export default function ReviewPage() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [form, setForm] = useState<Form | null>(null);
  const look = useShopLook({ slug: form?.slug });
  const [missing, setMissing] = useState('');
  const [name, setName] = useState('');
  const [answers, setAnswers] = useState<Record<string, Answer>>({});
  const [error, setError] = useState('');
  const [done, setDone] = useState<{ published: boolean } | null>(null);
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!router.isReady) return;
    if (!/^[0-9a-f]{32}$/.test(token)) { setMissing('This review link isn’t valid'); return; }
    call('review_form', { p_token: token }).then((f: Form) => {
      setForm(f);
      setName(f.name || '');
      setAnswers(Object.fromEntries(f.items.map((i) => [i.item_id, { rating: i.rating || 0, title: i.title || '', body: i.body || '' }])));
    }).catch((err) => setMissing(err.message));
  }, [router.isReady, token]);

  const set = (id: string, patch: Partial<Answer>) => setAnswers((a) => ({ ...a, [id]: { ...a[id], ...patch } }));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setError('');
      try {
        const result = await call('review_submit', {
          p_token: token,
          p_data: { name, reviews: Object.entries(answers).filter(([, a]) => a.rating > 0).map(([item_id, a]) => ({ item_id, ...a })) }
        });
        setDone(result);
        window.scrollTo({ top: 0 });
      } catch (err: any) { setError(err.message); }
    });
  };

  if (missing) {
    return (
      <div className={s.store} {...lookProps(look)}>
        <Head><title>Review</title><meta name="robots" content="noindex" /></Head>
        <main className={s.storeMain}><div className={`card ${s.done}`}><Icon name="info" size={28} /><h1 style={{ margin: 0 }}>{missing}</h1><p className="muted">Please check the link in your email.</p></div></main>
      </div>
    );
  }

  return (
    <div className={s.store} {...lookProps(look)}>
      <Head><title>{form ? `Review your order from ${form.shop}` : 'Review'}</title><meta name="robots" content="noindex" /></Head>
      <header className={s.storeHead}>
        <div className={s.storeHeadIn}>
          <span className={s.storeName}><span className={s.logo}>{(form?.shop || 'S').trim().charAt(0).toUpperCase()}</span><span>{form?.shop || <Skeleton width={140} />}</span></span>
        </div>
      </header>
      <main className={s.storeMain}>
        {!form ? <Skeleton height={240} radius={12} /> : done ? (
          <div className={`card ${s.done}`}>
            <Icon name="paid" size={32} />
            <h1 style={{ margin: 0 }}>Thank you for your review</h1>
            <p className="muted" style={{ margin: 0 }}>{done.published ? 'It’s on the shop now.' : 'The shop checks reviews before they appear, so it may take a little while to show.'}</p>
            {form.slug && <a className="button primary" href={`/shop/${form.slug}`}>Back to the shop</a>}
          </div>
        ) : (
          <form onSubmit={submit} className="stack" style={{ maxWidth: 640, margin: '0 auto' }}>
            <div>
              <h1 style={{ marginBottom: 4 }}>How was your order #{form.order_number}?</h1>
              <p className="muted" style={{ marginTop: 0 }}>Rate what you bought. You can skip anything you’d rather not review{form.answered ? ', and change what you wrote before' : ''}.</p>
            </div>
            {form.items.map((item) => {
              const a = answers[item.item_id] || { rating: 0, title: '', body: '' };
              return (
                <section key={item.item_id} className="card stack">
                  <div style={{ display: 'flex', gap: 12, alignItems: 'center' }}>
                    {item.photo_url && <img src={item.photo_url} alt="" width={56} height={56} style={{ objectFit: 'cover', borderRadius: 8 }} referrerPolicy="no-referrer" />}
                    <h2 style={{ margin: 0, fontSize: 18 }}>{item.name}</h2>
                  </div>
                  <div role="radiogroup" aria-label={`Stars for ${item.name}`} style={{ display: 'flex', gap: 4 }}>
                    {[1, 2, 3, 4, 5].map((n) => (
                      <button key={n} type="button" role="radio" aria-checked={a.rating === n} aria-label={`${n} ${n === 1 ? 'star' : 'stars'}`}
                        onClick={() => set(item.item_id, { rating: n })}
                        style={{ all: 'unset', cursor: 'pointer', fontSize: 30, lineHeight: 1, color: n <= a.rating ? '#d99a00' : '#c9c9cf' }}>★</button>
                    ))}
                  </div>
                  {a.rating > 0 && <>
                    <label>Headline<input maxLength={120} value={a.title} onChange={(e) => set(item.item_id, { title: e.target.value })} placeholder="Optional" /></label>
                    <label>Your review<textarea rows={4} maxLength={3000} value={a.body} onChange={(e) => set(item.item_id, { body: e.target.value })} placeholder="What did you like, or not?" /></label>
                  </>}
                </section>
              );
            })}
            <section className="card">
              <label>Your name, as shown with the review<input required maxLength={80} value={name} onChange={(e) => setName(e.target.value)} />
                <span className="muted small">Only your first name and initial are shown.</span>
              </label>
            </section>
            {error && <p className="error">{error}</p>}
            <div className="form-actions"><button className="primary" disabled={busy || !Object.values(answers).some((a) => a.rating > 0)}>Send my review</button></div>
          </form>
        )}
      </main>
    </div>
  );
}

import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import p from '@/styles/public.module.css';

// A company's public help centre: /help/<chat key>. Articles with search and "was this helpful", a contact form that
// suggests articles while people type and opens a ticket, and a ticket page (?t=<token>) to follow and reply.
// Everything goes through the public help_* functions, which check the key and that the help centre is switched on.

const call = async <T,>(name: string, args: Record<string, unknown>): Promise<T> => {
  const { data, error } = await getSupabase().rpc(name, args);
  if (error) throw new Error(error.message || 'Something went wrong. Please try again.');
  return data as T;
};

type Info = { company: string; title: string | null; intro: string | null; colour: string | null; chat: boolean;
  categories: { id: string; name: string; description: string | null; count: number }[]; popular: { title: string; slug: string }[];
  fields: { key: string; label: string; kind: string; options: string[] | null }[] };
type Card = { title: string; slug: string; excerpt?: string };
type Article = { title: string; slug: string; body: string; updated_at: string; category: { id: string; name: string } | null; related: Card[] };
type Ticket = { number: number; subject: string; status: string; created_at: string; company: string; can_reply: boolean; can_rate: boolean; rating: number | null;
  messages: { id: number; from: 'you' | 'team'; author: string | null; body: string; at: string }[] };

const STATUS: Record<string, string> = { new: 'Received', open: 'Received', in_progress: 'Being worked on', waiting: 'Waiting for you', solved: 'Solved', closed: 'Closed' };
const paras = (text: string) => text.split(/\n{2,}/).map((t, i) => <p key={i} style={{ whiteSpace: 'pre-wrap' }}>{t}</p>);

export default function HelpCentre() {
  const router = useRouter();
  const key = typeof router.query.key === 'string' ? router.query.key : '';
  const slug = typeof router.query.a === 'string' ? router.query.a : '';
  const token = typeof router.query.t === 'string' ? router.query.t : '';
  const category = typeof router.query.c === 'string' ? router.query.c : '';
  const contact = router.query.contact === '1';
  const [info, setInfo] = useState<Info | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    if (!key) return;
    call<Info>('help_info', { p_key: key }).then(setInfo).catch((e) => setError(e.message));
  }, [key]);

  const base = `/help/${encodeURIComponent(key)}`;
  const title = info?.title || (info ? `${info.company} help centre` : 'Help centre');
  const shell = (body: React.ReactNode) => (
    <div className={p.page}>
      <Head><title>{title}</title></Head>
      <main className={p.main} style={{ maxWidth: 860, margin: '0 auto', padding: 16 }}>
        {info && <p className="small" style={{ margin: '0 0 8px' }}><Link href={base}>{title}</Link></p>}
        {body}
      </main>
    </div>
  );

  if (error && !info) return shell(<div className={p.panel}><h1>Help centre not available</h1><p>{error}</p></div>);
  if (!info) return shell(<div className={p.panel} role="status"><p>Loading…</p></div>);
  if (token) return shell(<TicketView helpKey={key} token={token} />);
  if (slug) return shell(<ArticleView helpKey={key} slug={slug} base={base} />);
  if (contact) return shell(<ContactForm helpKey={key} info={info} base={base} />);
  return shell(<Home helpKey={key} info={info} base={base} category={category} />);
}

function Home({ helpKey, info, base, category }: { helpKey: string; info: Info; base: string; category: string }) {
  const [q, setQ] = useState('');
  const [list, setList] = useState<Card[] | null>(null);
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    if (!category) { setList(null); return; }
    call<Card[]>('help_articles', { p_key: helpKey, p_category: category, p_q: null }).then(setList).catch(() => setList([]));
  }, [category, helpKey]);
  const search = async (e: FormEvent) => {
    e.preventDefault();
    if (!q.trim()) return;
    setBusy(true);
    try { setList(await call<Card[]>('help_articles', { p_key: helpKey, p_category: null, p_q: q })); } catch { setList([]); }
    setBusy(false);
  };
  const cat = info.categories.find((c) => c.id === category);
  return (
    <>
      <div className={p.panel}>
        <h1 style={{ marginTop: 0 }}>{info.title || `How can ${info.company} help?`}</h1>
        {info.intro && <p>{info.intro}</p>}
        <form onSubmit={search} role="search" style={{ display: 'flex', gap: 8 }}>
          <input type="search" aria-label="Search the help centre" placeholder="Search for an answer" value={q} onChange={(e) => setQ(e.target.value)} style={{ flex: 1 }} />
          <button type="submit" className="primary" disabled={busy}>Search</button>
        </form>
      </div>
      {list && (
        <div className={p.panel}>
          <h2 style={{ marginTop: 0 }}>{cat ? cat.name : 'Results'}</h2>
          {list.length === 0 ? <p>Nothing found. <Link href={`${base}?contact=1`}>Ask us instead</Link>.</p> : (
            <ul>{list.map((a) => <li key={a.slug}><Link href={`${base}?a=${a.slug}`}>{a.title}</Link>{a.excerpt && <div className="muted small">{a.excerpt}</div>}</li>)}</ul>
          )}
        </div>
      )}
      {!list && info.categories.length > 0 && (
        <div className={p.panel}>
          <h2 style={{ marginTop: 0 }}>Topics</h2>
          <div style={{ display: 'grid', gap: 12, gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))' }}>
            {info.categories.filter((c) => c.count > 0).map((c) => (
              <Link key={c.id} href={`${base}?c=${c.id}`} style={{ display: 'block', padding: 12, border: '1px solid #e5e7eb', borderRadius: 8 }}>
                <strong>{c.name}</strong>{c.description && <div className="muted small">{c.description}</div>}<div className="muted small">{c.count} article{c.count === 1 ? '' : 's'}</div>
              </Link>
            ))}
          </div>
        </div>
      )}
      {!list && info.popular.length > 0 && (
        <div className={p.panel}><h2 style={{ marginTop: 0 }}>Popular</h2>
          <ul>{info.popular.map((a) => <li key={a.slug}><Link href={`${base}?a=${a.slug}`}>{a.title}</Link></li>)}</ul></div>
      )}
      <div className={p.panel}><p style={{ margin: 0 }}>Can’t find it? <Link href={`${base}?contact=1`}>Contact {info.company}</Link></p></div>
    </>
  );
}

function ArticleView({ helpKey, slug, base }: { helpKey: string; slug: string; base: string }) {
  const [a, setA] = useState<Article | null>(null);
  const [error, setError] = useState('');
  const [vote, setVote] = useState<boolean | null>(null);
  useEffect(() => { setA(null); setVote(null); call<Article>('help_article', { p_key: helpKey, p_slug: slug }).then(setA).catch((e) => setError(e.message)); }, [helpKey, slug]);
  const cast = async (helpful: boolean) => {
    try { await call('help_vote', { p_key: helpKey, p_slug: slug, p_helpful: helpful, p_previous: vote }); setVote(helpful); } catch { /* a vote is a nicety */ }
  };
  if (error) return <div className={p.panel}><h1>Article not found</h1><p>{error}</p></div>;
  if (!a) return <div className={p.panel} role="status"><p>Loading…</p></div>;
  return (
    <>
      <article className={p.panel}>
        {a.category && <p className="muted small" style={{ margin: 0 }}><Link href={`${base}?c=${a.category.id}`}>{a.category.name}</Link></p>}
        <h1 style={{ marginTop: 4 }}>{a.title}</h1>
        {paras(a.body)}
        <p className="muted small">Updated {new Date(a.updated_at).toLocaleDateString()}</p>
      </article>
      <div className={p.panel}>
        {vote === null ? (
          <p style={{ margin: 0 }}>Did this help? <button type="button" className="small" onClick={() => cast(true)}>Yes</button> <button type="button" className="small ghost" onClick={() => cast(false)}>No</button></p>
        ) : <p style={{ margin: 0 }}>Thanks for telling us.{vote === false && <> <Link href={`${base}?contact=1`}>Ask us directly</Link>.</>}</p>}
      </div>
      {a.related.length > 0 && <div className={p.panel}><h2 style={{ marginTop: 0 }}>Related</h2><ul>{a.related.map((r) => <li key={r.slug}><Link href={`${base}?a=${r.slug}`}>{r.title}</Link></li>)}</ul></div>}
    </>
  );
}

function ContactForm({ helpKey, info, base }: { helpKey: string; info: Info; base: string }) {
  const router = useRouter();
  const [form, setForm] = useState({ name: '', email: '', subject: '', description: '' });
  const [custom, setCustom] = useState<Record<string, string>>({});
  const [suggest, setSuggest] = useState<Card[]>([]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  useEffect(() => {
    const text = `${form.subject} ${form.description}`.trim();
    if (text.length < 12) { setSuggest([]); return; }
    const timer = setTimeout(() => { call<Card[]>('help_suggest', { p_key: helpKey, p_text: text }).then(setSuggest).catch(() => setSuggest([])); }, 500);
    return () => clearTimeout(timer);
  }, [form.subject, form.description, helpKey]);
  const send = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true); setError('');
    try {
      const out = await call<{ number: number; token: string }>('help_submit', { p_key: helpKey, p_data: { ...form, custom } });
      router.replace(`${base}?t=${out.token}`);
    } catch (err: any) { setError(err.message); setBusy(false); }
  };
  return (
    <form className={p.panel} onSubmit={send} style={{ display: 'grid', gap: 10 }}>
      <h1 style={{ marginTop: 0 }}>Contact {info.company}</h1>
      <label>Your name<input value={form.name} maxLength={100} onChange={(e) => setForm({ ...form, name: e.target.value })} autoComplete="name" /></label>
      <label>Email<input required type="email" value={form.email} onChange={(e) => setForm({ ...form, email: e.target.value })} autoComplete="email" /></label>
      <label>Subject<input value={form.subject} maxLength={120} onChange={(e) => setForm({ ...form, subject: e.target.value })} /></label>
      <label>How can we help?<textarea required rows={6} maxLength={8000} value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} /></label>
      {info.fields.map((f) => (
        <label key={f.key}>{f.label}
          {f.options?.length
            ? <select value={custom[f.key] || ''} onChange={(e) => setCustom({ ...custom, [f.key]: e.target.value })}><option value="">Choose…</option>{f.options.map((o) => <option key={o}>{o}</option>)}</select>
            : <input value={custom[f.key] || ''} maxLength={200} onChange={(e) => setCustom({ ...custom, [f.key]: e.target.value })} />}
        </label>
      ))}
      {suggest.length > 0 && (
        <div className="notice small" role="status">These might answer it now:
          <ul style={{ margin: '4px 0 0' }}>{suggest.map((s) => <li key={s.slug}><Link href={`${base}?a=${s.slug}`} target="_blank">{s.title}</Link></li>)}</ul>
        </div>
      )}
      {error && <p className="error" role="alert">{error}</p>}
      <div><button type="submit" className="primary" disabled={busy}>{busy ? 'Sending…' : 'Send'}</button></div>
      <p className="muted small" style={{ margin: 0 }}>You’ll get a private link to follow your request and reply.</p>
    </form>
  );
}

function TicketView({ helpKey, token }: { helpKey: string; token: string }) {
  const [t, setT] = useState<Ticket | null>(null);
  const [error, setError] = useState('');
  const [reply, setReply] = useState('');
  const [stars, setStars] = useState(0);
  const [comment, setComment] = useState('');
  const [busy, setBusy] = useState(false);
  useEffect(() => { call<Ticket>('help_ticket', { p_key: helpKey, p_token: token }).then(setT).catch((e) => setError(e.message)); }, [helpKey, token]);
  const act = async (name: string, args: Record<string, unknown>) => {
    setBusy(true); setError('');
    try { setT(await call<Ticket>(name, { p_key: helpKey, p_token: token, ...args })); setReply(''); } catch (e: any) { setError(e.message); }
    setBusy(false);
  };
  if (error && !t) return <div className={p.panel}><h1>Request not found</h1><p>{error}</p></div>;
  if (!t) return <div className={p.panel} role="status"><p>Loading…</p></div>;
  return (
    <>
      <div className={p.panel}>
        <p className="muted small" style={{ margin: 0 }}>Request #{t.number} to {t.company} · keep this page’s link to come back</p>
        <h1 style={{ margin: '4px 0' }}>{t.subject}</h1>
        <p style={{ margin: 0 }}><strong>{STATUS[t.status] || t.status}</strong></p>
      </div>
      <div className={p.panel}>
        {t.messages.map((m) => (
          <div key={m.id} style={{ margin: '0 0 12px', padding: 10, borderRadius: 8, background: m.from === 'you' ? '#f3f4f6' : '#eef4ff' }}>
            <div className="muted small">{m.from === 'you' ? 'You' : m.author || 'Support team'} · {new Date(m.at).toLocaleString()}</div>
            {paras(m.body)}
          </div>
        ))}
        {error && <p className="error" role="alert">{error}</p>}
        {t.can_reply && (
          <form onSubmit={(e) => { e.preventDefault(); act('help_reply', { p_body: reply }); }} style={{ display: 'grid', gap: 8 }}>
            <label>Reply<textarea rows={4} maxLength={4000} value={reply} onChange={(e) => setReply(e.target.value)} required /></label>
            <div><button type="submit" className="primary" disabled={busy}>Send reply</button></div>
          </form>
        )}
      </div>
      {t.can_rate && (
        <div className={p.panel}>
          {t.rating ? <p style={{ margin: 0 }}>You rated this {t.rating} out of 5. Thank you.</p> : (
            <form onSubmit={(e) => { e.preventDefault(); act('help_rate', { p_rating: stars, p_comment: comment }); }} style={{ display: 'grid', gap: 8 }}>
              <fieldset style={{ border: 0, padding: 0 }}><legend>How did we do?</legend>
                {[1, 2, 3, 4, 5].map((n) => <label key={n} style={{ marginRight: 10 }}><input type="radio" name="stars" checked={stars === n} onChange={() => setStars(n)} /> {n}</label>)}
              </fieldset>
              <label>Comment (optional)<input value={comment} maxLength={500} onChange={(e) => setComment(e.target.value)} /></label>
              <div><button type="submit" className="primary" disabled={busy || !stars}>Send rating</button></div>
            </form>
          )}
        </div>
      )}
    </>
  );
}

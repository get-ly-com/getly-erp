import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import styles from '@/styles/core.module.css';

// Public memorial page published by a funeral home, with messages of condolence (shown once the funeral home approves them).
type Memorial = { home: string; full_name: string; born_on: string | null; died_on: string | null; photo_url: string | null; story: string | null;
  service_details: string | null; donations: string | null; allow_condolences: boolean; condolences: { name: string; message: string; at: string }[] };

export default function MemorialPage() {
  const router = useRouter();
  const slug = typeof router.query.slug === 'string' ? router.query.slug : '';
  const [m, setM] = useState<Memorial | null>(null);
  const [error, setError] = useState('');
  const [name, setName] = useState('');
  const [message, setMessage] = useState('');
  const [sent, setSent] = useState(false);
  const [problem, setProblem] = useState('');

  useEffect(() => {
    if (!slug) return;
    getSupabase().rpc('funeral_memorial', { p_slug: slug }).then(({ data, error: e }) => (e ? setError(e.message) : setM(data as Memorial)));
  }, [slug]);
  const send = async (e: FormEvent) => {
    e.preventDefault();
    const { error: err } = await getSupabase().rpc('funeral_condolence', { p_slug: slug, p_name: name, p_message: message });
    if (err) setProblem(err.message); else { setSent(true); setProblem(''); }
  };

  return (
    <main className={styles.portal}>
      <Head><title>{m ? `In memory of ${m.full_name}` : 'Memorial'}</title></Head>
      {!m && !error && <p className="muted">Loading…</p>}
      {!m && error && <div className="card"><h1>This page isn’t available</h1></div>}
      {m && (
        <article className="card stack">
          {m.photo_url && <img src={m.photo_url} alt={m.full_name} style={{ maxWidth: 240, borderRadius: 8 }} />}
          <h1>{m.full_name}</h1>
          {(m.born_on || m.died_on) && <p className="muted">{m.born_on ? formatDate(m.born_on) : ''}{m.born_on && m.died_on ? ' to ' : ''}{m.died_on ? formatDate(m.died_on) : ''}</p>}
          {m.story && <div style={{ whiteSpace: 'pre-wrap' }}>{m.story}</div>}
          {m.service_details && <><h2>The service</h2><p style={{ whiteSpace: 'pre-wrap' }}>{m.service_details}</p></>}
          {m.donations && <><h2>Donations</h2><p>{m.donations}</p></>}
          {(m.condolences.length > 0 || m.allow_condolences) && <h2>Messages</h2>}
          {m.condolences.map((c, i) => <blockquote key={i}><p>{c.message}</p><footer className="muted small">{c.name}, {formatDate(c.at)}</footer></blockquote>)}
          {m.allow_condolences && (sent ? <p>Thank you. Your message will appear once the family&rsquo;s funeral home has checked it.</p> : (
            <form className="stack" onSubmit={send}>
              <label>Your name<input required maxLength={100} value={name} onChange={(e) => setName(e.target.value)} /></label>
              <label>Your message<textarea required maxLength={2000} rows={4} value={message} onChange={(e) => setMessage(e.target.value)} /></label>
              {problem && <p className="error">{problem}</p>}
              <div className="actions"><button className="primary">Leave a message</button></div>
            </form>
          ))}
          <p className="muted small">Published by {m.home}</p>
        </article>
      )}
    </main>
  );
}

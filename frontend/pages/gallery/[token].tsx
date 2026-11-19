import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';

// Public gallery a client opens from the link their studio (or any business) shared with them.
// No account needed: the link is the key, it expires, and it only shows this one record's photos.

type Gallery = { company: string; for: string | null; title: string | null; date: string | null; note: string | null; photos: string[]; expires: string };

export default function SharedGallery() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [data, setData] = useState<Gallery | null>(null);
  const [urls, setUrls] = useState<{ path: string; url: string; download: string }[]>([]);
  const [error, setError] = useState('');
  const [big, setBig] = useState<number | null>(null);

  useEffect(() => {
    if (!token) return;
    (async () => {
      const { data: g, error: e } = await getSupabase().rpc('ir_gallery', { p_token: token });
      if (e) { setError(e.message || 'This link is not valid'); return; }
      setData(g as Gallery);
      const photos = (g as Gallery).photos || [];
      if (!photos.length) return;
      const store = getSupabase().storage.from('industry-records');
      const [{ data: view }, { data: dl }] = await Promise.all([
        store.createSignedUrls(photos, 3600),
        store.createSignedUrls(photos, 3600, { download: true })]);
      setUrls(photos.map((p, n) => ({ path: p, url: view?.[n]?.signedUrl || '', download: dl?.[n]?.signedUrl || '' })).filter((x) => x.url));
    })().catch(() => setError('This link is not valid'));
  }, [token]);

  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if (big === null) return;
      if (e.key === 'Escape') setBig(null);
      if (e.key === 'ArrowRight') setBig((b) => (b === null ? b : Math.min(urls.length - 1, b + 1)));
      if (e.key === 'ArrowLeft') setBig((b) => (b === null ? b : Math.max(0, b - 1)));
    };
    window.addEventListener('keydown', key);
    return () => window.removeEventListener('keydown', key);
  }, [big, urls.length]);

  const pdf = (p: string) => p.toLowerCase().endsWith('.pdf');

  return (
    <main style={{ maxWidth: 1100, margin: '0 auto', padding: '32px 16px', minHeight: '100vh' }}>
      <Head><title>{data?.title ? `${data.title} · ${data.company}` : 'Your photos'}</title><meta name="robots" content="noindex" /></Head>
      {error ? (
        <div className="card" style={{ maxWidth: 480, margin: '80px auto', textAlign: 'center' }}>
          <h1>Link not available</h1>
          <p className="muted">{error}. Ask the business that sent it for a new link.</p>
        </div>
      ) : !data ? <p className="muted" style={{ textAlign: 'center', marginTop: 80 }}>Loading…</p> : (
        <div className="stack">
          <header>
            <p className="muted" style={{ margin: 0 }}>{data.company}</p>
            <h1 style={{ margin: '4px 0' }}>{data.title || 'Your photos'}</h1>
            <p className="muted" style={{ margin: 0 }}>
              {data.for ? `For ${data.for} · ` : ''}{data.date ? `${formatDate(data.date)} · ` : ''}{urls.length} file{urls.length === 1 ? '' : 's'} · available until {formatDate(data.expires)}
            </p>
            {data.note && <p style={{ whiteSpace: 'pre-wrap' }}>{data.note}</p>}
          </header>
          {urls.length === 0 ? <p className="muted">No photos have been added yet.</p> : (
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(220px, 1fr))', gap: 12 }}>
              {urls.map((u, n) => (
                <figure key={u.path} style={{ margin: 0, display: 'grid', gap: 6 }}>
                  {pdf(u.path) ? (
                    <a href={u.url} target="_blank" rel="noreferrer" className="card" style={{ aspectRatio: '1', display: 'grid', placeItems: 'center' }}>PDF document</a>
                  ) : (
                    <button type="button" onClick={() => setBig(n)} style={{ padding: 0, border: 0, background: 'none', cursor: 'zoom-in' }} aria-label={`Open photo ${n + 1}`}>
                      <img src={u.url} alt={`Photo ${n + 1}`} loading="lazy" style={{ width: '100%', aspectRatio: '1', objectFit: 'cover', borderRadius: 10, display: 'block' }} />
                    </button>
                  )}
                  <a href={u.download} className="small">Download</a>
                </figure>
              ))}
            </div>
          )}
        </div>
      )}
      {big !== null && urls[big] && (
        <div role="dialog" aria-label="Photo" onClick={() => setBig(null)}
          style={{ position: 'fixed', inset: 0, background: 'rgba(0,0,0,0.9)', display: 'grid', placeItems: 'center', zIndex: 50, padding: 16 }}>
          <img src={urls[big].url} alt={`Photo ${big + 1}`} style={{ maxWidth: '100%', maxHeight: '90vh', objectFit: 'contain' }} />
        </div>
      )}
    </main>
  );
}

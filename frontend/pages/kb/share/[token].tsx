import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useRef, useState } from 'react';
import { cleanHtml } from '@/components/DocsUi';
import { getSupabase } from '@/lib/supabase';
import { hydrateSharedMedia } from '@/components/KbMedia';   // kb-media
import d from '@/styles/docs.module.css';
import s from '@/styles/customer-onboarding.module.css';

// Public, read-only: a knowledge base page someone shared by link (public.kb_shared, migration 8474).
// No login. The server strips active content; cleanHtml strips it again here. Never indexed.
type SharedPage = { id: string; parent_id?: string; title: string; icon: string; html: string; updated_at: string; depth?: number };
type Shared = { status: 'ok' | 'missing' | 'busy'; company?: string; page?: SharedPage; children?: SharedPage[] };

const day = (v?: string) => (v ? new Date(v).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' }) : '');

export default function SharedKbPage() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [data, setData] = useState<Shared | null>(null);
  const [openId, setOpenId] = useState('');

  useEffect(() => {
    if (!token) return;
    if (!/^[0-9a-f]{64}$/.test(token)) { setData({ status: 'missing' }); return; }
    getSupabase().schema('public').rpc('kb_shared', { p_token: token })
      .then(({ data: res, error }) => setData(error || !res ? { status: 'missing' } : (res as Shared)));
  }, [token]);

  const all = useMemo(() => (data?.page ? [data.page, ...(data.children || [])] : []), [data]);
  const shown = all.find((p) => p.id === openId) || data?.page;
  const html = useMemo(() => cleanHtml(shown?.html || ''), [shown]);

  // kb-media (8482): short links for this page's pictures and files, only if the page is inside this share
  const proseRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!shown || !html.trim()) return;
    let off: (() => void) | undefined;
    let live = true;
    hydrateSharedMedia(proseRef.current, token, shown.id).then((stop) => { if (live) off = stop; else stop(); });
    return () => { live = false; off?.(); };
  }, [html, shown, token]);

  return (
    <div className={s.publicShell}>
      <Head>
        <title>{shown ? shown.title : 'Shared page'}</title>
        <meta name="robots" content="noindex, nofollow" />
        <meta name="referrer" content="no-referrer" />
      </Head>
      <main className={s.publicBody}>
        {!data && <p style={{ textAlign: 'center' }}>Loading…</p>}
        {data?.status === 'missing' && <div className="card"><p style={{ margin: 0, textAlign: 'center' }}>This link has ended or was turned off. Ask the person who shared it for a new one.</p></div>}
        {data?.status === 'busy' && <div className="card"><p style={{ margin: 0, textAlign: 'center' }}>This page is being opened a lot right now. Please try again in a few minutes.</p></div>}
        {data?.status === 'ok' && shown && (
          <>
            <p className="muted" style={{ margin: 0 }}>{data.company} · shared page, read only</p>
            {all.length > 1 && (
              <nav className="card" aria-label="Pages in this share">
                <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 4 }}>
                  {all.map((p) => (
                    <li key={p.id} style={{ paddingLeft: (p.depth || 0) * 14 }}>
                      <button type="button" className={d.nameButton} aria-current={p.id === shown.id ? 'page' : undefined}
                        style={{ fontWeight: p.id === shown.id ? 700 : 400 }} onClick={() => setOpenId(p.id)}>{p.icon} {p.title}</button>
                    </li>
                  ))}
                </ul>
              </nav>
            )}
            <article className="card">
              <h1 style={{ marginTop: 0 }}>{shown.icon} {shown.title}</h1>
              <p className="muted small">Last updated {day(shown.updated_at)}</p>
              {html.trim() ? <div ref={proseRef} className={d.prose} dangerouslySetInnerHTML={{ __html: html }} /> : <p className="muted">This page is empty.</p>}
            </article>
          </>
        )}
      </main>
    </div>
  );
}

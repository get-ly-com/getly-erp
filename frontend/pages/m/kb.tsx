// kb-mobile: the knowledge base on a phone, and offline.
// A light page (no app shell) so it opens fast on a 375px screen and with no signal: the service worker keeps this
// page's code (network first), and saved pages come from IndexedDB (lib/kbOffline.ts). Online it reads live pages,
// keeps favourites and recently viewed pages saved, and re-checks every saved page (purging any the person can no
// longer read). The interface is English; only page content can be shown in another language.
import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { ReactElement, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { cleanHtml, select } from '@/components/DocsUi';
import { hydrateKbImages } from '@/components/KbEditorKit';
import { KbOfflineButton } from '@/components/KbOfflineButton';
import KbTranslations, { TranslationHits } from '@/components/KbTranslations';
import { toast } from '@/components/Toast';
import { rpc, rpcMaybe } from '@/lib/db';
import {
  OfflinePage, ensureOwner, forgetSpaceOffline, getOffline, hydrateOfflineImages, listOffline, offlineMeta,
  saveSpaceOffline, syncOffline, watchSignOut
} from '@/lib/kbOffline';
import { getSupabase } from '@/lib/supabase';
import m from '@/styles/kbMobile.module.css';

type Item = { id: string; parent_id: string | null; space_id: string | null; title: string; icon: string; version: number; updated_at: string };
type Space = { id: string; name: string; icon?: string };

const useOnline = () => {
  const [online, setOnline] = useState(true);
  useEffect(() => {
    setOnline(navigator.onLine);
    const on = () => setOnline(true);
    const off = () => setOnline(false);
    window.addEventListener('online', on);
    window.addEventListener('offline', off);
    return () => { window.removeEventListener('online', on); window.removeEventListener('offline', off); };
  }, []);
  return online;
};

// The existing app service worker (public/sw.js), registered for /m/ only so this page opens offline on every
// app domain. It never caches /api/ or other sites (Supabase), so no data answers are kept by it.
function useKbServiceWorker() {
  useEffect(() => {
    if (process.env.NODE_ENV !== 'production' || !('serviceWorker' in navigator)) return;
    if (!/(^|\.)erpjoy\.com$|(^|\.)get-ly\.com$|vercel\.app$/.test(window.location.hostname)) return;
    navigator.serviceWorker.register('/sw.js', { scope: '/m/' }).catch(() => undefined);
  }, []);
}

const ago = (iso?: string) => {
  if (!iso) return 'never';
  const mins = Math.round((Date.now() - new Date(iso).getTime()) / 60000);
  if (mins < 1) return 'just now';
  if (mins < 60) return `${mins} min ago`;
  const hrs = Math.round(mins / 60);
  return hrs < 24 ? `${hrs} h ago` : new Date(iso).toLocaleDateString();
};

export default function MobileKb() {
  const router = useRouter();
  const online = useOnline();
  // Writing translations is done in the full view (it needs the app shell's role check); the phone view reads them
  const canEdit = false;
  useKbServiceWorker();
  const pageId = typeof router.query.page === 'string' ? router.query.page : '';
  const [ready, setReady] = useState<'wait' | 'ok' | 'signin'>('wait');
  const [items, setItems] = useState<Item[]>([]);
  const [spaces, setSpaces] = useState<Space[]>([]);
  const [saved, setSaved] = useState<OfflinePage[]>([]);
  const [savedSpaces, setSavedSpaces] = useState<string[]>([]);
  const [lastSynced, setLastSynced] = useState<string>('');
  const [drawer, setDrawer] = useState(false);
  const [search, setSearch] = useState('');
  const [hits, setHits] = useState<any[]>([]);
  const [body, setBody] = useState<{ id: string; html: string; offline: boolean; page: Item } | null>(null);
  const [lang, setLang] = useState('');
  const [error, setError] = useState('');
  const [busySpace, setBusySpace] = useState('');
  const prose = useRef<HTMLDivElement>(null);

  const refreshSaved = useCallback(async () => {
    setSaved(await listOffline().catch(() => []));
    const meta = await offlineMeta().catch(() => ({} as any));
    setLastSynced(meta.lastSynced || '');
    setSavedSpaces(meta.spaces || []);
  }, []);

  // Who is here: the store is wiped if it belongs to another person or company
  useEffect(() => {
    watchSignOut();
    ensureOwner().then((owner) => {
      if (owner) { setReady('ok'); refreshSaved(); }
      else if (navigator.onLine) router.replace(`/login?next=${encodeURIComponent('/m/kb')}`);
      else setReady('signin');
    }).catch((err) => { setError(err.message); setReady('ok'); });
  }, []);

  const sync = useCallback(async () => {
    try {
      const [favs, recent] = await Promise.all([
        select<{ page_id: string }>('kb_favourites', 'page_id').catch(() => null),
        rpc<{ id: string }[]>('docs', 'kb_recent', { p_limit: 10 }).catch(() => null)
      ]);
      const res = await syncOffline({ favourites: favs?.map((f) => f.page_id), recent: recent?.map((r) => r.id) });
      if (res.removed) toast.info(`${res.removed} saved ${res.removed === 1 ? 'page was' : 'pages were'} removed: you can no longer open ${res.removed === 1 ? 'it' : 'them'}`);
    } catch { /* stays on the last saved copy */ }
    refreshSaved();
  }, [refreshSaved]);

  // Online: live tree and spaces, then sync. Also sync whenever the signal comes back.
  useEffect(() => {
    if (ready !== 'ok' || !online) return;
    select<Item>('kb_pages', 'id,parent_id,space_id,title,icon,version,updated_at,archived_at', (q) => q.is('deleted_at', null).is('archived_at', null).order('position').order('title'))
      .then(setItems).catch((err) => setError(err.message));
    rpc<Space[]>('docs', 'kb_spaces_list').then(setSpaces).catch(() => setSpaces([]));
    sync();
  }, [ready, online]);

  // Open a page: live when online (falls back to the saved copy), saved copy when offline
  useEffect(() => {
    setLang(typeof router.query.lang === 'string' ? router.query.lang : '');
    if (!pageId || ready !== 'ok') { setBody(null); return; }
    let live = true;
    (async () => {
      setError('');
      if (online) {
        try {
          const [row] = await select<Item & { body_html: string }>('kb_pages', 'id,parent_id,space_id,title,icon,version,updated_at,body_html', (q) => q.eq('id', pageId).limit(1));
          if (row) {
            if (live) setBody({ id: row.id, html: cleanHtml(row.body_html || ''), offline: false, page: row });
            rpcMaybe('docs', 'kb_open', { p_page: row.id }).catch(() => undefined);
            return;
          }
        } catch { /* try the saved copy */ }
      }
      const copy = await getOffline(pageId).catch(() => undefined);
      if (!live) return;
      if (copy) setBody({ id: copy.id, html: copy.html, offline: true, page: copy });
      else { setBody(null); setError(online ? 'That page was not found.' : 'This page is not saved on this phone. Connect to open it.'); }
    })();
    return () => { live = false; };
  }, [pageId, ready, online]);

  // Pictures: signed links online, saved copies offline
  useEffect(() => {
    if (!body || !prose.current || lang) return;
    if (!body.offline) { hydrateKbImages(prose.current); return; }
    let free: (() => void) | undefined;
    hydrateOfflineImages(prose.current).then((f) => { free = f; });
    return () => free?.();
  }, [body, lang]);

  // Search: live (pages + translations) online, saved titles and text offline
  useEffect(() => {
    const words = search.trim();
    if (words.length < 2) { setHits([]); return; }
    if (!online) {
      const low = words.toLowerCase();
      setHits(saved.filter((p) => p.title.toLowerCase().includes(low) || p.html.replace(/<[^>]+>/g, ' ').toLowerCase().includes(low)));
      return;
    }
    const t = setTimeout(() => rpc<any[]>('docs', 'kb_search', { p_query: words, p_limit: 20 }).then(setHits).catch(() => setHits([])), 300);
    return () => clearTimeout(t);
  }, [search, online, saved]);

  const go = (id: string | null, pageLang?: string) => {
    setDrawer(false);
    router.push({ pathname: '/m/kb', query: id ? { page: id, ...(pageLang ? { lang: pageLang } : {}) } : {} });
  };

  const list = online && items.length ? items : saved.map((p) => ({ ...p } as Item));
  const savedIds = useMemo(() => new Set(saved.map((p) => p.id)), [saved]);
  const kids = useMemo(() => {
    const map = new Map<string, Item[]>();
    const ids = new Set(list.map((p) => p.id));
    list.forEach((p) => {
      const key = p.parent_id && ids.has(p.parent_id) ? p.parent_id : '';
      map.set(key, [...(map.get(key) || []), p]);
    });
    return map;
  }, [list]);

  const tree = (parent: string, depth: number): ReactElement[] => (kids.get(parent) || []).map((p) => (
    <li key={p.id}>
      <button type="button" className={m.treeItem} style={{ paddingLeft: 12 + depth * 14 }} aria-current={p.id === pageId ? 'page' : undefined} onClick={() => go(p.id)}>
        <span aria-hidden="true">{p.icon || '·'}</span> <span className={m.grow}>{p.title}</span>
        {savedIds.has(p.id) && <span className={m.dot} title="Saved on this phone">offline</span>}
      </button>
      {(kids.get(p.id) || []).length > 0 && <ul className={m.tree}>{tree(p.id, depth + 1)}</ul>}
    </li>
  ));

  const toggleSpace = async (space: Space) => {
    setBusySpace(space.id);
    try {
      if (savedSpaces.includes(space.id)) { await forgetSpaceOffline(space.id); toast.success(`${space.name} no longer kept offline`); }
      else { const n = await saveSpaceOffline(space.id); toast.success(`${space.name}: ${n} ${n === 1 ? 'page' : 'pages'} saved for offline`); }
      await refreshSaved();
    } catch (err: any) { toast.error(err.message); }
    finally { setBusySpace(''); }
  };

  if (ready === 'signin') {
    return <main className={m.app}><p className={m.banner}>You are offline and not signed in on this phone. Connect and sign in to read the knowledge base.</p></main>;
  }

  return (
    <main className={m.app}>
      <Head>
        <title>Knowledge base · ErpJoy</title>
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />
      </Head>
      <header className={m.header}>
        <button type="button" className={m.iconBtn} aria-label="Pages" aria-expanded={drawer} onClick={() => setDrawer(true)}>☰</button>
        <button type="button" className={m.headTitle} onClick={() => go(null)}>Knowledge base</button>
        <span className={online ? m.pillOn : m.pillOff} role="status">{online ? 'Online' : 'Offline'}</span>
      </header>
      {!online && <p className={m.banner} role="status">You are offline. Showing pages saved on this phone · last synced {ago(lastSynced)}.</p>}

      {drawer && <div className={m.scrim} onClick={() => setDrawer(false)} aria-hidden="true" />}
      <nav className={`${m.drawer} ${drawer ? m.drawerOpen : ''}`} aria-label="Knowledge base pages" aria-hidden={!drawer}>
        <div className={m.drawerHead}>
          <strong>Pages</strong>
          <button type="button" className={m.iconBtn} aria-label="Close" onClick={() => setDrawer(false)}>✕</button>
        </div>
        <input type="search" className={m.search} aria-label="Search the knowledge base" placeholder={online ? 'Search pages' : 'Search saved pages'} value={search} onChange={(e) => setSearch(e.target.value)} />
        {search.trim().length >= 2 ? (
          <>
            <ul className={m.tree}>
              {hits.length === 0 && <li className={m.muted}>Nothing found.</li>}
              {hits.map((h) => <li key={h.id}><button type="button" className={m.treeItem} onClick={() => go(h.id)}><span className={m.grow}>{h.title}</span></button></li>)}
            </ul>
            {online && <TranslationHits query={search} onGo={(id, l) => go(id, l)} />}
          </>
        ) : (
          <>
            <ul className={m.tree}>{tree('', 0)}</ul>
            {online && spaces.length > 0 && (
              <section className={m.block}>
                <p className={m.label}>Keep a whole space offline</p>
                {spaces.map((s) => (
                  <button key={s.id} type="button" className={m.rowBtn} disabled={busySpace === s.id} aria-pressed={savedSpaces.includes(s.id)} onClick={() => toggleSpace(s)}>
                    <span className={m.grow}>{s.icon || ''} {s.name}</span>
                    <span>{busySpace === s.id ? 'Saving…' : savedSpaces.includes(s.id) ? 'Saved ✓' : 'Save'}</span>
                  </button>
                ))}
              </section>
            )}
          </>
        )}
      </nav>

      <div className={m.content}>
        {error && <p className={m.banner} role="alert">{error}</p>}
        {!pageId ? (
          <section>
            <h1 className={m.h1}>On this phone</h1>
            <p className={m.muted}>{saved.length} {saved.length === 1 ? 'page' : 'pages'} saved for offline · last synced {ago(lastSynced)}. Favourites and your last 10 viewed pages are kept automatically.</p>
            <ul className={m.cards}>
              {saved.map((p) => (
                <li key={p.id}><button type="button" className={m.card} onClick={() => go(p.id)}>
                  <span className={m.grow}>{p.icon} {p.title}</span>
                  <span className={m.muted}>{p.reasons.includes('saved') ? 'Saved' : p.reasons.includes('favourite') ? 'Favourite' : p.reasons.some((r) => r.startsWith('space:')) ? 'Space' : 'Recent'}</span>
                </button></li>
              ))}
            </ul>
            {online && <button type="button" className={m.wide} onClick={() => setDrawer(true)}>Browse all pages</button>}
            {online && <button type="button" className={m.wide} onClick={sync}>Sync now</button>}
          </section>
        ) : body ? (
          <article>
            <h1 className={m.h1}><span aria-hidden="true">{body.page.icon}</span> {body.page.title}</h1>
            <p className={m.muted}>Version {body.page.version} · updated {ago(body.page.updated_at)}{body.offline ? ' · saved copy' : ''}</p>
            <div className={m.actions}>
              {online && <KbOfflineButton pageId={body.id} className={m.actionBtn} />}
              {online && <Link className={m.actionBtn} href={`/dashboard/docs/knowledge?page=${body.id}`}>Full view</Link>}
            </div>
            {online && <KbTranslations page={{ id: body.id, title: body.page.title, version: body.page.version }} canEdit={canEdit} lang={lang} onLang={setLang} />}
            {!lang && <div ref={prose} className={m.prose} dangerouslySetInnerHTML={{ __html: body.html }} />}
          </article>
        ) : !error ? <p className={m.muted}>Loading…</p> : null}
      </div>
    </main>
  );
}

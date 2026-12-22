import dynamic from 'next/dynamic';
import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useRef, useState } from 'react';
import s from '@/styles/sheets.module.css';

// A spreadsheet shown on somebody's web page through an embed code: /sheet/<token> (migration 8980). Read only.
// It may be framed by other sites (next.config.js). It asks for changes once a minute while it is on screen.

const SheetEditor = dynamic(() => import('@/components/sheets/SheetEditor'), { ssr: false, loading: () => <p className={s.message} role="status">Loading…</p> });
const EVERY_MS = 60_000;
type Shown = { name: string; version: number; content?: unknown };

export default function EmbeddedSheet() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [sheet, setSheet] = useState<Shown | null>(null);
  const [error, setError] = useState('');
  const seen = useRef<number | null>(null);

  useEffect(() => {
    if (!token) return;
    let live = true;
    const load = async () => {
      if (document.hidden && seen.current !== null) return;
      try {
        const response = await fetch('/api/docs/sheet', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ token, seen: seen.current }) });
        const out = await response.json().catch(() => null);
        if (!live) return;
        if (response.ok && out) {
          setError('');
          if (out.content) { seen.current = out.version; setSheet(out); }
        } else if (response.status === 404) { setSheet(null); seen.current = null; setError(out?.error || 'This spreadsheet is no longer shown here'); }
        else if (seen.current === null) setError(out?.error || 'This didn’t load. Reload the page to try again.');
      } catch { if (live && seen.current === null) setError('This didn’t load. Reload the page to try again.'); }
    };
    load();
    const timer = setInterval(load, EVERY_MS);
    return () => { live = false; clearInterval(timer); };
  }, [token]);

  return (
    <div className={s.embed}>
      <Head><title>{sheet?.name || 'Spreadsheet'}</title><meta name="robots" content="noindex, nofollow" /><meta name="referrer" content="no-referrer" /></Head>
      {error ? <p className={s.message} role="alert">{error}</p>
        : sheet ? <SheetEditor key={sheet.version} content={sheet.content} editable={false} bare /> : <p className={s.message} role="status">Loading…</p>}
    </div>
  );
}

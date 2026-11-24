import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import BoardPackView from '@/components/BoardPackView';
import { getSupabase } from '@/lib/supabase';

// Public, read-only: a board member opens the shared link. Shows the saved snapshot only.
export default function SharedBoardPack() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [pack, setPack] = useState<any>(null);
  const [state, setState] = useState<'loading' | 'ok' | 'missing'>('loading');

  useEffect(() => {
    if (!token) return;
    getSupabase().schema('public').rpc('board_pack_shared', { p_token: token })
      .then(({ data, error }) => { if (error || !data) setState('missing'); else { setPack(data); setState('ok'); } });
  }, [token]);

  return (
    <div style={{ padding: '24px 16px', minHeight: '100vh', background: 'var(--bg, #f6f7f9)' }}>
      <Head><title>Board pack</title><meta name="robots" content="noindex" /></Head>
      {state === 'loading' && <p style={{ textAlign: 'center' }}>Loading…</p>}
      {state === 'missing' && <p style={{ textAlign: 'center' }}>This link has expired or was turned off. Ask the company for a new one.</p>}
      {state === 'ok' && <>
        <div className="no-print" style={{ maxWidth: 900, margin: '0 auto 12px', textAlign: 'right' }}>
          <button className="btn" onClick={() => window.print()}>Download PDF</button>
        </div>
        <BoardPackView data={pack.data} commentary={pack.commentary} />
      </>}
    </div>
  );
}

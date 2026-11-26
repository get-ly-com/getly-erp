import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import LenderPackView from '@/components/LenderPackView';
import { lenderWorkbook } from '@/lib/lenderPack';
import { downloadXlsx } from '@/lib/xlsxWrite';
import { getSupabase } from '@/lib/supabase';

// Public, read-only: a bank or lender opens the link the company shared. No account needed.
// Shows the saved snapshot only; the link expires, the company can turn it off, and every open is logged.
export default function SharedLenderPack() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [pack, setPack] = useState<any>(null);
  const [state, setState] = useState<'loading' | 'ok' | 'missing'>('loading');

  useEffect(() => {
    if (!token) return;
    const agent = typeof navigator !== 'undefined' ? navigator.userAgent.slice(0, 200) : null;
    getSupabase().schema('public').rpc('lender_pack_open', { p_token: token, p_agent: agent })
      .then(({ data, error }) => { if (error || !data) setState('missing'); else { setPack(data); setState('ok'); } });
  }, [token]);

  const excel = () => {
    const name = `${String(pack?.data?.company || 'Company').replace(/[^\w -]+/g, '').trim()} lender pack ${pack?.data?.as_of || ''}`;
    downloadXlsx(name, lenderWorkbook(pack.data, pack.checks));
  };

  return (
    <div style={{ padding: '24px 16px', minHeight: '100vh', background: 'var(--bg, #f6f7f9)' }}>
      <Head><title>{pack?.data?.company ? `${pack.data.company} · Lender pack` : 'Lender pack'}</title><meta name="robots" content="noindex, nofollow" /></Head>
      {state === 'loading' && <p style={{ textAlign: 'center' }}>Loading…</p>}
      {state === 'missing' && <p style={{ textAlign: 'center' }}>This link has expired or was turned off. Ask the company for a new one.</p>}
      {state === 'ok' && <>
        <div className="no-print" style={{ maxWidth: 980, margin: '0 auto 12px', display: 'flex', gap: 8, justifyContent: 'space-between', alignItems: 'center', flexWrap: 'wrap' }}>
          <span style={{ fontSize: 13, opacity: 0.75 }}>Shared read-only{pack.note ? ` for ${pack.note}` : ''} · link works until {new Date(pack.expires).toLocaleString()}</span>
          <span style={{ display: 'flex', gap: 8 }}>
            <button className="btn" onClick={excel}>Download Excel</button>
            <button className="btn" onClick={() => window.print()}>Download PDF</button>
          </span>
        </div>
        <LenderPackView data={pack.data} checks={pack.checks} purpose={pack.purpose} />
      </>}
    </div>
  );
}

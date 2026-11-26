import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';

// Public wait-area screen for a car wash. Shows numbers and the end of each plate only. Refreshes every 10 seconds.
const LABEL: Record<string, string> = { waiting: 'Waiting', washing: 'Washing', ready: 'Ready to collect' };

export default function WashScreen() {
  const router = useRouter();
  const key = router.query.key as string | undefined;
  const [data, setData] = useState<any>(null);
  const [problem, setProblem] = useState('');
  useEffect(() => {
    if (!key) return;
    const load = () => getSupabase().schema('commerce').rpc('cw_screen', { p_key: key }).then(({ data: d, error }) => {
      if (error) setProblem('This screen link is not valid.'); else { setData(d); setProblem(''); }
    });
    load();
    const id = setInterval(load, 10000);
    return () => clearInterval(id);
  }, [key]);
  const cars: any[] = data?.cars || [];
  return (
    <main style={{ minHeight: '100vh', background: '#0b1220', color: '#fff', padding: 24, fontFamily: 'system-ui, sans-serif' }}>
      <Head><title>Wash queue</title></Head>
      <h1 style={{ marginTop: 0 }}>{data?.company || 'Car wash'}</h1>
      {problem && <p>{problem}</p>}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(220px, 1fr))', gap: 16 }}>
        {cars.map((c) => (
          <div key={c.number} style={{ borderRadius: 12, padding: 16, background: c.status === 'ready' ? '#067647' : c.status === 'washing' ? '#1d4ed8' : '#344054' }}>
            <div style={{ fontSize: 40, fontWeight: 700 }}>#{c.number}</div>
            <div style={{ fontSize: 20 }}>{c.plate}</div>
            <div style={{ fontSize: 22, marginTop: 8 }}>{LABEL[c.status] || c.status}</div>
            {c.status === 'washing' && c.ready_in_minutes != null && <div>Ready in about {c.ready_in_minutes} min</div>}
            {c.bay && <div>{c.bay}</div>}
          </div>
        ))}
      </div>
      {data && !cars.length && <p style={{ fontSize: 24 }}>No cars in the queue.</p>}
    </main>
  );
}

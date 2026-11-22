import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, Stat } from '@/components/PlanningKit';
import { SkeletonStats } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import { platformApi } from '@/lib/platform';

// Go-live checklist (migration 1114): what still stands between this company and using Get-ly for real — live
// payment keys, a bank feed, the e-invoicing its country needs in production, staff pay details and a first pay run,
// and real invoices. Platform admins also see which of Get-ly's own platform keys are set (names only, never values).

type Status = 'done' | 'test' | 'todo' | 'na';
type Item = { area: string; key: string; title: string; status: Status; detail: string; link: string | null; country?: string | null };
type Checklist = { country: string | null; items: Item[]; done: number; applicable: number };
type PlatformKey = { name: string; what: string; set: boolean };

const BADGE: Record<Status, string> = { done: 'Done', test: 'Test mode', todo: 'To do', na: 'Not needed' };

export default function GoLivePage() {
  return <AppShell><GoLive /></AppShell>;
}

function GoLive() {
  const account = useAccount();
  const [data, setData] = useState<Checklist | null>(null);
  const [keys, setKeys] = useState<PlatformKey[] | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try { setData(await rpc<Checklist>('analytics', 'go_live_checklist')); setError(''); } catch (err: any) { setError(err.message); }
    try {
      if (await platformApi.isAdmin()) {
        const { data: s } = await getSupabase().auth.getSession();
        const r = await fetch('/api/platform/readiness', { headers: { Authorization: `Bearer ${s.session?.access_token || ''}` } });
        if (r.ok) setKeys((await r.json()).keys);
      }
    } catch { /* platform section is optional */ }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  const order: Status[] = ['todo', 'test', 'done', 'na'];
  const items = data ? [...data.items].sort((a, b) => order.indexOf(a.status) - order.indexOf(b.status)) : [];

  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Go-live checklist</h1>
          <p className="muted">What is left before this company runs on Get-ly for real: payments, bank, tax, payroll and invoicing.</p>
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!data && !error && <SkeletonStats />}
      {data && (
        <>
          <div className="stats">
            <Stat label="Ready" value={`${data.done} of ${data.applicable}`} tone={data.done === data.applicable ? 'good' : 'warn'} />
            <Stat label="Still to do" value={String(items.filter((i) => i.status === 'todo').length)} tone={items.some((i) => i.status === 'todo') ? 'bad' : 'good'} />
            <Stat label="Still in test mode" value={String(items.filter((i) => i.status === 'test').length)} tone={items.some((i) => i.status === 'test') ? 'warn' : undefined} />
            <Stat label="Country" value={data.country || '—'} note="From your company countries or base currency" />
          </div>
          <Card title="Checklist">
            <table className="table">
              <tbody>
                {items.map((i) => (
                  <tr key={i.key}>
                    <td style={{ width: 110 }}><span className={`badge ${i.status === 'done' ? 'good' : i.status === 'todo' ? 'bad' : i.status === 'test' ? 'warn' : ''}`}>{BADGE[i.status]}</span></td>
                    <td><strong>{i.title}</strong><div className="muted small">{i.area} · {i.detail}</div></td>
                    <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}>{i.link && i.status !== 'done' && <Link href={i.link}>Set up</Link>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </Card>
        </>
      )}
      {keys && (
        <Card title="Get-ly platform keys" aside={<span className="muted small">Platform admins only · names, never values</span>}>
          <p className="muted small">These are Get-ly&apos;s own keys on the server. Without them the matching feature can&apos;t run for any company.</p>
          <table className="table">
            <tbody>{keys.map((k) => <tr key={k.name}><td style={{ width: 110 }}><span className={`badge ${k.set ? 'good' : 'bad'}`}>{k.set ? 'Set' : 'Missing'}</span></td><td><strong>{k.what}</strong><div className="muted small">{k.name}</div></td></tr>)}</tbody>
          </table>
        </Card>
      )}
    </div>
  );
}

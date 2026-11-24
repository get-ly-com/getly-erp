import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, Stat } from '@/components/PlanningKit';
import { SkeletonStats } from '@/components/Skeleton';
import { formatDate } from '@/lib/api';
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
type TaxRow = { country: string; tax_year: string; ends_on: string | null; state?: string; days_left?: number; pending?: string | null; from?: string };
type TaxTables = { soon_days: number; tables: TaxRow[]; next?: TaxRow[]; all: TaxRow[] | null };

const BADGE: Record<Status, string> = { done: 'Done', test: 'Test mode', todo: 'To do', na: 'Not needed' };

export default function GoLivePage() {
  return <AppShell><GoLive /></AppShell>;
}

function GoLive() {
  const account = useAccount();
  const [data, setData] = useState<Checklist | null>(null);
  const [keys, setKeys] = useState<PlatformKey[] | null>(null);
  const [tables, setTables] = useState<TaxTables | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try { setData(await rpc<Checklist>('analytics', 'go_live_checklist')); setError(''); } catch (err: any) { setError(err.message); }
    try {
      if (await platformApi.isAdmin()) {
        const { data: s } = await getSupabase().auth.getSession();
        const r = await fetch('/api/platform/readiness', { headers: { Authorization: `Bearer ${s.session?.access_token || ''}` } });
        if (r.ok) setKeys((await r.json()).keys);
        try { setTables(await rpc<TaxTables>('public', 'platform_tax_tables', {}, false)); } catch { /* optional */ }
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
      {tables && (
        <Card title="Payroll tax tables" aside={<span className="muted small">Platform admins only · migration 1129</span>}>
          <p className="muted small">Each country&apos;s figures are for one tax year. These have ended or end within {tables.soon_days} days: load next year&apos;s figures (research, check, migration) before then. Companies see a notice on their pack once its year has ended.</p>
          {tables.tables.length === 0 ? <p className="muted">Every table is current for at least {tables.soon_days} days.</p> : (
            <table className="table">
              <tbody>{tables.tables.map((t) => (
                <tr key={t.country}>
                  <td style={{ width: 120 }}><span className={`badge ${t.state === 'ended' ? 'bad' : 'warn'}`}>{t.state === 'pending' ? 'Loaded, to confirm' : t.state === 'ended' ? 'Ended' : t.state === 'no_end_date' ? 'No end date' : `${t.days_left} days left`}</span></td>
                  <td><strong>{t.country}</strong> · {t.tax_year}<div className="muted small">{t.state === 'pending' ? `Next year loaded. Still to confirm: ${t.pending}` : t.ends_on ? `Year ends ${formatDate(t.ends_on)}; next year not loaded yet` : 'No end date recorded'}</div></td>
                </tr>))}</tbody>
            </table>
          )}
          {tables.next && tables.next.length > 0 && (
            <p className="muted small">Next year loaded, switching over on its start date: {tables.next.map((t) => `${t.country} (${formatDate(t.from || '')}${t.pending ? ', to confirm' : ''})`).join(', ')}.</p>
          )}
        </Card>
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

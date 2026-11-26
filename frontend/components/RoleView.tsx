import Link from 'next/link';
import { ReactNode, useCallback, useEffect, useState } from 'react';
import AnalyticsNav, { Attention, AttentionItem } from '@/components/AnalyticsNav';
import { useAccount } from '@/components/AppShell';
import CeoPlan from '@/components/CeoPlan';
import CeoReports from '@/components/CeoReports';
import ErrorNotice from '@/components/ErrorNotice';
import RootCause from '@/components/RootCause';
import { SkeletonStats } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import a from '@/styles/analytics.module.css';

// Shared frame for the CFO and COO views (migration 938): headline numbers, a rule-based "needs attention" list,
// that role's part of the 90-day plan and the report library opened on that role's tab.

export type RoleOverview = {
  base: string; can_act: boolean; metrics: Record<string, number | string | undefined>;
  attention: { tone: 'warn' | 'danger'; flag: string; text: string; link: string | null; metric?: string }[];
};

export default function RoleView({ fn, title, line, clear, role, scope, planTitle, top, render }: {
  fn: 'cfo_overview' | 'coo_overview'; title: string; line: string; clear: string; role: string;
  scope: 'finance' | 'ops'; planTitle: string; top?: ReactNode;
  render: (m: RoleOverview['metrics'], base: string) => ReactNode;
}) {
  const account = useAccount();
  const [data, setData] = useState<RoleOverview | null>(null);
  const [error, setError] = useState('');
  const [why, setWhy] = useState<string | null>(null);
  const load = useCallback(async () => {
    try { setData(await rpc<RoleOverview>('analytics', fn)); setError(''); } catch (err: any) { setError(err.message); }
  }, [fn]);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  const head = (
    <div className="page-head">
      <div><h1>{title}</h1><p className="muted">{line}</p></div>
    </div>
  );
  if (error) return <div className="stack"><AnalyticsNav />{head}<ErrorNotice message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><AnalyticsNav />{head}<SkeletonStats /></div>;

  const base = data.base || 'USD';
  const items: AttentionItem[] = data.attention.map((x, i) => ({
    key: `${i}-${x.flag}`, tone: x.tone, flag: x.flag, text: x.text,
    action: (
      <span style={{ display: 'inline-flex', gap: 8 }}>
        {x.metric && <button type="button" className="btn ghost small" onClick={() => setWhy(x.metric || null)}>Why?</button>}
        {x.link && <Link className="btn ghost small" href={x.link}>Open</Link>}
      </span>
    )
  }));

  return (
    <div className={`stack ${a.touch}`}>
      <AnalyticsNav />
      {head}
      {render(data.metrics || {}, base)}
      <Attention items={items} title="Needs attention" clear={clear} />
      {top}
      <CeoPlan scope={scope} title={planTitle} />
      <CeoReports base={base} initialRole={role} title={`${role} reports`} />
      <RootCause metric={why} onClose={() => setWhy(null)} />
    </div>
  );
}

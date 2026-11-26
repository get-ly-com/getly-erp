import Link from 'next/link';
import { useEffect, useMemo, useState } from 'react';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { Card } from '@/components/PlanningKit';
import { rpc } from '@/lib/db';

// Report coverage (migrations 977n/o): every title in the November report plan (740 titles under 74 headings) with what
// answers it today: a live report (link), a report built for it, or why the ERP cannot answer it. Nothing is faked:
// "not possible" means the data is not recorded, and the reason says what would make it possible.

type Item = { heading: string; n: number; title: string; status: 'live' | 'built' | 'not_possible' | 'todo'; key: string | null; reason: string | null };
type Coverage = { totals: Record<string, number>; items: Item[] };

const LABEL: Record<Item['status'], string> = { live: 'Live', built: 'Built', not_possible: 'Not possible', todo: 'Being checked' };
const linkFor = (key: string) => (key.startsWith('page:') ? key.slice(5) : `/dashboard/analytics/reports?report=${encodeURIComponent(key)}`);
const nice = (h: string) => h.charAt(0) + h.slice(1).toLowerCase().replace(/_/g, ' ');

export default function ReportCoveragePage() {
  return <AppShell><ReportCoverage /></AppShell>;
}

function ReportCoverage() {
  const account = useAccount();
  const [c, setC] = useState<Coverage | null>(null);
  const [error, setError] = useState('');
  const [status, setStatus] = useState<'all' | Item['status']>('all');
  const [q, setQ] = useState('');
  useEffect(() => { if (account?.tenantId) rpc<Coverage>('analytics', 'report_coverage').then(setC).catch((e) => setError(e.message)); }, [account?.tenantId]);

  const shown = useMemo(() => (c?.items || []).filter((i) => (status === 'all' || i.status === status)
    && (!q || `${i.heading} ${i.title} ${i.reason || ''}`.toLowerCase().includes(q.toLowerCase()))), [c, status, q]);
  const heads = Array.from(new Set(shown.map((i) => i.heading)));
  const t = c?.totals || {};
  const total = Object.values(t).reduce((a, b) => a + b, 0);

  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Report coverage</h1>
          <p className="muted">Every title in the November report plan and what answers it today. {total ? `${total} titles under 74 headings.` : ''} Live and built ones open from here; the rest say why the data is not there.</p>
        </div>
        <Link className="btn ghost" href="/dashboard/analytics/reports">Reports library</Link>
      </div>
      {error && <ErrorNotice message={error} />}
      {c && (
        <>
          <div className="stats-grid" style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(150px, 1fr))', gap: 12 }}>
            {(['live', 'built', 'not_possible', 'todo'] as const).filter((k) => t[k]).map((k) => (
              <button key={k} type="button" className="card" style={{ textAlign: 'left', cursor: 'pointer', outline: status === k ? '2px solid var(--accent)' : undefined }} onClick={() => setStatus(status === k ? 'all' : k)}>
                <span className="muted small">{LABEL[k]}</span><div style={{ fontSize: 24, fontWeight: 700 }}>{t[k]}</div>
              </button>
            ))}
          </div>
          <p className="muted small" style={{ margin: 0 }}>Note: 65 of the 74 headings in the plan repeat the same 10 generic titles. Each was matched to the report that really answers it for that area, or marked not possible where the area does not record the data.</p>
          <input type="search" placeholder="Search titles, headings or reasons" value={q} onChange={(e) => setQ(e.target.value)} style={{ maxWidth: 420 }} />
          {heads.map((h) => (
            <Card key={h} title={nice(h)} aside={<span className="muted small">{shown.filter((i) => i.heading === h && i.status !== 'not_possible').length} of {shown.filter((i) => i.heading === h).length} answered</span>}>
              <div className="table-wrap"><table>
                <thead><tr><th>#</th><th>Title</th><th>Status</th><th>Answered by, or why not</th></tr></thead>
                <tbody>{shown.filter((i) => i.heading === h).map((i) => (
                  <tr key={`${i.heading}${i.n}`}>
                    <td className="num muted">{i.n}</td><td className="wrap">{i.title}</td>
                    <td><span className={`badge ${i.status === 'live' || i.status === 'built' ? 'done' : i.status === 'todo' ? 'info' : ''}`}>{LABEL[i.status]}</span></td>
                    <td className="wrap small">{i.key ? <Link href={linkFor(i.key)}>Open report ›</Link> : <span className="muted">{i.reason || '—'}</span>}</td>
                  </tr>
                ))}</tbody>
              </table></div>
            </Card>
          ))}
        </>
      )}
    </div>
  );
}

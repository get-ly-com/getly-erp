import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import AuditReport, { type Audit } from '@/components/AuditReport';
import ErrorNotice from '@/components/ErrorNotice';
import { Card } from '@/components/PlanningKit';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import UiStat from '@/components/ui/Stat';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import { count } from '@/lib/format';

// AI staff audit (migration 4914): bring in your data, let every hired AI staff member
// check it once (planning.run_staff, one after another), then keep a one-page report
// (planning.staff_audit). ?run=1 starts it, for links from the import screen.
// ErpJoy's own team also sees every audit run, to follow up (planning.staff_audits_all).

export default function AuditPage() {
  return <AppShell><AuditScreen /></AppShell>;
}

type StaffRow = { key: string; title: string; working: number };
type Progress = { at: number; total: number; title: string } | null;
type AuditRow = { id: string; run_at: string; company: string | null; trade: string | null; run_by: string | null; found: number; hours: number; on_its_own: number; money: number; currency: string | null };

function AuditScreen() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const manager = Boolean(account?.isManager);
  const company = account?.me.tenant.name || 'your company';
  const router = useRouter();
  const [audit, setAudit] = useState<Audit | null | undefined>(undefined);
  const [progress, setProgress] = useState<Progress>(null);
  const [error, setError] = useState('');
  const started = useRef(false);

  const loadLatest = useCallback(() => rpc<Audit | null>('planning', 'staff_audit_latest')
    .then((a) => setAudit(a && (a as any).found !== undefined ? a : null), (err: any) => { setAudit(null); setError(err?.message || 'Something went wrong'); }), []);
  useEffect(() => { if (tenant) loadLatest(); }, [tenant, loadLatest]);

  const run = useCallback(async () => {
    if (progress) return;
    setError('');
    try {
      const report = await rpc<{ staff: StaffRow[] }>('planning', 'ai_staff_report', { p_from: null, p_to: null });
      const hired = report.staff.filter((s) => s.working > 0);
      if (!hired.length) { toast.error('No AI staff are hired', { detail: 'Hire at least one on the AI staff page first.' }); return; }
      for (let i = 0; i < hired.length; i += 1) {
        setProgress({ at: i + 1, total: hired.length, title: hired[i].title });
        try { await rpc('planning', 'run_staff', { p_staff: hired[i].key }); } catch { /* one staff member failing doesn't stop the audit */ }
      }
      setProgress({ at: hired.length, total: hired.length, title: 'Writing your report' });
      const done = await rpc<Audit & { emailed?: boolean }>('planning', 'staff_audit');
      setAudit(done);
      toast.success('Your AI staff audit is ready', done.emailed ? { detail: 'We’ve also emailed you the summary.' } : undefined);
    } catch (err: any) {
      setError(err?.message || 'The audit didn’t finish');
    } finally {
      setProgress(null);
    }
  }, [progress]);

  useEffect(() => {
    if (!tenant || !manager || started.current || router.query.run !== '1' || audit === undefined) return;
    started.current = true;
    run();
  }, [tenant, manager, router.query.run, audit, run]);

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <nav aria-label="Breadcrumb" className="muted small no-print"><Link href="/dashboard/brain">Brain</Link> · <Link href="/dashboard/brain/staff">AI staff</Link></nav>
          <h1>AI staff audit</h1>
          <p className="muted">Your AI staff check your own records once and show you what they would take off your team: the jobs, the money involved and the hours. What they find waits for you in My work, unless you have already let them finish that kind of job on their own.</p>
        </div>
        <div className="no-print" style={{ display: 'flex', gap: 8 }}>
          {audit && <button className="ghost" onClick={() => window.print()}>Print or save as PDF</button>}
          {manager && <button disabled={Boolean(progress)} onClick={run}>{progress ? `Checking ${progress.at} of ${progress.total}…` : audit ? 'Run it again' : 'Run the audit'}</button>}
        </div>
      </div>

      <ErrorNotice title="The audit didn’t finish" message={error} onRetry={manager ? run : undefined} />
      {progress && <div className="notice" aria-live="polite">{progress.title} is checking your records… ({progress.at} of {progress.total})</div>}
      {!manager && <div className="notice">Owners and admins can run the audit.</div>}

      {audit === undefined ? <Skeleton height={220} /> : audit ? <AuditReport audit={audit} company={company} /> : !progress && (
        <Card title="How it works">
          <ol style={{ margin: 0, paddingLeft: 20, lineHeight: 1.8 }}>
            <li><Link href="/dashboard/import">Bring in your data</Link>: customers, invoices, bills, stock, staff. A spreadsheet or an export from your old system is fine.</li>
            <li>Run the audit. Each AI staff member checks their part of the business, which takes a minute or two.</li>
            <li>Read the report: what they found, the money involved and the hours it would save. Print it or save it as a PDF.</li>
          </ol>
        </Card>
      )}

      {audit && (
        <div className="no-print" style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
          <Link className="button primary" href="/dashboard/brain/my-work">See the jobs in My work</Link>
          <Link className="button ghost" href="/dashboard/brain/my-work#follow-ups">Let them finish follow-ups</Link>
          <Link className="button ghost" href="/start">Get your price</Link>
        </div>
      )}

      <AllAudits />
    </div>
  );
}

type Funnel = { companies: number; audits_7d: number; audits_all: number; price_requests: number; demo_audits: number };

// ErpJoy team only: is the free audit turning into sales? Demo companies are left out.
function FunnelCard({ funnel }: { funnel: Funnel }) {
  return (
    <div className="no-print"><Card title="Free audit funnel" aside="ErpJoy team only">
      <div className="stats">
        <UiStat label="Companies audited" value={count(funnel.companies)} note={`${count(funnel.audits_all)} audits in all, demo companies left out`} />
        <UiStat label="Audits in the last 7 days" value={count(funnel.audits_7d)} />
        <UiStat label="Asked for a price after an audit" value={count(funnel.price_requests)} note="Same email asked for a price after their audit" />
      </div>
    </Card></div>
  );
}

// ErpJoy team only: every audit run, so someone can call the business. Hidden for everyone else.
function AllAudits() {
  const [rows, setRows] = useState<AuditRow[] | null>(null);
  const [funnel, setFunnel] = useState<Funnel | null>(null);
  useEffect(() => {
    getSupabase().rpc('platform_admin_me').then(({ data }) => {
      if (data !== true) return;
      rpc<AuditRow[]>('planning', 'staff_audits_all', { p_limit: 200 }, false).then(setRows, () => setRows(null));
      rpc<Funnel>('planning', 'staff_audit_funnel', {}, false).then(setFunnel, () => setFunnel(null));
    });
  }, []);
  if (!rows) return null;
  return (
    <>
    {funnel && <FunnelCard funnel={funnel} />}
    <div className="no-print"><Card title="Every audit run" aside="ErpJoy team only">
      {rows.length === 0 ? <p className="muted" style={{ margin: 0 }}>No audits yet.</p> : (
        <table>
          <thead><tr><th>When</th><th>Company</th><th>Trade</th><th>Run by</th><th className="num">Jobs</th><th className="num">Hours</th><th className="num">On its own</th><th className="num">Money</th></tr></thead>
          <tbody>
            {rows.map((r) => (
              <tr key={r.id}>
                <td>{formatDate(r.run_at)}</td><td>{r.company || '—'}</td><td>{r.trade || '—'}</td><td>{r.run_by || '—'}</td>
                <td className="num">{count(r.found)}</td><td className="num">{r.hours} h</td><td className="num">{count(r.on_its_own)}</td>
                <td className="num">{r.money > 0 && r.currency ? money(r.money, r.currency) : '—'}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </Card></div>
    </>
  );
}

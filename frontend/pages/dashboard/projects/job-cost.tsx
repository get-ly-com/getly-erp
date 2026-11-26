import Link from 'next/link';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import ps from '@/styles/projects.module.css';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function JobCost() {
  return <AppShell><JobCostApp /></AppShell>;
}

const num = (value: any) => Number(value || 0);

function JobCostApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc('projects', 'job_cost_report'));
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const rows: any[] = data?.rows || [];
  const pos: any[] = data?.unallocated_pos || [];
  const total = (key: string) => rows.reduce((sum, r) => sum + num(r[key]), 0);
  const over = total('over_under');

  const allocate = (po: any, projectId: string) => run(async () => {
    if (!projectId) return;
    try {
      await rpc('projects', 'link_po_to_project', { p_po: po.id, p_project: projectId });
      toast.success(`${po.po_number} allocated`);
      await load();
    } catch (err: any) { toast.error(err.message); }
  });

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Job cost and WIP</h1>
          <p className="muted">Budget against committed and actual cost for every job, with earned revenue and over or under billing (cost-to-cost method).</p>
        </div>
      </div>
      <ErrorNotice message={error} onRetry={load} />
      {!data ? (error ? null : <SkeletonTable rows={5} columns={9} />) : rows.length === 0 ? (
        <div className="card"><EmptyState icon="projects" title="No active jobs" line="Create a project and build its bill of quantities to see job costs." action={{ label: 'New project', href: '/dashboard/projects?new=1' }} /></div>
      ) : (
        <>
          <p className={ps.headline}>
            {Math.abs(over) < 1 ? 'Billing is in line with work done.'
              : over > 0 ? <>Billed <span className="num">{money(over)}</span> ahead of work done (over-billed, a liability).</>
                : <>Work worth <span className="num">{money(-over)}</span> is done but not yet billed (under-billed).</>}
          </p>
          <div className="stats">
            <div className="card"><span className="muted">Contract value</span><strong>{money(total('contract_value'))}</strong></div>
            <div className="card"><span className="muted">Actual cost</span><strong>{money(total('actual_cost'))}</strong></div>
            <div className="card"><span className="muted">Committed (open POs)</span><strong>{money(total('committed'))}</strong></div>
            <div className="card"><span className="muted">Billed to date</span><strong>{money(total('billed'))}</strong></div>
          </div>
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Job</th><th className="num">Contract</th><th className="num">Budget</th><th className="num">Committed</th><th className="num">Actual</th>
                <th className="num">Variance</th><th className="num">Complete</th><th className="num">Earned</th><th className="num">Billed</th><th className="num">Over / under</th><th className="num">Projected margin</th></tr></thead>
              <tbody>
                {rows.map((r) => (
                  <tr key={r.id}>
                    <td><Link href={`/dashboard/projects/contracts?project=${r.id}`}>{r.number} {r.name}</Link>
                      {num(r.pending_changes) > 0 && <div className="muted small">{money(r.pending_changes)} in change orders awaiting the client</div>}</td>
                    <td className="num">{money(r.contract_value)}{num(r.approved_changes) > 0 && <div className="muted small">incl. {money(r.approved_changes)} CO</div>}</td>
                    <td className="num">{money(r.budget)}</td>
                    <td className="num">{money(r.committed)}</td>
                    <td className="num">{money(r.actual_cost)}</td>
                    <td className="num" style={{ color: num(r.budget_variance) < 0 ? 'var(--bad)' : undefined }}>{money(r.budget_variance)}</td>
                    <td className="num">{num(r.pct_complete)}%</td>
                    <td className="num">{money(r.earned)}</td>
                    <td className="num">{money(r.billed)}</td>
                    <td className="num"><span className={`badge ${num(r.over_under) > 0 ? 'warn' : num(r.over_under) < 0 ? 'bad' : 'good'}`}>{num(r.over_under) > 0 ? 'Over ' : num(r.over_under) < 0 ? 'Under ' : ''}{money(Math.abs(num(r.over_under)))}</span></td>
                    <td className="num" style={{ color: num(r.projected_margin) < 0 ? 'var(--bad)' : undefined }}>{money(r.projected_margin)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <p className="muted small">Actual cost is BOQ actuals plus approved timesheet labour plus billed purchase orders. Committed is approved or pending purchase orders not yet billed. Estimated cost is the budget, or actual plus committed if higher.</p>
          {pos.length > 0 && (
            <div className="card stack">
              <h3>Purchase orders not on a job</h3>
              <p className="muted small">Allocate each to a job so it counts as committed cost.</p>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>PO</th><th>Date</th><th>Status</th><th className="num">Amount</th><th>Job</th></tr></thead>
                  <tbody>
                    {pos.map((po) => (
                      <tr key={po.id}>
                        <td>{po.po_number}</td><td>{formatDate(po.order_date)}</td><td>{po.status}</td><td className="num">{money(po.amount)}</td>
                        <td><select aria-label={`Job for ${po.po_number}`} defaultValue="" disabled={busy} onChange={(e) => allocate(po, e.target.value)}>
                          <option value="">Choose job</option>
                          {rows.map((r) => <option key={r.id} value={r.id}>{r.number} {r.name}</option>)}
                        </select></td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </div>
          )}
        </>
      )}
    </div>
  );
}

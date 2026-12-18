import { Fragment, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import PlatformNav from '@/components/PlatformNav';
import { rpc } from '@/lib/db';

// Platform admin: the nightly books check across every company.
type Run = { id: string; ran_at: string; finished_at: string | null; companies: number; failing_companies: number; critical: number; warnings: number; new_critical: number; errors: number };
type Point = { ran_at: string; critical: number; warnings: number; new_critical: number; failing_companies: number };
type Finding = { tenant_id: string; company: string | null; check: string; severity: string; count: number; sample: unknown; is_new: boolean };
type Data = { run: Run | null; history: Point[]; findings: Finding[] };

const LABELS: Record<string, string> = {
  unbalanced_entries: 'Journal entries where debits and credits differ',
  empty_entries: 'Journal entries with no lines',
  orphan_lines: 'Journal lines with a missing entry or account',
  invoice_paid_mismatch: "Invoice 'paid' amount differs from its payments",
  bill_paid_mismatch: "Bill 'paid' amount differs from its payments",
  ar_control: 'Customer balances differ from the receivables account',
  ap_control: 'Supplier balances differ from the payables account',
  stock_vs_movements: 'Stock on hand differs from stock movements',
  stock_vs_locations: 'Stock on hand differs from stock by location',
  negative_stock: 'Items with stock below zero',
  duplicate_numbers: 'Duplicate document numbers',
  closed_period_entries: 'Entries posted into a closed period',
  trial_balance_off: 'Trial balance does not total zero',
  posting_missing: 'Posted invoices or bills with no journal entry',
  bad_line_amounts: 'Journal lines that are negative or two-sided',
  check_failed: 'The check itself failed for this company',
};

const when = (s: string) => new Date(s).toLocaleString();

export default function BooksCheckPage() {
  return <AppShell><PlatformNav /><BooksCheck /></AppShell>;
}

function BooksCheck() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [show, setShow] = useState<'critical' | 'all'>('critical');
  const [open, setOpen] = useState<string | null>(null);

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('core', 'books_check_latest', {}, false)); setError(''); }
    catch (e: any) { setError(e.message || 'Could not load the books check'); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const rows = useMemo(() => (data?.findings || []).filter((f) => show === 'all' || f.severity === 'critical'), [data, show]);

  if (error && !data) return <main className="page"><p role="alert">{error}</p></main>;
  if (!data) return <main className="page"><p className="muted">Loading…</p></main>;

  const run = data.run;
  return (
    <main className="page">
      <h1>Books check</h1>
      <p className="muted">Every night at 02:40 UTC, every company's books are checked: entries balance, the trial balance totals zero, every posted invoice and bill has its journal, paid amounts match payments, customer and supplier balances match their control accounts, and stock agrees. A finding marked <strong>new</strong> was not there the night before.</p>

      {!run ? <p>No run yet. The first one happens tonight.</p> : (
        <>
          <div className="stat-row">
            <div className="stat"><span className="muted">Last run</span><strong>{when(run.ran_at)}</strong></div>
            <div className="stat"><span className="muted">Companies checked</span><strong>{run.companies}</strong></div>
            <div className="stat"><span className="muted">Critical</span><strong style={{ color: run.critical ? 'var(--danger, #c0392b)' : undefined }}>{run.critical}</strong></div>
            <div className="stat"><span className="muted">New critical</span><strong style={{ color: run.new_critical ? 'var(--danger, #c0392b)' : undefined }}>{run.new_critical}</strong></div>
            <div className="stat"><span className="muted">Warnings</span><strong>{run.warnings}</strong></div>
          </div>
          {run.errors > 0 && <p role="alert">The check could not run for {run.errors} {run.errors === 1 ? 'company' : 'companies'}. They are listed below.</p>}

          <div className="card">
            <div className="form-actions" role="tablist">
              <button type="button" role="tab" aria-selected={show === 'critical'} className={show === 'critical' ? 'primary small' : 'ghost small'} onClick={() => setShow('critical')}>Critical</button>
              <button type="button" role="tab" aria-selected={show === 'all'} className={show === 'all' ? 'primary small' : 'ghost small'} onClick={() => setShow('all')}>Everything</button>
            </div>
            {rows.length === 0 ? <p>Nothing to fix. {show === 'critical' ? 'No critical findings.' : 'All checks passed.'}</p> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Company</th><th>Problem</th><th>Severity</th><th>Count</th><th /></tr></thead>
                  <tbody>
                    {rows.map((f) => {
                      const key = `${f.tenant_id}-${f.check}`;
                      return (
                        <Fragment key={key}>
                          <tr>
                            <td>{f.company || f.tenant_id}</td>
                            <td>{LABELS[f.check] || f.check}{f.is_new && <span className="badge danger" style={{ marginLeft: 6 }}>new</span>}</td>
                            <td><span className={f.severity === 'critical' ? 'badge danger' : 'badge warning'}>{f.severity}</span></td>
                            <td>{f.count}</td>
                            <td><button type="button" className="ghost small" aria-expanded={open === key} onClick={() => setOpen(open === key ? null : key)}>{open === key ? 'Hide' : 'Details'}</button></td>
                          </tr>
                          {open === key && (
                            <tr><td colSpan={5}><pre style={{ whiteSpace: 'pre-wrap', margin: 0 }}>{JSON.stringify(f.sample, null, 2)}</pre></td></tr>
                          )}
                        </Fragment>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            )}
          </div>

          {data.history.length > 1 && (
            <div className="card">
              <h2>Last {data.history.length} nights</h2>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Run</th><th>Critical</th><th>New critical</th><th>Warnings</th><th>Companies with findings</th></tr></thead>
                  <tbody>
                    {data.history.map((h) => (
                      <tr key={h.ran_at}><td>{when(h.ran_at)}</td><td>{h.critical}</td><td>{h.new_critical}</td><td>{h.warnings}</td><td>{h.failing_companies}</td></tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </div>
          )}
        </>
      )}
    </main>
  );
}

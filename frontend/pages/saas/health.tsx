import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Books health check for owners and admins: runs core.integrity_report (read-only) and explains
// each finding in plain words. Nothing here changes data.
export default function Health() {
  return <AppShell><HealthApp /></AppShell>;
}

type Finding = { check: string; severity: 'critical' | 'warning'; count: number; sample: Record<string, any>[] };
type Report = { checked_at: string; problems: number; findings: Finding[] };

const ABOUT: Record<string, { title: string; ok: string; bad: string; fix: string }> = {
  unbalanced_entries: {
    title: 'Every journal entry balances',
    ok: 'Debits equal credits on every entry.',
    bad: 'Some entries have more on one side than the other, so the trial balance will be off.',
    fix: 'Open the entry and correct or reverse it. Ask your accountant if you are unsure.'
  },
  empty_entries: {
    title: 'No empty journal entries',
    ok: 'Every entry has lines.',
    bad: 'Some entries have no lines at all. They do no harm to totals but clutter the journal.',
    fix: 'These usually come from an interrupted save. They can be reversed or left alone.'
  },
  orphan_lines: {
    title: 'Every journal line belongs somewhere',
    ok: 'All lines point to a real entry and account in this company.',
    bad: 'Some lines point to an entry or account that is missing or belongs to another company.',
    fix: 'Contact support. This needs a careful look, not a manual edit.'
  },
  invoice_paid_mismatch: {
    title: 'Invoice payments add up',
    ok: 'The paid amount on every invoice matches its recorded payments.',
    bad: 'Some invoices show a paid amount that differs from the payments recorded against them.',
    fix: 'Check the payments and any credit notes on these invoices. A refund or credit after payment is a common cause.'
  },
  bill_paid_mismatch: {
    title: 'Bill payments add up',
    ok: 'The paid amount on every bill matches its recorded payments.',
    bad: 'Some bills show a paid amount that differs from the payments recorded against them.',
    fix: 'Check the payments and vendor credits on these bills.'
  },
  ar_control: {
    title: 'Receivables match open invoices',
    ok: 'The Accounts Receivable balance equals what customers still owe.',
    bad: 'The Accounts Receivable balance in the ledger differs from the total of open invoices.',
    fix: 'Look for manual journals posted to Accounts Receivable, or invoices edited after posting.'
  },
  ap_control: {
    title: 'Payables match open bills',
    ok: 'The Accounts Payable balance equals what you still owe suppliers.',
    bad: 'The Accounts Payable balance in the ledger differs from the total of open bills.',
    fix: 'Look for manual journals posted to Accounts Payable, or bills edited after posting.'
  },
  stock_vs_movements: {
    title: 'Stock counts match their history',
    ok: 'Each item’s quantity equals the sum of its stock movements.',
    bad: 'Some items show a quantity that their movement history does not explain.',
    fix: 'Do a stock count for these items so the history and the number line up again.'
  },
  stock_vs_locations: {
    title: 'Stock by location adds up',
    ok: 'Quantities across locations add up to each item’s total.',
    bad: 'For some items, the quantities at each location don’t add up to the total.',
    fix: 'Count the item at each location.'
  },
  negative_stock: {
    title: 'No negative stock',
    ok: 'No item has less than zero on hand.',
    bad: 'Some items show less than zero on hand, usually because a sale was recorded before the stock arrived.',
    fix: 'Record the missing purchase or do a stock count.'
  },
  duplicate_numbers: {
    title: 'Document numbers are unique',
    ok: 'No invoice, bill or journal number is used twice.',
    bad: 'Some numbers are used more than once, which auditors and tax offices will question.',
    fix: 'Renumber the newer duplicate or add a note explaining it.'
  },
  closed_period_entries: {
    title: 'Closed periods stayed closed',
    ok: 'Nothing was posted into a period after it was closed or locked.',
    bad: 'Some entries were posted into a closed or locked period after it was closed.',
    fix: 'Review these entries with whoever closed the period. Reports already shared may be out of date.'
  }
};

const MONEY_KEYS = new Set(['debit', 'credit', 'amount_paid', 'payments', 'ledger', 'open_invoices', 'open_bills', 'difference']);
const LABELS: Record<string, string> = {
  entry_number: 'Entry', number: 'Number', date: 'Date', debit: 'Debit', credit: 'Credit', amount_paid: 'Marked paid',
  payments: 'Payments', ledger: 'Ledger', open_invoices: 'Open invoices', open_bills: 'Open bills', difference: 'Difference',
  sku: 'SKU', name: 'Item', quantity: 'Quantity', movements: 'From history', locations: 'At locations', kind: 'Type',
  times: 'Used', posted: 'Posted', source: 'From'
};
const show = (key: string, value: any) => {
  if (value === null || value === undefined) return '—';
  if (MONEY_KEYS.has(key)) return money(value);
  if (key === 'posted') return new Date(value).toLocaleString();
  return String(value);
};

function HealthApp() {
  const [report, setReport] = useState<Report | null>(null);
  const [problem, setProblem] = useState('');
  const [busy, setBusy] = useState(false);

  const load = async () => {
    setBusy(true);
    try {
      setReport(await rpc<Report>('core', 'integrity_report'));
      setProblem('');
    } catch (err: any) {
      setProblem(err?.message || 'The health check couldn’t run just now.');
    } finally {
      setBusy(false);
    }
  };
  useEffect(() => { load(); }, []);

  if (problem && !report) {
    return (
      <div className="stack">
        <div className="page-head"><div><h1>Books health check</h1></div></div>
        <ErrorNotice title="Can’t show the health check" message={problem} onRetry={load} />
      </div>
    );
  }
  if (!report) {
    return <div className="stack" role="status" aria-label="Checking your books"><Skeleton width={240} height={28} /><SkeletonStats count={3} /><Skeleton width="100%" height={180} /></div>;
  }

  const bad = report.findings.filter((f) => f.count > 0).sort((x, y) => Number(y.severity === 'critical') - Number(x.severity === 'critical') || y.count - x.count);
  const good = report.findings.filter((f) => f.count === 0);
  const critical = bad.filter((f) => f.severity === 'critical').length;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Books health check</h1>
          <p className="muted">We read your ledger, invoices, bills and stock and check that they agree. Nothing is changed. Last checked {new Date(report.checked_at).toLocaleString()}.</p>
        </div>
        <button type="button" className="button" onClick={load} disabled={busy}>{busy ? 'Checking…' : 'Check again'}</button>
      </div>

      {problem && <ErrorNotice title="The last check didn’t run" message={`${problem} The results below are from the previous check.`} onRetry={load} />}
      {bad.length > 0 && <p className="notice" role="status"><strong>Start with:</strong> {(ABOUT[bad[0].check] || { title: bad[0].check }).title}{critical ? ` (${critical} serious ${critical === 1 ? 'issue' : 'issues'} in total)` : ''}.</p>}
      <div className="stats" aria-live="polite">
        <div className="card"><div className="stat-label">Checks passed</div><div className="stat-value">{good.length} of {report.findings.length}</div></div>
        <div className="card"><div className="stat-label">Need attention</div><div className="stat-value">{bad.length}</div></div>
        <div className="card"><div className="stat-label">Serious</div><div className="stat-value">{critical}</div></div>
      </div>

      {bad.length === 0 && (
        <EmptyState tone="done" icon="check" title="Everything adds up" line="Your journal balances, payments match, and stock agrees with its history." />
      )}

      {bad.map((f) => {
        const about = ABOUT[f.check] || { title: f.check, ok: '', bad: '', fix: '' };
        const cols = Array.from(new Set(f.sample.flatMap((row) => Object.keys(row))));
        return (
          <section key={f.check} className="card stack">
            <div>
              <h2>{about.title} <span className={`badge ${f.severity === 'critical' ? 'overdue' : 'pending'}`}>{f.severity === 'critical' ? 'Serious' : 'Worth a look'}</span></h2>
              <p>{about.bad} {f.count > 1 && <strong>{f.count} found.</strong>}</p>
              <p className="muted">What to do: {about.fix}</p>
            </div>
            {f.sample.length > 0 && (
              <div className="table-wrap">
                <table aria-label={`${about.title}: examples`}>
                  <thead><tr>{cols.map((c) => <th key={c} className={MONEY_KEYS.has(c) ? 'num' : undefined}>{LABELS[c] || c}</th>)}</tr></thead>
                  <tbody>
                    {f.sample.map((row, i) => <tr key={i}>{cols.map((c) => <td key={c} className={MONEY_KEYS.has(c) ? 'num' : undefined}>{show(c, row[c])}</td>)}</tr>)}
                  </tbody>
                </table>
                {f.count > f.sample.length && <p className="muted">Showing {f.sample.length} of {f.count}.</p>}
              </div>
            )}
          </section>
        );
      })}

      {good.length > 0 && (
        <section className="card stack">
          <h2>Passed</h2>
          <ul>
            {good.map((f) => <li key={f.check}><strong>{(ABOUT[f.check] || { title: f.check }).title}.</strong> <span className="muted">{ABOUT[f.check]?.ok}</span></li>)}
          </ul>
        </section>
      )}
    </div>
  );
}

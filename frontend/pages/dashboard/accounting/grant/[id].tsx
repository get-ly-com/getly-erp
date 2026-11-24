import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { Amount, styles } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import { CompareBars, type Tone } from '@/components/ui/DataViz';
import AppShell from '@/components/AppShell';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, queryId } from '@/lib/api';
import { rpc } from '@/lib/db';

// Printable spend-against-budget report for one grant, ready to send to the funder
export default function GrantReport() {
  return <AppShell><GrantReportApp /></AppShell>;
}

function GrantReportApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const [r, setR] = useState<any | null>(null);
  const [error, setError] = useState('');

  const load = () => {
    if (!id) return;
    setError('');
    rpc('accounting', 'grant_report', { p_grant: id }).then(setR).catch((err) => setError(err.message));
  };
  useEffect(load, [id]);

  const pct = (spent: number, budget: number) => (Number(budget) > 0 ? `${Math.round((100 * Number(spent)) / Number(budget))}%` : '—');

  return (
    <div className="stack">
      <div className="actions no-print">
        <Link href="/dashboard/accounting/grants">Back to grants</Link>
        <button className="primary" onClick={() => window.print()}>Print</button>
      </div>
      {error && <ErrorNotice title="Grant report didn’t load" message={error} onRetry={load} />}
      {!r ? (error ? null : <SkeletonTable rows={6} columns={5} />) : (
        <article className="card stack">
          <header>
            <p className="muted small">{r.organisation}</p>
            <h1>Grant report: {r.grant.name}</h1>
            <p className="muted">
              {[r.grant.funder && `Funder ${r.grant.funder}`, r.grant.reference && `Reference ${r.grant.reference}`, `Fund ${r.fund.name} (${r.fund.kind})`,
                r.grant.starts_on && `${formatDate(r.grant.starts_on)} to ${r.grant.ends_on ? formatDate(r.grant.ends_on) : 'open'}`].filter(Boolean).join(' · ')}
            </p>
            <p className="muted small">Prepared {formatDate(new Date().toISOString())}</p>
          </header>

          <div className="stats">
            <div className="card"><span className="muted small">Awarded</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={r.grant.awarded} /></strong></div>
            <div className="card"><span className="muted small">Received into the fund</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={r.received} /></strong></div>
            <div className="card"><span className="muted small">Spent</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={r.spent} /></strong><span className="muted small">{pct(r.spent, r.budget)} of budget</span></div>
            <div className="card"><span className="muted small">Budget left</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={Number(r.budget) - Number(r.spent)} /></strong></div>
          </div>

          {(() => {
            const over = r.lines.filter((l: any) => Number(l.budget) > 0 && Number(l.spent) > Number(l.budget));
            return (over.length > 0 || r.unbudgeted.length > 0) && (
              <div className={`card no-print ${styles.attention}`} role="note" aria-label="Needs attention">
                <strong>Needs attention</strong>
                <ul>
                  {over.length > 0 && <li>{over.length} budget {over.length === 1 ? 'line is' : 'lines are'} overspent: {over.map((l: any) => l.label || l.account).join(', ')}.</li>}
                  {r.unbudgeted.length > 0 && <li>{r.unbudgeted.length} {r.unbudgeted.length === 1 ? 'account has' : 'accounts have'} spend with no budget line. Funders may question these.</li>}
                </ul>
              </div>
            );
          })()}

          {r.lines.some((l: any) => Number(l.budget) > 0) && (
            <CompareBars rows={r.lines.filter((l: any) => Number(l.budget) > 0).map((l: any) => {
              const used = (100 * Number(l.spent)) / Number(l.budget);
              return { label: l.label || l.account, pct: used, tone: (used > 100 ? 'danger' : used > 85 ? 'warn' : 'good') as Tone };
            })} note="Share of each budget line spent so far." />
          )}

          <div className="table-wrap">
            <table>
              <thead><tr><th>Budget line</th><th className="num">Budget</th><th className="num">Spent</th><th className="num">Used</th><th className="num">Left</th></tr></thead>
              <tbody>
                {r.lines.length === 0 && <tr><td colSpan={5} className="muted">No budget lines yet.</td></tr>}
                {r.lines.map((l: any) => (
                  <tr key={l.account}>
                    <td>{l.label ? <><strong>{l.label}</strong> <span className="muted small">{l.account}</span></> : l.account}</td>
                    <td className="num"><Amount value={l.budget} /></td><td className="num"><Amount value={l.spent} /></td><td className="num">{pct(l.spent, l.budget)}</td><td className="num"><Amount value={l.remaining} strong /></td>
                  </tr>
                ))}
                {r.unbudgeted.map((l: any) => (
                  <tr key={l.account}><td>{l.account} <span className="badge">Not in budget</span></td><td>—</td><td><Amount value={l.spent} /></td><td>—</td><td>—</td></tr>
                ))}
                <tr><td><strong>Total</strong></td><td><strong><Amount value={r.budget} /></strong></td><td><strong><Amount value={r.spent} /></strong></td><td>{pct(r.spent, r.budget)}</td><td><Amount value={Number(r.budget) - Number(r.spent)} strong /></td></tr>
              </tbody>
            </table>
          </div>
          <p className="muted small">Spend is every cost posted to the {r.fund.name} fund between the grant’s start and end dates, taken straight from the ledger.</p>
          {r.grant.notes && <p>{r.grant.notes}</p>}
        </article>
      )}
    </div>
  );
}

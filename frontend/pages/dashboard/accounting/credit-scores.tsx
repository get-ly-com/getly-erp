import { useCallback, useEffect, useState } from 'react';
import { NameWithAvatar, PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import k from '@/styles/accounting.module.css';

// Customer credit scores (8020): a 0-100 score per customer from their own payment record, with every point
// explained. The list is ordered by who to chase first: big overdue balances with poor scores rise to the top.
// Read only. Owners, admins and accountants.

type Band = 'good' | 'watch' | 'risky' | 'high risk';
type Why = { points: number; reason: string };
type Row = {
  id: string; name: string; score: number; band: Band; owed: number; overdue: number; avg_late_days: number | null;
  oldest_days: number; limit_used_pct: number | null; disputes: number; chase_score: number; why: Why[];
};
type View = {
  base: string; as_of: string;
  totals: { customers: number; good: number; watch: number; risky: number; high_risk: number; owed: number; overdue: number; owed_at_risk: number };
  customers: Row[];
};

const BAND_COLOR: Record<Band, string> = {
  good: 'var(--accent)', watch: 'var(--warn, #b7791f)', risky: 'var(--danger)', 'high risk': 'var(--danger)'
};
const FILTERS: { key: 'all' | Band; label: string }[] = [
  { key: 'all', label: 'Everyone' }, { key: 'high risk', label: 'High risk' }, { key: 'risky', label: 'Risky' },
  { key: 'watch', label: 'Watch' }, { key: 'good', label: 'Good' }
];

export default function CreditScores() {
  return <AppShell><CreditScoresApp /></AppShell>;
}

function CreditScoresApp() {
  const [view, setView] = useState<View | null>(null);
  const [error, setError] = useState('');
  const [filter, setFilter] = useState<'all' | Band>('all');
  const [open, setOpen] = useState<string | null>(null);

  const load = useCallback(() => {
    setError('');
    rpc<View>('analytics', 'cs8020_scores', { p_limit: 300 })
      .then(setView)
      .catch((e: any) => setError(e?.message || 'Could not load credit scores'));
  }, []);
  useEffect(load, [load]);

  if (!view) {
    return (
      <div className="stack">
        <AccountingNav />
        {error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={4} /><SkeletonTable rows={6} columns={5} /></>}
      </div>
    );
  }

  const t = view.totals;
  const list = view.customers.filter((r) => filter === 'all' || r.band === filter);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead
        title="Customer credit scores"
        line="A score from 0 to 100 for every customer, based on how they have paid you. Click a customer to see why. The list starts with who to chase first."
      />

      <div className={k.statRow}>
        <div className={k.stat}>
          <span className="muted small">Customers scored</span>
          <span className={k.amount}>{t.customers}</span>
          <span className="muted small">{t.good} good, {t.watch} to watch</span>
        </div>
        <div className={k.stat}>
          <span className="muted small">Risky or high risk</span>
          <span className={k.amount} style={{ color: t.risky + t.high_risk > 0 ? 'var(--danger)' : 'var(--accent)' }}>{t.risky + t.high_risk}</span>
        </div>
        <div className={k.stat}>
          <span className="muted small">Owed to you</span>
          <span className={k.amount}>{money(t.owed, view.base)}</span>
          <span className="muted small">{money(t.overdue, view.base)} overdue</span>
        </div>
        <div className={k.stat}>
          <span className="muted small">Owed by customers scoring under 60</span>
          <span className={k.amount} style={{ color: t.owed_at_risk > 0 ? 'var(--danger)' : undefined }}>{money(t.owed_at_risk, view.base)}</span>
        </div>
      </div>

      <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
        {FILTERS.map((f) => (
          <button key={f.key} type="button" className={filter === f.key ? 'btn' : 'btn secondary'} onClick={() => setFilter(f.key)}>
            {f.label}
          </button>
        ))}
      </div>

      {list.length === 0 ? (
        <EmptyState title="No customers here" line="Scores appear once customers have invoices that are unpaid or were paid in the last 12 months." />
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr>
                <th>Customer</th><th>Score</th><th>Owed</th><th>Overdue</th><th>Usually pays</th><th>Oldest overdue</th>
              </tr>
            </thead>
            <tbody>
              {list.map((r) => (
                <ScoreRow key={r.id} row={r} base={view.base} open={open === r.id} onToggle={() => setOpen(open === r.id ? null : r.id)} />
              ))}
            </tbody>
          </table>
        </div>
      )}

      <details className="card">
        <summary>How the score works</summary>
        <p className="muted small">
          Everyone starts at 100. Points come off for paying late (up to 35), for how much of what they owe is overdue (up to 25),
          for an invoice 60 or 90+ days overdue (8 or 15), for being near or over their credit limit (5 or 10), for open disputes
          (5 each, up to 10) and for being a new customer (5). 80 and above is good, 60 to 79 is worth watching, 40 to 59 is risky,
          under 40 is high risk. Only your own records are used.
        </p>
      </details>
    </div>
  );
}

function ScoreRow({ row, base, open, onToggle }: { row: Row; base: string; open: boolean; onToggle: () => void }) {
  return (
    <>
      <tr onClick={onToggle} style={{ cursor: 'pointer' }} aria-expanded={open}>
        <td><NameWithAvatar name={row.name} /></td>
        <td>
          <strong style={{ color: BAND_COLOR[row.band] }}>{row.score}</strong>{' '}
          <span className="muted small">{row.band}</span>
        </td>
        <td>{money(row.owed, base)}</td>
        <td>{row.overdue > 0 ? money(row.overdue, base) : <span className="muted">None</span>}</td>
        <td>{row.avg_late_days == null ? <span className="muted">No history</span> : row.avg_late_days < 1 ? 'On time' : `${Math.round(row.avg_late_days)} days late`}</td>
        <td>{row.oldest_days > 0 ? `${row.oldest_days} days` : <span className="muted">None</span>}</td>
      </tr>
      {open && (
        <tr>
          <td colSpan={6}>
            <strong className="small">Why {row.score}?</strong>
            {row.why.length === 0 ? (
              <p className="muted small">Nothing counts against this customer. They pay on time and owe nothing overdue.</p>
            ) : (
              <ul className="small" style={{ margin: '4px 0 0 16px' }}>
                {row.why.map((w) => <li key={w.reason}>-{w.points}: {w.reason}</li>)}
              </ul>
            )}
          </td>
        </tr>
      )}
    </>
  );
}

import { useCallback, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';

// Cost center ledger (8000): revenue, expenses and net for each cost center (branch or department) over a date range,
// how much was left untagged, and the account totals and journal lines behind any one cost center.

type Center = { id: string; code: string; name: string; active: boolean; revenue: number; expenses: number; net: number; lines: number };
type Totals = { revenue: number; expenses: number; net: number; lines: number };
type AccountRow = { code: string; name: string; type: string; debit: number; credit: number; net: number };
type Line = { id: string; number: number; date: string; memo: string; account: string; debit: number; credit: number };
type View = {
  base: string; from: string; to: string; centers: Center[]; untagged: Totals | null; tagged_share: number | null;
  accounts: AccountRow[] | null; lines: Line[] | null; line_count: number | null;
};

const UNTAGGED = 'untagged';
const yearStart = () => `${today().slice(0, 4)}-01-01`;

export default function CostCenterLedger() {
  return <AppShell><LedgerApp /></AppShell>;
}

function LedgerApp() {
  const [from, setFrom] = useState(yearStart());
  const [to, setTo] = useState(today());
  const [pick, setPick] = useState<string>('');
  const [view, setView] = useState<View | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    setLoading(true);
    try {
      setView(await rpc<View>('analytics', 'gl8000_subledger', {
        p_from: from, p_to: to,
        p_cost_center: pick && pick !== UNTAGGED ? pick : null,
        p_untagged: pick === UNTAGGED
      }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  }, [from, to, pick]);

  useEffect(() => { load(); }, [load]);

  const base = view?.base;
  const chosen = view?.centers.find((c) => c.id === pick);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Cost center ledger" line="Profit for each branch or department, and the entries behind it. Tag lines with a cost center when you post them." />

      <div className="card">
        <div className="form-grid">
          <label>From<input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
          <label>To<input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {loading && !view ? <SkeletonTable rows={5} columns={5} /> : view && (
        view.centers.length === 0 ? (
          <div className="card">
            <EmptyState icon="company" title="No cost centers yet" line="Add cost centers first, then tag journal lines, bills and expenses with them."
              action={{ label: 'Set up cost centers', onClick: () => { window.location.href = '/dashboard/accounting/cost-centers'; } }} />
          </div>
        ) : (
          <>
            {view.tagged_share !== null && (
              <p className="muted">{view.tagged_share}% of income and spending in this range is tagged to a cost center.</p>
            )}
            <div className="card table-wrap" aria-live="polite">
              <table>
                <thead><tr><th>Cost center</th><th className="num">Income</th><th className="num">Spending</th><th className="num">Profit</th><th className="num">Lines</th><th /></tr></thead>
                <tbody>
                  {view.centers.map((c) => (
                    <tr key={c.id} className={pick === c.id ? 'selected' : undefined}>
                      <td className="wrap">{c.code} {c.name}{!c.active && <span className="muted small"> (inactive)</span>}</td>
                      <td className="num">{money(c.revenue, base)}</td>
                      <td className="num">{money(c.expenses, base)}</td>
                      <td className="num">{money(c.net, base)}</td>
                      <td className="num">{c.lines}</td>
                      <td><button className="small" onClick={() => setPick(pick === c.id ? '' : c.id)}>{pick === c.id ? 'Hide' : 'Open'}</button></td>
                    </tr>
                  ))}
                  {view.untagged && view.untagged.lines > 0 && (
                    <tr>
                      <td className="wrap"><strong>Not tagged</strong></td>
                      <td className="num">{money(view.untagged.revenue, base)}</td>
                      <td className="num">{money(view.untagged.expenses, base)}</td>
                      <td className="num">{money(view.untagged.net, base)}</td>
                      <td className="num">{view.untagged.lines}</td>
                      <td><button className="small" onClick={() => setPick(pick === UNTAGGED ? '' : UNTAGGED)}>{pick === UNTAGGED ? 'Hide' : 'Open'}</button></td>
                    </tr>
                  )}
                </tbody>
              </table>
            </div>

            {pick && view.accounts && view.lines && (
              <Detail title={pick === UNTAGGED ? 'Income and spending with no cost center' : `${chosen?.code ?? ''} ${chosen?.name ?? ''}`}
                accounts={view.accounts} lines={view.lines} count={view.line_count ?? 0} base={base} />
            )}
          </>
        )
      )}
    </div>
  );
}

function Detail({ title, accounts, lines, count, base }: { title: string; accounts: AccountRow[]; lines: Line[]; count: number; base?: string }) {
  if (accounts.length === 0) {
    return <div className="card"><EmptyState icon="search" title="Nothing in this range" line="No lines were posted here between these dates." compact /></div>;
  }
  return (
    <>
      <div className="card table-wrap">
        <h2>{title}: by account</h2>
        <table>
          <thead><tr><th>Account</th><th className="num">Debit</th><th className="num">Credit</th><th className="num">Balance</th></tr></thead>
          <tbody>
            {accounts.map((a) => (
              <tr key={a.code}>
                <td className="wrap">{a.code} {a.name}</td>
                <td className="num">{money(a.debit, base)}</td>
                <td className="num">{money(a.credit, base)}</td>
                <td className="num">{money(a.net, base)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <div className="card table-wrap">
        <h2>Entries</h2>
        {count > lines.length && <p className="muted small">Showing the newest {lines.length} of {count} lines.</p>}
        <table>
          <thead><tr><th>Date</th><th>Entry</th><th>Description</th><th>Account</th><th className="num">Debit</th><th className="num">Credit</th></tr></thead>
          <tbody>
            {lines.map((l) => (
              <tr key={l.id}>
                <td>{formatDate(l.date)}</td>
                <td>#{l.number}</td>
                <td className="wrap">{l.memo}</td>
                <td className="wrap">{l.account}</td>
                <td className="num">{l.debit ? money(l.debit, base) : ''}</td>
                <td className="num">{l.credit ? money(l.credit, base) : ''}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </>
  );
}

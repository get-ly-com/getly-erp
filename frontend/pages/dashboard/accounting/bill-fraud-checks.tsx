import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import k from '@/styles/accounting.module.css';

// Bill fraud checks: warning signs on supplier bills (new supplier with a big bill, split bills, just under the
// approval limit, shared contact details...). Each point comes with a plain reason. Rules only; people decide.

interface Reason { rule: string; points: number; why: string }
interface FlaggedBill {
  bill_id: string; number: string | null; vendor: string; date: string; amount: number; paid: number;
  currency: string; status: string; score: number; reasons: Reason[];
  verdict: 'cleared' | 'escalated' | null; note: string | null; reviewed_at: string | null;
}
interface Report { days: number; approval_limit: number; min_score: number; bills: FlaggedBill[] }

const RULE_NAMES: Record<string, string> = {
  new_supplier_big_bill: 'New supplier, big bill',
  round_amount: 'Round amount',
  just_under_limit: 'Just under approval limit',
  split_bills: 'Possibly split bills',
  amount_spike: 'Much bigger than usual',
  weekend_entry: 'Entered at the weekend',
  shared_contact: 'Shares contact details'
};

type Filter = 'open' | 'cleared' | 'escalated' | 'all';

export default function BillFraudChecks() {
  return <AppShell><BillFraudChecksApp /></AppShell>;
}

function BillFraudChecksApp() {
  const [report, setReport] = useState<Report | null>(null);
  const [days, setDays] = useState(90);
  const [filter, setFilter] = useState<Filter>('open');
  const [open, setOpen] = useState<string | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      setReport(await rpc<Report>('analytics', 'ap_fraud_report', { p_days: days }));
      setError('');
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Could not load bill checks');
    } finally {
      setLoading(false);
    }
  }, [days]);

  useEffect(() => { load(); }, [load]);

  const bills = report?.bills ?? [];
  const shown = bills.filter((b) => filter === 'all' || (filter === 'open' ? !b.verdict : b.verdict === filter));
  const openCount = bills.filter((b) => !b.verdict).length;
  const high = bills.filter((b) => !b.verdict && b.score >= 60).length;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead
        title="Bill fraud checks"
        line="Supplier bills that show common warning signs. Each one says why it was flagged. Nothing is blocked: you decide."
      >
        <label>
          <span className="muted small">Look back</span>
          <select value={days} onChange={(e) => setDays(Number(e.target.value))}>
            <option value={30}>30 days</option>
            <option value={90}>90 days</option>
            <option value={180}>180 days</option>
            <option value={365}>1 year</option>
          </select>
        </label>
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {report && (
        <div className={k.statRow}>
          <div className={k.stat}>
            <span className="muted small">Waiting for a look</span>
            <span className={k.amount}>{openCount}</span>
            <span className="muted small">in the last {report.days} days</span>
          </div>
          <div className={k.stat}>
            <span className="muted small">High concern (60+)</span>
            <span className={k.amount}>{high}</span>
            <span className="muted small">check these first</span>
          </div>
          <div className={k.stat}>
            <span className="muted small">Approval limit used</span>
            <span className={k.amount}>{money(report.approval_limit)}</span>
            <span className="muted small">flags from score {report.min_score}</span>
          </div>
        </div>
      )}

      {report && <Settings report={report} onSaved={setReport} />}

      <div className={k.toolbar}>
        <label>
          <span className="muted small">Show</span>
          <select value={filter} onChange={(e) => setFilter(e.target.value as Filter)}>
            <option value="open">Waiting for a look</option>
            <option value="escalated">Escalated</option>
            <option value="cleared">Cleared</option>
            <option value="all">All flagged</option>
          </select>
        </label>
      </div>

      {loading && !report ? (
        <SkeletonTable rows={6} columns={6} />
      ) : shown.length === 0 ? (
        <div className="card">
          <EmptyState
            icon="accounting"
            tone={filter === 'open' ? 'done' : 'plain'}
            title={filter === 'open' ? 'No bills need a look' : 'Nothing here'}
            line="Bills are checked against seven simple rules every time you open this page."
          />
        </div>
      ) : (
        <div className="card">
          <table className="table">
            <thead>
              <tr><th>Concern</th><th>Supplier</th><th>Bill</th><th>Date</th><th className="num">Amount</th><th>Status</th><th /></tr>
            </thead>
            <tbody>
              {shown.map((b) => (
                <BillRow key={b.bill_id} bill={b} expanded={open === b.bill_id}
                  onToggle={() => setOpen(open === b.bill_id ? null : b.bill_id)} onChanged={setReport} />
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

function concern(score: number) {
  if (score >= 60) return 'High';
  if (score >= 40) return 'Medium';
  return 'Low';
}

function BillRow({ bill, expanded, onToggle, onChanged }: {
  bill: FlaggedBill; expanded: boolean; onToggle: () => void; onChanged: (r: Report) => void;
}) {
  const { busy, run } = useSubmit();
  const [note, setNote] = useState(bill.note ?? '');

  const decide = (verdict: 'cleared' | 'escalated' | 'reopen') => run(async () => {
    try {
      const r = await rpc<Report>('analytics', 'ap_fraud_review', { p_bill: bill.bill_id, p_verdict: verdict, p_note: note || null });
      onChanged(r);
      toast.success(verdict === 'cleared' ? 'Marked as fine' : verdict === 'escalated' ? 'Escalated for a closer look' : 'Back on the list');
    } catch (e) {
      toast.error(e instanceof Error ? e.message : 'Could not save');
    }
  });

  return (
    <>
      <tr>
        <td><strong>{concern(bill.score)}</strong> <span className="muted small">({bill.score})</span></td>
        <td>{bill.vendor}</td>
        <td>{bill.number || '-'}</td>
        <td>{formatDate(bill.date)}</td>
        <td className="num">{money(bill.amount)} <span className="muted small">{bill.currency}</span></td>
        <td>{bill.verdict === 'cleared' ? 'Cleared' : bill.verdict === 'escalated' ? 'Escalated' : 'Waiting'}</td>
        <td><button type="button" className="btn ghost small" onClick={onToggle}>{expanded ? 'Hide' : 'Why?'}</button></td>
      </tr>
      {expanded && (
        <tr>
          <td colSpan={7}>
            <ul className="stack">
              {bill.reasons.map((r) => (
                <li key={r.rule}>
                  <strong>{RULE_NAMES[r.rule] ?? r.rule}</strong> <span className="muted small">+{r.points}</span>
                  <div className="muted">{r.why}</div>
                </li>
              ))}
            </ul>
            <label>
              <span className="muted small">Note (optional)</span>
              <input value={note} maxLength={500} onChange={(e) => setNote(e.target.value)} placeholder="What you checked" />
            </label>
            <div className="row">
              {bill.verdict ? (
                <button type="button" className="btn" disabled={busy} onClick={() => decide('reopen')}>Put back on the list</button>
              ) : (
                <>
                  <button type="button" className="btn" disabled={busy} onClick={() => decide('cleared')}>It is fine</button>
                  <button type="button" className="btn primary" disabled={busy} onClick={() => decide('escalated')}>Escalate</button>
                </>
              )}
            </div>
          </td>
        </tr>
      )}
    </>
  );
}

function Settings({ report, onSaved }: { report: Report; onSaved: (r: Report) => void }) {
  const { busy, run } = useSubmit();
  const [limit, setLimit] = useState(String(report.approval_limit));
  const [minScore, setMinScore] = useState(String(report.min_score));

  const save = (e: FormEvent) => {
    e.preventDefault();
    const l = Number(limit);
    const m = Number(minScore);
    if (!(l > 0)) { toast.error('Approval limit must be more than zero'); return; }
    if (!Number.isInteger(m) || m < 1 || m > 99) { toast.error('Minimum score must be a whole number from 1 to 99'); return; }
    run(async () => {
      try {
        onSaved(await rpc<Report>('analytics', 'ap_fraud_settings_save', { p_limit: l, p_min_score: m }));
        toast.success('Settings saved');
      } catch (err) {
        toast.error(err instanceof Error ? err.message : 'Could not save settings');
      }
    });
  };

  return (
    <details className="card">
      <summary>Settings</summary>
      <form onSubmit={save} className="row">
        <label>
          <span className="muted small">Bills above this need a second sign-off</span>
          <input type="number" min={1} step="any" value={limit} onChange={(e) => setLimit(e.target.value)} />
        </label>
        <label>
          <span className="muted small">Only show bills scoring at least</span>
          <input type="number" min={1} max={99} value={minScore} onChange={(e) => setMinScore(e.target.value)} />
        </label>
        <button type="submit" className="btn primary" disabled={busy}>Save</button>
      </form>
    </details>
  );
}

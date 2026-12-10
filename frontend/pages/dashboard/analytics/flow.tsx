import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import { SortTh, useSort } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, Stat } from '@/components/PlanningKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Lead to cash flow (migration 1630): the company's own money flow across CRM, shop and accounting,
// stage by stage, and where it gets stuck. Fixed rules on the company's own rows; no AI.
// If the function is not there yet (migration not applied) or the user may not open it, the page shows a short note only.

type StuckItem = { id: string; label: string; link: string; days: number; amount: number | null; currency: string | null; due: string | null; why: 'overdue' | 'quote_expired' | 'longer_than_usual' };
type Stage = {
  stage: number; key: string; name: string;
  entered: number; moved: number; lost: number; open: number; unlinked: number;
  conversion: number | null; median_days: number | null; usual_days: number | null; stuck_after_days: number | null;
  stuck_count: number; stuck_in_period: number; stuck: StuckItem[]; amount: number | null;
  prev: { entered: number; moved: number; lost: number; conversion: number | null; median_days: number | null; amount: number | null };
};
type Flow = {
  days: number; from: string; to: string; prev_from: string; base: string; has_data: boolean;
  stages: Stage[];
  leak: { key: string; name: string; lost: number; stuck: number; entered: number; conversion: number | null } | null;
  notes: { key: string; count: number }[];
};

const PERIODS = [30, 90, 180, 365];

// How each stage is counted, in plain words
const HOW: Record<string, string> = {
  lead: 'Leads added in CRM. A lead moves on when it is converted to an opportunity. Disqualified leads count as lost.',
  opportunity: 'Opportunities (deals) created in CRM, including ones added without a lead. One moves on when its first quote is sent. A deal won with no quote also counts as moving on, at its close date. A deal in a lost stage with no quote counts as lost.',
  quote: 'Quotes sent from CRM, dated by their issue date. A quote moves on when the customer accepts it. Declined quotes count as lost.',
  order: 'Accepted quotes plus shop and point of sale orders. One moves on when its invoice is sent (an invoice still in draft does not count). An order paid at checkout without an invoice also moves on. Cancelled unpaid orders, and quotes whose invoice was voided, count as lost.',
  invoice: 'Invoices sent, part paid or paid, dated by the invoice date. Includes invoices raised directly, not from a quote or order. One moves on when it is paid in full.',
  paid: 'Invoices paid in full in the period, plus orders paid at checkout with no invoice. The amount is in your base currency for invoices and in the order currency for orders.'
};

const NOTE: Record<string, (n: number) => string> = {
  no_opportunity: (n) => `${n} lead${n === 1 ? ' was' : 's were'} marked converted without an opportunity, so the next step can't be followed. They count as moving on.`,
  won_without_quote: (n) => `${n} opportunit${n === 1 ? 'y was' : 'ies were'} won with no quote in ErpJoy, so they can't be linked to a quote. They count as moving on at the close date.`,
  paid_at_checkout: (n) => `${n} order${n === 1 ? ' was' : 's were'} paid at checkout with no invoice. They skip the invoice stage and go straight to paid.`,
  started_here: (n) => `${n} invoice${n === 1 ? ' was' : 's were'} raised directly, not from a quote or order, so they can't be linked back to a lead or opportunity.`,
  accepted_no_invoice: (n) => `${n} accepted quote${n === 1 ? ' has' : 's have'} no sent invoice yet. Make the invoice from the quote so the sale can be followed to payment.`
};

const WHY: Record<StuckItem['why'], string> = { overdue: 'Overdue', quote_expired: 'Quote expired', longer_than_usual: 'Longer than usual' };

const days = (n: number | null | undefined) => (n === null || n === undefined ? 'Not enough data' : `${Number(n).toLocaleString()} day${Number(n) === 1 ? '' : 's'}`);

export default function FlowPage() {
  return <AppShell><FlowView /></AppShell>;
}

function FlowView() {
  const account = useAccount();
  const [period, setPeriod] = useState(90);
  const [data, setData] = useState<Flow | null>(null);
  const [failed, setFailed] = useState('');
  const [busy, setBusy] = useState(false);
  const load = useCallback(async () => {
    setBusy(true);
    try { setData(await rpc<Flow>('analytics', 'lead_to_cash', { p_days: period })); setFailed(''); }
    catch (err: any) { setFailed(err?.message || 'Not available'); }
    finally { setBusy(false); }
  }, [period]);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Lead to cash</h1>
          <p className="muted">How your sales move from lead to money in the bank, where they slow down, and what is stuck right now.</p>
        </div>
        {!failed && (
          <div className="row">
          <span className="muted small" role="status" aria-live="polite">{busy && data ? 'Updating…' : data ? `Showing the last ${data.days.toLocaleString()} days` : ''}</span>
          <label className="small">Period{' '}
            <select value={period} onChange={(e) => setPeriod(Number(e.target.value))}>
              {PERIODS.map((p) => <option key={p} value={p}>Last {p} days</option>)}
            </select>
          </label>
          </div>
        )}
      </div>
      {failed && <ErrorNotice title="Lead to cash is not available for your account yet. Owners, admins and accountants can open it once it is switched on." message={failed} onRetry={load} />}
      {!data && !failed && <div role="status" aria-label="Loading lead to cash"><SkeletonStats count={3} /><SkeletonTable rows={6} columns={7} /></div>}
      {data && !failed && !data.has_data && (
        <EmptyState icon="conversion_path" title="Nothing to follow yet" line="This view reads your CRM leads, opportunities and quotes, shop orders and invoices."
          action={{ label: 'Add a lead', href: '/dashboard/crm/leads' }} />
      )}
      {data && !failed && data.has_data && <Report d={data} />}
    </div>
  );
}

function Change({ now, before, unit = '', upIsGood = true }: { now: number | null; before: number | null; unit?: string; upIsGood?: boolean }) {
  if (now === null || before === null) return <span className="muted small">no earlier figure</span>;
  const diff = Math.round((now - before) * 10) / 10;
  if (diff === 0) return <span className="muted small">same as before</span>;
  const good = diff > 0 === upIsGood;
  return <span className={`badge ${good ? 'done' : 'overdue'}`}>{diff > 0 ? '+' : ''}{diff.toLocaleString()}{unit} vs before</span>;
}

function Report({ d }: { d: Flow }) {
  const flow = d.stages.filter((s) => s.stage < 6);
  const paid = d.stages.find((s) => s.key === 'paid');
  const stuckTotal = flow.reduce((sum, s) => sum + s.stuck_count, 0);
  const max = Math.max(1, ...d.stages.map((s) => s.entered));
  const fmt = (v: number | null, cur: string | null) => (v === null ? '' : money(v, cur || d.base));

  return (
    <>
      <div className="stats">
        <Stat label="Biggest leak" value={d.leak ? d.leak.name : 'None found'} tone={d.leak ? 'warn' : 'good'}
          note={d.leak ? `${d.leak.lost.toLocaleString()} lost and ${d.leak.stuck.toLocaleString()} stuck of ${d.leak.entered.toLocaleString()} that came in` : 'Nothing lost or stuck from this period'} />
        <Stat label="Stuck right now" value={stuckTotal.toLocaleString()} tone={stuckTotal ? 'warn' : 'good'} note="Open longer than usual, overdue, or quote expired" />
        <Stat label="Paid in the period" value={paid ? money(paid.amount ?? 0, d.base) : '-'}
          note={paid ? <>{paid.entered} payment{paid.entered === 1 ? '' : 's'} · before: {money(paid.prev.amount ?? 0, d.base)}</> : undefined} />
      </div>

      <Card title="The flow, stage by stage" aside={<span className="muted small">{d.from} to {d.to}, compared with {d.prev_from} to {d.from}</span>}>
        <div className="table-wrap">
          <table className="table">
            <thead>
              <tr><th>Stage</th><th className="num">Came in</th><th className="num">Moved on</th><th className="num">Lost</th><th className="num">Still open</th><th>Median days in stage</th><th className="num">Stuck now</th></tr>
            </thead>
            <tbody>
              {d.stages.map((s) => (
                <tr key={s.key}>
                  <td>
                    <strong>{s.name}</strong>{d.leak?.key === s.key && <> <span className="badge overdue">Biggest leak</span></>}
                    <div aria-hidden="true" style={{ height: 4, marginTop: 4, width: `${Math.max((s.entered / max) * 100, 1)}%`, background: 'var(--accent)', opacity: 0.35, borderRadius: 2 }} />
                  </td>
                  <td className="num">{s.entered.toLocaleString()}<div className="muted small">before: {s.prev.entered.toLocaleString()}</div></td>
                  <td className="num">
                    {s.stage < 6 ? <>{s.moved} {s.conversion !== null && <span className="muted small">({s.conversion}%)</span>}<div><Change now={s.conversion} before={s.prev.conversion} unit=" pts" /></div></> : <span className="muted small">End of the flow</span>}
                  </td>
                  <td className="num">{s.stage < 6 ? s.lost : ''}</td>
                  <td className="num">{s.stage < 6 ? s.open : ''}</td>
                  <td>{s.stage < 6 ? <>{days(s.median_days)}<div><Change now={s.median_days} before={s.prev.median_days} unit=" days" upIsGood={false} /></div></> : ''}</td>
                  <td className="num">{s.stage < 6 ? s.stuck_count : ''}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <p className="muted small">Each stage counts what came into it in the period, including items that started there (for example an invoice raised directly), so a later stage can be bigger than the one before. "Moved on" counts how many of those reached the next stage by today, so recent items have had less time. The earlier period is the same number of days just before.</p>
      </Card>

      {flow.filter((s) => s.stuck_count > 0).map((s) => (
        <Card key={s.key} title={`Stuck in ${s.name.toLowerCase()}: ${s.stuck_count}`}
          aside={<span className="muted small">{s.key === 'invoice' ? 'Past the due date, or no due date and' : 'Open'} longer than {s.stuck_after_days} days{s.usual_days !== null ? ` (usual: ${days(s.usual_days)})` : ''}</span>}>
          <StuckTable items={s.stuck} fmt={fmt} />
          {s.stuck_count > s.stuck.length && <p className="muted small">Showing the {s.stuck.length} oldest of {s.stuck_count}.</p>}
        </Card>
      ))}

      {d.notes.length > 0 && (
        <Card title="What can't be linked between modules">
          <ul className="small">{d.notes.map((n) => <li key={n.key}>{NOTE[n.key]?.(n.count) ?? `${n.key}: ${n.count}`}</li>)}</ul>
        </Card>
      )}

      <Card title="How each number is counted">
        <ul className="small">
          {d.stages.map((s) => <li key={s.key}><strong>{s.name}.</strong> {HOW[s.key]}</li>)}
          <li><strong>Median days in stage.</strong> For items that came in during the period and moved on: the middle value of the days between coming in and moving on.</li>
          <li><strong>Stuck.</strong> Items still open today (from any period) that have waited longer than usual. Usual is the median days in that stage over the last 12 months; stuck means more than one and a half times that, and at least 7 days. With fewer than 3 past examples a fixed limit is used (lead 14 days, opportunity 30, quote 14, accepted quote or order 7, invoice 30). Sent invoices past their due date and quotes past their valid-until date are always stuck.</li>
          <li><strong>Biggest leak.</strong> The stage where the most items from this period were lost or are stuck; a tie goes to the lower conversion.</li>
        </ul>
        <p className="muted small">Only your own company&apos;s records are used. No AI. <Link href="/dashboard/analytics/ceo" className="no-print">CEO view</Link> · <Link href="/dashboard/crm/reports" className="no-print">CRM reports</Link></p>
      </Card>
    </>
  );
}

// What is stuck in one stage, sortable by name, reason, days waiting or amount (oldest first by default)
function StuckTable({ items, fmt }: { items: StuckItem[]; fmt: (v: number | null, cur: string | null) => string }) {
  const { sorted, sort, toggle } = useSort<StuckItem>(items, (item, k) => (k === 'why' ? WHY[item.why] : item[k as keyof StuckItem]));
  return (
    <div className="table-wrap">
      <table className="table">
        <thead>
          <tr>
            <SortTh sortKey="label" sort={sort} onSort={toggle}>Record</SortTh>
            <SortTh sortKey="why" sort={sort} onSort={toggle}>Why</SortTh>
            <SortTh sortKey="days" sort={sort} onSort={toggle}>Waiting</SortTh>
            <SortTh sortKey="amount" sort={sort} onSort={toggle} numeric>Amount</SortTh>
          </tr>
        </thead>
        <tbody>
          {sorted.map((item) => (
            <tr key={item.id}>
              <td><Link href={item.link}>{item.label}</Link></td>
              <td><span className="badge overdue">{WHY[item.why]}</span></td>
              <td className="muted small">{item.days.toLocaleString()} day{item.days === 1 ? '' : 's'} in this stage{item.due && item.why !== 'longer_than_usual' ? ` · ${item.why === 'overdue' ? 'due' : 'valid until'} ${item.due}` : ''}</td>
              <td className="num" style={{ whiteSpace: 'nowrap' }}>{item.amount !== null ? fmt(item.amount, item.currency) : ''}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

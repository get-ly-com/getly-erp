import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AgentProfiles from '@/components/AgentProfiles';
import AgentOrg from '@/components/AgentOrg';
import AgentLearning from '@/components/AgentLearning';
import AutoDoneAgents, { isAutoDone } from '@/components/AutoDoneAgents';
import { FilterPills, SortTh, useSort } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import CollectionsDrafts from '@/components/CollectionsDrafts';
import { celebrate } from '@/components/Celebrate';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import ProposalEvidence from '@/components/ProposalEvidence';
import { Card } from '@/components/PlanningKit';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { Centre, measure } from '@/lib/command';
import { rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import { money } from '@/lib/planning';
import { PortfolioData } from '@/lib/portfolio';
import { Market, Overview, cockpitWeeks, forecast } from '@/lib/treasury';
import useSubmit from '@/lib/useSubmit';
import BillMatch from '@/components/BillMatch';
import p from '@/styles/planning.module.css';
import b from '@/styles/brain.module.css';

// Agents prepare work; people decide. Each run writes a proposal. Nothing happens until an owner
// or admin approves it, unless the company turns on auto-run for collections or purchasing with a
// limit, or the company is in the auto pilot (planning.auto_act_tenants), where agents that add
// to-dos or make drafts act on their own and can be undone ("Done on its own"). Every step (run, approval, change, result) is kept in the audit trail below.

export default function AgentsPage() {
  return <AppShell><Agents /></AppShell>;
}

type AgentKey = 'collections' | 'purchasing' | 'banking' | 'triage' | 'bills' | 'expenses' | 'payroll' | 'credit' | 'stock' | 'chase' | 'renewals' | 'quotes' | 'season' | 'ship' | 'winback' | 'margin' | 'billcheck' | 'prepay' | 'markdown' | 'payready' | 'cashwatch' | 'close' | 'cash' | RegistryKey;
// Agents added through planning.agent_registry: each item carries title, why, task and link; approving adds tasks to your to-do list.
const REGISTRY = ['mfglate', 'projburn', 'fieldgaps', 'bookings', 'mktdeliver', 'subsrisk', 'socialreply', 'shopship', 'payband', 'training', 'contractors', 'docchase', 'grcdue', 'einvfail', 'accessrisk', 'devices'] as const;
type RegistryKey = typeof REGISTRY[number];
const isRegistry = (a: string): a is RegistryKey => (REGISTRY as readonly string[]).includes(a);
type Setting = { agent: AgentKey; enabled: boolean; auto_run: boolean; spend_limit: number | null; last_run: string | null };
// items and summary come only with pending proposals; decided ones carry item_count instead (4696).
type Proposal = {
  id: string; agent: AgentKey; title: string; summary: string; items: any[]; item_count?: number; total: number; currency: string | null;
  status: 'pending' | 'approved' | 'rejected' | 'done' | 'failed' | 'expired'; created_at: string; executed_at: string | null; created_by_email: string | null;
  decided_by_email: string | null; decided_at: string | null; decision_note: string | null; skipped: string[]; auto: boolean; result: any;
};
type Data = {
  role: string; base: string; email_connected: boolean; is_demo: boolean; settings: Setting[]; proposals: Proposal[];
  audit: { id: string; proposal_id: string | null; agent: AgentKey; at: string; actor_email: string | null; action: string; detail: any }[];
};
type Policy = {
  agent: AgentKey; mode: 'off' | 'suggest' | 'auto'; auto_approve_below: number | null; daily_action_cap: number | null;
  daily_spend_cap: number | null; paused: boolean; updated_at: string; updated_by_email: string | null;
};
type Block = { id: string; agent: AgentKey; proposal_id: string | null; rule: string; message: string; detail: any; at: string };
type Limits = { policies: Policy[]; blocks: Block[] };
const MODE_TEXT: Record<Policy['mode'], string> = { off: 'Off', suggest: 'Suggest only', auto: 'Auto below an amount' };

const AGENTS: Record<AgentKey, { name: string; icon: string; line: string; auto: boolean; limitLabel?: string }> = {
  collections: { name: 'Collections', icon: 'invoice', line: 'Drafts a reminder for each overdue invoice, in your follow-up wording, with the right step for how late it is.', auto: true, limitLabel: 'Most reminders per run' },
  purchasing: { name: 'Purchasing', icon: 'inventory', line: 'Turns items at their reorder point into draft purchase orders, one per supplier, at the last price paid.', auto: true, limitLabel: 'Most to spend per run' },
  banking: { name: 'Bank matching', icon: 'finance', line: 'Matches bank lines to the one ledger entry with the same amount on the same account within 7 days. Anything with more than one possible match is left for you.', auto: true, limitLabel: 'Most lines to match per run' },
  triage: { name: 'Ticket triage', icon: 'chat', line: 'Sets priority, type and team on new support tickets and says why. Team comes from where past tickets like it went.', auto: true, limitLabel: 'Most tickets per run' },
  bills: { name: 'Supplier bills', icon: 'invoice', line: 'Turns documents the bill inbox has read into draft bills when the supplier is matched, there is no duplicate and no tax to choose. The expense account is the one you used last time for that supplier.', auto: true, limitLabel: 'Most to put on draft bills per run' },
  expenses: { name: 'Expense claims', icon: 'money', line: 'Checks submitted claims against your spend policies, receipts, duplicates and the usual amount for each category. Only claims that pass every check are proposed; you approve them as yourself.', auto: false },
  payroll: { name: 'Payroll check', icon: 'hr', line: 'Compares each draft pay run with the last approved one: big pay swings, people missing or paid twice, leavers, first-time pay and missing bank accounts. Approving approves only runs where nothing was found.', auto: false },
  credit: { name: 'Customer credit', icon: 'finance', line: 'Checks each open sales order against what the customer already owes and their credit limit, and any invoices over 30 days late. With no limit set it learns one from what they have paid. Approving invoices only the orders that passed.', auto: false },
  stock: { name: 'Stock balancing', icon: 'inventory', line: 'Finds locations with under a week of stock for how fast they sell each item and tops them up to two weeks from the location with the most spare. The main location never drops below the reorder level.', auto: true, limitLabel: 'Most item moves per run' },
  chase: { name: 'Late deliveries', icon: 'inventory', line: 'Finds approved orders past their expected date and not fully received, and orders due soon from suppliers who are usually late. Drafts a chase email for each; you send it from your own mail.', auto: false },
  renewals: { name: 'Contract renewals', icon: 'docs', line: 'Before a contract renews or ends, weighs how the supplier delivers, what you actually spend, and how the customer pays, then recommends renew, renegotiate or end. Drafts the email; you send it from your own mail.', auto: false },
  season: { name: 'Seasonal buying', icon: 'inventory', line: 'Reads the busy months in your sales history and, where stock and open orders won’t last until a new order would arrive plus a month, proposes buying the gap now, rounded to pack size and minimum order. Approving makes purchase requests.', auto: false },
  ship: { name: 'Late shipments', icon: 'inventory', line: 'Learns how long you usually take to ship, then flags orders waiting longer, says what is holding each up (a stage, or stock with the purchase order bringing it) and drafts a heads-up so the customer hears it from you first.', auto: false },
  winback: { name: 'Quiet customers', icon: 'contact', line: 'Learns each customer’s own time between orders and flags the ones well past it, with no open order and nobody in touch for 14 days. Shows what they spent this year and their usual items, and drafts a check-in you send from your own mail.', auto: false },
  margin: { name: 'Margin leaks', icon: 'money', line: 'Checks the last 90 days of sales for items sold below cost, customers paying more than 5% under the price you agreed, and prices your costs or price-book floors have overtaken. Raises stale prices and adds a task to fix each customer’s pricing.', auto: false },
  billcheck: { name: 'Bill check', icon: 'warn', line: 'Before you pay, checks unpaid supplier bills for duplicates (same reference or amount), a recent change of bank details, amounts far above normal, brand-new suppliers with no order, and unusually fast due dates. Approving holds them until someone releases them in Bill approvals.', auto: false },
  prepay: { name: 'Payments at risk', icon: 'clock', line: 'Before invoices fall due, spots the ones likely to be paid late: customers already behind, who usually pay late, are paying slower lately, or got a much bigger invoice than usual. Drafts a friendly reminder you send before the due date.', auto: false },
  markdown: { name: 'Slow stock', icon: 'inventory', line: 'Finds items with over six months of stock for how fast they really sell and proposes a markdown sized to how slow they are, never below cost plus 10% or your price-book floor. Shows the cash tied up. Approving lowers the prices.', auto: false },
  payready: { name: 'Payroll readiness', icon: 'hr', line: 'Before the next pay run, finds people who won’t or can’t be paid, hours clocked on leave days, missing check-outs, long days, overtime over 48 hours a week with its cost, undecided leave and days too many people are off. Approving approves the clean hours.', auto: false },
  cashwatch: { name: 'Cash shortfall', icon: 'bank', line: 'Reads the 13-week cash forecast and, before cash goes below zero, says when and why, which overdue invoices the forecast is counting on, which bills can wait until after without losing a discount, and what is still left to fund. Approving chases the invoices and records the delays.', auto: false },
  quotes: { name: 'Cold quotes', icon: 'invoice', line: 'Learns how long your customers usually take to accept a quote, then flags sent quotes waiting longer than that or about to expire with nobody in touch for 3 days, and drafts never sent. Drafts the follow-up; you send it from your own mail.', auto: false },
  close: { name: 'Month-end close', icon: 'accounting', line: 'Lists bank lines that aren’t matched, drafts that aren’t posted and expense claims that aren’t paid.', auto: false },
  mfglate: { name: 'Production at risk', icon: 'inventory', line: 'Flags production orders that are late, due in the next 3 days, or short of components in stock. Approving puts a task for each on your to-do list.', auto: false },
  projburn: { name: 'Project budgets', icon: 'docs', line: 'Flags projects using hours faster than their tasks get done (80% of budget or more) and approved billable time left uninvoiced for over 14 days. Approving puts a task for each on your to-do list.', auto: false },
  fieldgaps: { name: 'Slipping jobs', icon: 'clock', line: 'Flags service jobs past their resolve-by time, jobs with no technician after a day or close to the visit, and booked visits where nobody arrived. Approving puts a same-day task for each on your to-do list.', auto: false },
  bookings: { name: 'Booking follow-up', icon: 'clock', line: 'Flags bookings in the next 48 hours with no reminder sent, and past bookings never marked attended or no-show. Approving puts a same-day task for each on your to-do list.', auto: false },
  mktdeliver: { name: 'Campaign delivery', icon: 'chat', line: 'Flags campaigns stuck in sending or scheduled past their time, and campaigns where over 5% of recent messages failed or bounced. Approving puts a task for each on your to-do list.', auto: false },
  subsrisk: { name: 'Subscriptions at risk', icon: 'money', line: 'Flags subscriptions with a failed payment, set to cancel in the next 14 days, or trials ending in 3 days, with the monthly revenue at risk. Approving puts a task for each on your to-do list.', auto: false },
  socialreply: { name: 'Unanswered messages', icon: 'chat', line: 'Flags comments, mentions, messages and reviews open for over a day with no reply, or where the reply failed to send. Approving puts a task for each on your to-do list.', auto: false },
  shopship: { name: 'Orders waiting to ship', icon: 'inventory', line: 'Flags online orders paid over 2 days ago and not packed, or packed over a day ago and not shipped. Approving puts a task for each on your to-do list.', auto: false },
  payband: { name: 'Pay outside band', icon: 'hr', line: 'Flags people whose current pay is outside the band for their grade, and pay review cycles past their due date. Approving puts a task for each on your to-do list.', auto: false },
  training: { name: 'Training gaps', icon: 'hr', line: 'Flags training past its due date, and certificates expiring in 30 days with no renewal assigned. Approving puts a task for each on your to-do list.', auto: false },
  contractors: { name: 'Contractor end dates', icon: 'hr', line: 'Flags contractor engagements ending in 30 days or already past their end date, and timesheets waiting over 3 days for a decision. Approving puts a task for each on your to-do list.', auto: false },
  docchase: { name: 'Unsigned documents', icon: 'docs', line: 'Flags signature requests unsigned after 5 days or about to expire, and document requests past their due date. Approving puts a task for each on your to-do list.', auto: false },
  grcdue: { name: 'Overdue governance', icon: 'warn', line: 'Flags open risks with no owner or past review, controls that failed or are overdue a test, and audit findings past due. Approving puts a task for each on your to-do list.', auto: false },
  einvfail: { name: 'Rejected e-invoices', icon: 'invoice', line: 'Flags e-invoices the tax portal rejected or that failed to submit, and signing certificates expiring in 30 days. Approving puts a task for each on your to-do list.', auto: false },
  accessrisk: { name: 'Access risks', icon: 'warn', line: 'Flags people who have left but can still sign in, expired roles still assigned, and access requests waiting over 2 days. Approving puts a task for each on your to-do list.', auto: false },
  devices: { name: 'Device problems', icon: 'clock', line: 'Flags devices silent past their offline limit, and alerts open over an hour that nobody has picked up. Approving puts a task for each on your to-do list.', auto: false },
  cash: { name: 'Spare cash', icon: 'money', line: 'Proposes putting cash the 13-week forecast never needs to work, using the command centre’s own numbers. You place any order yourself.', auto: false }
};

const STATUS_PILL: Record<Proposal['status'], string> = { pending: 'pending', approved: 'approved', done: 'paid', rejected: 'rejected', failed: 'failed', expired: 'expired' };
const STATUS_TEXT: Record<Proposal['status'], string> = { pending: 'Waiting for you', approved: 'Approved', done: 'Done', rejected: 'Turned down', failed: 'Didn’t work', expired: 'Replaced' };
const ACTION_TEXT: Record<string, string> = {
  proposed: 'Prepared a proposal', ran: 'Ran and found nothing', approved: 'Approved', rejected: 'Turned down', done: 'Carried out',
  failed: 'Couldn’t carry it out', replaced: 'Replaced by a newer run', settings: 'Settings changed', limits: 'Limits changed', profile: 'Owner or profile changed', 'supplier chosen': 'Chose a supplier'
};
const when = (v: string) => new Date(v).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' });

function Agents() {
  const account = useAccount();
  const manager = account?.role === 'owner' || account?.role === 'admin';
  const canRun = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [openPast, setOpenPast] = useState<Proposal | null>(null);
  const [pastFilter, setPastFilter] = useState<'all' | Proposal['status']>('all');
  const [vendors, setVendors] = useState<{ id: string; name: string }[]>([]);
  const [limits, setLimits] = useState<Limits | null>(null);
  const [names, setNames] = useState<Record<string, string>>({});
  const [autoAct, setAutoAct] = useState(false);
  const busy = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('planning', 'agents_overview')); setError(''); }
    catch (err: any) { setError(err.message); }
    // Limits are extra: if they can't be read the agents still work as before
    rpc<Limits>('brain', 'agent_policies_list').then(setLimits).catch(() => setLimits({ policies: [], blocks: [] }));
  }, []);
  useEffect(() => {
    if (!account?.tenantId) return;
    load();
    // Names for agents the page has no card for (planning.agent_registry is readable by everyone signed in)
    getSupabase().schema('planning').from('agent_registry').select('key, name')
      .then(({ data: rows }) => setNames(Object.fromEntries((rows || []).map((r: any) => [r.key, r.name]))));
    // Companies in the auto pilot, where agents that add to-dos or make drafts act on their own
    getSupabase().schema('planning').from('auto_act_tenants').select('tenant_id').eq('tenant_id', account.tenantId).maybeSingle()
      .then(({ data: row }) => setAutoAct(!!row));
    rpc<any[]>('accounting', 'vendor_list').then((list) => setVendors((list || []).filter((v) => v.is_active !== false))).catch(() => setVendors([]));
  }, [account?.tenantId, load]);

  const runCash = async () => {
    const [centre, overview, portfolio, cockpit] = await Promise.all([
      rpc<Centre>('treasury', 'command_centre'),
      rpc<Overview>('treasury', 'overview'),
      rpc<PortfolioData>('treasury', 'portfolio').catch(() => null),
      rpc<any>('treasury', 'cash_cockpit').catch(() => null)
    ]);
    const market: Market | null = await fetch(`/api/finance/market?base=${centre.base}`).then((r) => r.json()).catch(() => null);
    const sofr = market?.sofr?.rate ?? null;
    const tbill = market?.curve?.points.find((x) => x.tenor === '3M')?.yld ?? null;
    const weeks = cockpitWeeks(cockpit) ?? forecast(overview, sofr, true);
    const m = measure({ centre, overview, weeks, portfolio, tbill, sofr });
    if (m.idle <= 100) return { found: 0, message: 'The 13-week forecast needs all the cash above your minimum, so there is nothing spare to move.' };
    if (tbill === null) throw new Error('Today’s T-bill rate couldn’t be read, so the proposal would have no rate. Try again in a minute.');
    await rpc('planning', 'propose_cash', { p_idle: Math.floor(m.idle), p_rate: tbill, p_detail: { lowest: m.low, minimum: Number(overview.min_cash), cash: m.cash } });
    return { found: 1 };
  };

  const run = (agent: AgentKey) => busy.run(async () => {
    try {
      const result: any = agent === 'cash' ? await runCash() : await rpc('planning', 'run_agent', { p_agent: agent });
      if (result.found) toast.success(`${AGENTS[agent].name} agent has a proposal for you`, { detail: 'Check it below before anything happens.' });
      else toast.info(result.message ? 'The agent didn’t run' : 'Nothing to do', { detail: result.message || 'The agent found nothing that needs you right now.' });
      await load();
    } catch (err: any) { toast.error('The agent didn’t run', { detail: err.message }); }
  });

  if (error) return <div className="stack"><div className="card"><ErrorNotice title="Agents didn’t load" message={error} onRetry={load} /></div></div>;

  const pending = (data?.proposals || []).filter((x) => x.status === 'pending');
  const autoDone = (data?.proposals || []).filter(isAutoDone);
  const past = (data?.proposals || []).filter((x) => x.status !== 'pending' && !isAutoDone(x));
  const nameOf = (key: string) => AGENTS[key as AgentKey]?.name || names[key] || key;
  const pastShown = past.filter((x) => pastFilter === 'all' || x.status === pastFilter);
  const pastStatuses = Array.from(new Set(past.map((x) => x.status)));
  const base = data?.base || 'USD';

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <nav aria-label="Breadcrumb" className="muted small"><Link href="/dashboard/brain">Brain</Link></nav>
          <h1>Agents</h1>
          <p className="muted">{autoAct
            ? 'They prepare the routine work. Agents that add to-dos or make drafts act on their own, and you can undo what they did. Anything that sends, pays, orders or posts waits for your approval.'
            : 'They prepare the routine work. You approve it. Nothing is sent, ordered or moved until you do.'}</p>
        </div>
      </div>

      {data && !manager && <div className="notice">Only owners and admins can approve. You can run the agents and read every proposal.</div>}
      <p className="sr-only" role="status" aria-live="polite">{busy.busy ? 'Running the agent' : data ? `${pending.length} ${pending.length === 1 ? 'proposal' : 'proposals'} waiting for approval` : ''}</p>
      {data?.is_demo && <div className="muted small">In the demo nothing is emailed: approving reminders logs the follow-ups so you can see what would happen.</div>}

      <div className={p.agents}>
        {(Object.keys(AGENTS) as AgentKey[]).map((key) => {
          const a = AGENTS[key];
          const s = data?.settings.find((x) => x.agent === key);
          const pol = limits?.policies.find((x) => x.agent === key);
          const stopped = !!pol && (pol.paused || pol.mode === 'off');
          return (
            <section key={key} className={`card ${p.agent}`}>
              <h3><Icon name={a.icon} size={16} />{a.name}</h3>
              <div className="muted small">{a.line}</div>
              {!data ? <Skeleton width="60%" height={12} /> : (
                <>
                  <div className="small">
                    {s?.last_run ? `Last ran ${when(s.last_run)}` : 'Not run yet'}
                    {s?.auto_run && <> · <span className="badge active">Runs on its own each morning</span></>}
                    {s && !s.enabled && <> · <span className="badge inactive">Switched off</span></>}
                    {pol?.paused && <> · <span className="badge inactive">Paused</span></>}
                  </div>
                  {pol && <div className="muted small">Limits: {limitLine(pol, base)}</div>}
                  <div className={p.agentFoot}>
                    {canRun && <button className="small" disabled={busy.busy || (s && !s.enabled) || stopped} onClick={() => run(key)}>Run now</button>}
                    {manager && s && <AgentSettings setting={s} info={a} base={base} onSaved={load} />}
                    {manager && limits && <AgentLimits key={pol?.updated_at || 'new'} agent={key} policy={pol} base={base} onSaved={load} />}
                  </div>
                </>
              )}
            </section>
          );
        })}
      </div>

      {data && <Performance data={data} />}
      {data && <AgentProfiles family="brain" />}
      {data && <AgentOrg />}
      {data && <AgentLearning />}

      <Card title="Waiting for approval" aside={pending.length ? `${pending.length} ${pending.length === 1 ? 'proposal' : 'proposals'}` : undefined}>
        {!data && <Skeleton height={80} />}
        {data && pending.length === 0 && <EmptyState compact tone="done" icon="inbox" title="Nothing waiting" line="Every proposal has been decided. Run an agent when you want a fresh look." />}
        <div className="stack">
          {pending.map((x, i) => <ProposalView key={x.id} first={i === 0} proposal={x} base={base} manager={manager} vendors={vendors} emailConnected={data!.email_connected} isDemo={data!.is_demo} onChanged={load} />)}
        </div>
      </Card>

      {data && (autoAct || autoDone.length > 0) && (
        <AutoDoneAgents items={autoDone} manager={manager} onChanged={load}
          agentName={(key) => names[key] || AGENTS[key as AgentKey]?.name || key} />
      )}

      {past.length > 0 && (
        <Card title="Decided" aside="Last 90 days">
          {pastStatuses.length > 1 && <FilterPills<"all" | Proposal["status"]> label="Show decided proposals" value={pastFilter} onChange={setPastFilter} options={[{ id: 'all' as const, label: 'All', count: past.length },
            ...pastStatuses.map((st) => ({ id: st, label: STATUS_TEXT[st], count: past.filter((x) => x.status === st).length }))]} />}
          {pastShown.length === 0 && <EmptyState compact icon="inbox" title="None with this result" line="No decided proposals in the last 90 days match this filter." action={{ label: 'Show all', onClick: () => setPastFilter('all') }} />}
          <div className="table-wrap">
            <table>
              <thead><tr><th>Proposal</th><th className={b.hideSm}>Agent</th><th>Result</th><th className={b.hideSm}>Decided</th></tr></thead>
              <tbody>
                {pastShown.map((x) => (
                  <tr key={x.id} tabIndex={0} style={{ cursor: 'pointer' }} aria-label={`Open ${x.title}`}
                    onClick={() => setOpenPast(x)} onKeyDown={(e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setOpenPast(x); } }}>
                    <td className="wrap">{x.title}{x.auto && <span className="chip">Auto-run</span>}</td>
                    <td className={b.hideSm}>{nameOf(x.agent)}</td>
                    <td className="wrap"><span className={`badge ${STATUS_PILL[x.status]}`}>{STATUS_TEXT[x.status]}</span> <span className="muted small">{x.result?.message || x.result?.error || x.decision_note || ''}</span></td>
                    <td className={`muted small ${b.hideSm}`}>{x.decided_at ? `${when(x.decided_at)}${x.decided_by_email ? ` by ${x.decided_by_email}` : ''}` : when(x.created_at)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <Drawer open={!!openPast} title={openPast?.title} subtitle={openPast ? nameOf(openPast.agent) : ''} onClose={() => setOpenPast(null)}
            footer={<Link className="button primary" href="/dashboard/brain/autopilot">See autopilot and track record</Link>}>
            {openPast && (
              <dl className="stack">
                <div><dt className="muted small">Result</dt><dd><span className={`badge ${STATUS_PILL[openPast.status]}`}>{STATUS_TEXT[openPast.status]}</span>{openPast.auto && <span className="chip">Auto-run</span>}</dd></div>
                {(openPast.result?.message || openPast.result?.error) && <div><dt className="muted small">What happened</dt><dd>{openPast.result?.message || openPast.result?.error}</dd></div>}
                {openPast.decision_note && <div><dt className="muted small">Reason</dt><dd>{openPast.decision_note}</dd></div>}
                <div><dt className="muted small">Proposed</dt><dd>{when(openPast.created_at)}</dd></div>
                {openPast.decided_at && <div><dt className="muted small">Decided</dt><dd>{when(openPast.decided_at)}{openPast.decided_by_email ? ` by ${openPast.decided_by_email}` : ''}</dd></div>}
              </dl>
            )}
            {openPast && <ProposalEvidence key={openPast.id} proposalId={openPast.id} />}
          </Drawer>
        </Card>
      )}

      {limits && limits.blocks.length > 0 && (
        <Card title="Held back by a limit" aside="Last 50">
          <ul className={p.timeline}>
            {limits.blocks.map((b) => (
              <li key={b.id}>
                <span className="muted small">{when(b.at)}</span>
                <span><b>{AGENTS[b.agent]?.name || b.agent}</b>: {b.message}{blockDetail(b, base)}</span>
              </li>
            ))}
          </ul>
        </Card>
      )}

      <Card title="Audit trail" aside="Every run, decision and change">
        {!data ? <Skeleton height={60} /> : data.audit.length === 0 ? <EmptyState compact icon="clock" title="Nothing yet" line="Every run, decision and change to an agent is listed here." /> : (
          <ul className={p.timeline}>
            {data.audit.map((e) => (
              <li key={e.id}>
                <span className="muted small">{when(e.at)}</span>
                <span>
                  <b>{AGENTS[e.agent]?.name || e.agent}</b>: {ACTION_TEXT[e.action] || e.action}
                  {e.actor_email ? <span className="muted"> by {e.actor_email}</span> : <span className="muted"> by the agent</span>}
                  {e.detail?.note && <span className="muted">: “{e.detail.note}”</span>}
                  {e.detail?.message && <span className="muted">: {e.detail.message}</span>}
                  {e.detail?.error && <span className="muted">: {e.detail.error}</span>}
                  {e.detail?.supplier && <span className="muted">: {e.detail.supplier} for {e.detail.item}</span>}
                </span>
              </li>
            ))}
          </ul>
        )}
      </Card>
    </div>
  );
}

type Alert = { key: string; tone: 'warn' | 'danger' | 'info'; title: string; agent: string; at: string | null };

function Performance({ data }: { data: Data }) {
  const rows = (Object.keys(AGENTS) as AgentKey[]).map((key) => {
    const s = data.settings.find((x) => x.agent === key);
    const mine = data.proposals.filter((x) => x.agent === key);
    const runs = data.audit.filter((e) => e.agent === key && (e.action === 'proposed' || e.action === 'ran')).length;
    const decided = mine.filter((x) => ['approved', 'done', 'failed', 'rejected'].includes(x.status));
    const yes = decided.filter((x) => x.status !== 'rejected').length;
    const last = mine.filter((x) => x.decided_at).sort((a, b) => b.decided_at!.localeCompare(a.decided_at!))[0];
    return { key, s, runs, pending: mine.filter((x) => x.status === 'pending').length, rate: decided.length ? Math.round((yes / decided.length) * 100) : null, last };
  });
  const perf = useSort(rows, (r, key) => (key === 'agent' ? AGENTS[r.key].name : key === 'last' ? r.s?.last_run || null : key === 'runs' ? r.runs : key === 'pending' ? r.pending : r.rate));

  const alerts: Alert[] = [];
  for (const r of rows) {
    const name = AGENTS[r.key].name;
    if (r.s && !r.s.enabled) alerts.push({ key: `${r.key}-off`, tone: 'info', title: `${name} agent is switched off`, agent: name, at: null });
    else if (!r.s?.last_run) alerts.push({ key: `${r.key}-never`, tone: 'info', title: `${name} agent hasn’t run yet`, agent: name, at: null });
    if (r.pending) alerts.push({ key: `${r.key}-pending`, tone: 'warn', title: `${name}: ${r.pending} ${r.pending === 1 ? 'proposal' : 'proposals'} waiting for approval`, agent: name, at: r.s?.last_run || null });
    if (r.rate !== null && r.rate < 50) alerts.push({ key: `${r.key}-rate`, tone: 'warn', title: `${name}: only ${r.rate}% of proposals approved`, agent: name, at: null });
  }
  for (const x of data.proposals.filter((p) => p.status === 'failed').slice(0, 3)) {
    alerts.push({ key: x.id, tone: 'danger', title: `${AGENTS[x.agent]?.name || x.agent}: ${x.title} couldn’t be carried out`, agent: AGENTS[x.agent]?.name || x.agent, at: x.decided_at });
  }

  return (
    <>
      <Card title="Performance" aside="From the proposals and audit trail on this page">
        <div className="table-wrap">
          <table>
            <thead><tr><SortTh sortKey="agent" sort={perf.sort} onSort={perf.toggle}>Agent</SortTh><SortTh sortKey="last" sort={perf.sort} onSort={perf.toggle}>Last run</SortTh><SortTh sortKey="runs" sort={perf.sort} onSort={perf.toggle} numeric>Runs</SortTh><SortTh sortKey="pending" sort={perf.sort} onSort={perf.toggle} numeric>Waiting</SortTh><SortTh sortKey="rate" sort={perf.sort} onSort={perf.toggle} numeric>Approval rate</SortTh><th>Last decision</th></tr></thead>
            <tbody>
              {perf.sorted.map((r) => (
                <tr key={r.key}>
                  <td><strong>{AGENTS[r.key].name}</strong></td>
                  <td className="muted small">{r.s?.last_run ? when(r.s.last_run) : 'Not run yet'}</td>
                  <td className="num">{r.runs.toLocaleString()}</td>
                  <td className="num">{r.pending.toLocaleString()}</td>
                  <td className="num">{r.rate === null ? '—' : `${r.rate}%`}</td>
                  <td>{r.last ? <span className={`badge ${STATUS_PILL[r.last.status]}`}>{STATUS_TEXT[r.last.status]}</span> : <span className="muted small">None yet</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </Card>

      <Card title="Recent alerts" aside={alerts.length ? `${alerts.length}` : undefined}>
        {alerts.length === 0 ? <EmptyState compact tone="done" icon="inbox" title="All clear" line="Every agent is on, running and keeping up." /> : (
          <div className="stack" style={{ gap: 8 }}>
            {alerts.map((a) => (
              <div key={a.key} className={a.tone === 'info' ? 'notice' : 'error'} style={a.tone === 'warn' ? { background: 'var(--warn-soft)', color: 'var(--text)' } : undefined}>
                <strong>{a.title}</strong>
                <div className="muted small">Agent: {a.agent}{a.at ? ` · ${when(a.at)}` : ''}</div>
              </div>
            ))}
          </div>
        )}
      </Card>
    </>
  );
}

function limitLine(pol: Policy, base: string) {
  const parts = [pol.mode === 'auto' && pol.auto_approve_below !== null ? `approves on its own below ${money(pol.auto_approve_below, base)}` : MODE_TEXT[pol.mode].toLowerCase()];
  if (pol.mode === 'auto' && pol.daily_action_cap !== null) parts.push(`up to ${pol.daily_action_cap} items a day`);
  if (pol.mode === 'auto' && pol.daily_spend_cap !== null) parts.push(`up to ${money(pol.daily_spend_cap, base)} a day`);
  return parts.join(', ');
}

function blockDetail(b: Block, base: string) {
  const d = b.detail || {};
  if (b.rule === 'over_amount') return <span className="muted"> ({money(Number(d.total || 0), base)}, limit {money(Number(d.limit || 0), base)})</span>;
  if (b.rule === 'action_cap') return <span className="muted"> ({d.today} done today, {d.this_run} more, limit {d.limit})</span>;
  if (b.rule === 'spend_cap') return <span className="muted"> ({money(Number(d.today || 0), base)} today plus {money(Number(d.this_run || 0), base)}, limit {money(Number(d.limit || 0), base)})</span>;
  return null;
}

const numberOrNull = (v: string) => (v.trim() === '' ? null : Number(v));

function AgentLimits({ agent, policy, base, onSaved }: { agent: AgentKey; policy?: Policy; base: string; onSaved: () => void }) {
  const canAuto = AGENTS[agent].auto;
  const [open, setOpen] = useState(false);
  const [mode, setMode] = useState<Policy['mode']>(policy?.mode || 'suggest');
  const [below, setBelow] = useState(policy?.auto_approve_below == null ? '' : String(policy.auto_approve_below));
  const [actions, setActions] = useState(policy?.daily_action_cap == null ? '' : String(policy.daily_action_cap));
  const [spend, setSpend] = useState(policy?.daily_spend_cap == null ? '' : String(policy.daily_spend_cap));
  const [paused, setPaused] = useState(policy?.paused || false);
  const saving = useSubmit();
  if (!open) return <button className="small ghost" onClick={() => setOpen(true)}>Limits</button>;

  const save = () => saving.run(async () => {
    const nums = [below, actions, spend].map(numberOrNull);
    if (nums.some((n) => n !== null && (!Number.isFinite(n) || n < 0))) {
      toast.error('Not saved', { detail: 'Use plain numbers of zero or more.' });
      return;
    }
    const auto = mode === 'auto';
    try {
      await rpc('brain', 'save_agent_policy', {
        p_agent: agent, p_mode: mode, p_auto_approve_below: auto ? nums[0] : null,
        p_daily_action_cap: auto && nums[1] !== null ? Math.floor(nums[1]) : null, p_daily_spend_cap: auto ? nums[2] : null, p_paused: paused
      });
      toast.success('Limits saved', { detail: paused ? 'The agent is paused until you resume it.' : auto ? 'Anything over a limit waits for a person.' : undefined });
      setOpen(false); onSaved();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  return (
    <div className="stack" style={{ width: '100%', gap: 8 }}>
      <label className="small">How much it may do on its own
        <select value={mode} onChange={(e) => setMode(e.target.value as Policy['mode'])}>
          <option value="off">Off: never runs</option>
          <option value="suggest">Suggest only: a person approves everything</option>
          {canAuto && <option value="auto">Auto below an amount</option>}
        </select>
      </label>
      {mode === 'auto' && (
        <>
          <label className="small">Approve on its own when the total is below ({base})<input inputMode="decimal" value={below} onChange={(e) => setBelow(e.target.value)} /></label>
          <label className="small">Most items it may carry out on its own each day<input inputMode="numeric" value={actions} onChange={(e) => setActions(e.target.value)} placeholder="No limit" /></label>
          <label className="small">Most value it may approve on its own each day ({base})<input inputMode="decimal" value={spend} onChange={(e) => setSpend(e.target.value)} placeholder="No limit" /></label>
        </>
      )}
      <label className="small row"><input type="checkbox" checked={paused} onChange={(e) => setPaused(e.target.checked)} />Pause: don’t run and don’t carry out anything it prepared</label>
      <div className="muted small">Once saved, these limits take over from the auto-run setting. Anything held back waits for approval and is listed under “Held back by a limit”.</div>
      <div className="row-actions"><button className="small primary" disabled={saving.busy} onClick={save}>Save limits</button><button className="small ghost" onClick={() => setOpen(false)}>Cancel</button></div>
    </div>
  );
}

function AgentSettings({ setting, info, base, onSaved }: { setting: Setting; info: (typeof AGENTS)[AgentKey]; base: string; onSaved: () => void }) {
  const [open, setOpen] = useState(false);
  const [enabled, setEnabled] = useState(setting.enabled);
  const [auto, setAuto] = useState(setting.auto_run);
  const [limit, setLimit] = useState(setting.spend_limit === null ? '' : String(setting.spend_limit));
  const saving = useSubmit();
  if (!open) return <button className="small ghost" onClick={() => setOpen(true)}>Settings</button>;
  const save = () => saving.run(async () => {
    try {
      await rpc('planning', 'save_agent_settings', { p_agent: setting.agent, p_enabled: enabled, p_auto_run: auto, p_limit: limit === '' ? null : Number(limit) });
      toast.success('Saved', { detail: auto ? 'It runs each morning and approves within your limit, as you.' : undefined });
      setOpen(false); onSaved();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  return (
    <div className="stack" style={{ width: '100%', gap: 8 }}>
      <label className="small row"><input type="checkbox" checked={enabled} onChange={(e) => setEnabled(e.target.checked)} />Switched on</label>
      {info.auto && (
        <>
          <label className="small row"><input type="checkbox" checked={auto} onChange={(e) => setAuto(e.target.checked)} />Run each morning and approve on its own, within the limit</label>
          <label className="small">{info.limitLabel}{setting.agent === 'purchasing' ? ` (${base})` : ''}<input inputMode="decimal" value={limit} onChange={(e) => setLimit(e.target.value)} /></label>
          {auto && <div className="muted small">Anything over the limit still waits for a person. Approvals made on their own are recorded as made for you.</div>}
        </>
      )}
      <div className="row-actions"><button className="small primary" disabled={saving.busy} onClick={save}>Save</button><button className="small ghost" onClick={() => setOpen(false)}>Cancel</button></div>
    </div>
  );
}

function ProposalView({ first, proposal: x, base, manager, vendors, emailConnected, isDemo, onChanged }: {
  first?: boolean;
  proposal: Proposal; base: string; manager: boolean; vendors: { id: string; name: string }[]; emailConnected: boolean; isDemo: boolean; onChanged: () => void;
}) {
  const [skip, setSkip] = useState<string[]>([]);
  const [note, setNote] = useState('');
  const [reason, setReason] = useState('');
  // Collections: one draft per customer (migration 1643) replaces the per-invoice list and Approve button when it loads
  const [drafts, setDrafts] = useState(false);
  const busy = useSubmit();
  const currency = x.currency || base;
  const total = useMemo(() => x.items.filter((i) => !skip.includes(i.key) && (x.agent !== 'purchasing' || i.vendor_id)).reduce((s, i) => s + Number(i.base_amount ?? i.amount ?? 0), 0), [x, skip]);

  const decide = (approve: boolean, from?: HTMLElement | null) => busy.run(async () => {
    try {
      const r = await rpc<any>('planning', 'decide_agent', { p_proposal: x.id, p_approve: approve, p_note: note || null, p_skip: skip });
      if (!approve && reason) await rpc('planning', 'set_reject_reason', { p_proposal: x.id, p_reason: reason }).catch(() => null);
      if (!approve) toast.info('Turned down', { detail: reason ? 'The agent learns from your reason.' : 'Your reason is kept in the audit trail.' });
      else if (r.status === 'blocked') toast.info('Held back by a limit', { detail: r.result?.error });
      else if (r.status === 'done') { toast.success('Approved and done', { detail: r.result?.message }); celebrate({ from: from || undefined }); }
      else toast.error('Approved, but it couldn’t be carried out', { detail: r.result?.error });
      onChanged();
    } catch (err: any) { toast.error('Not decided', { detail: err.message }); }
  });

  const setLimit = (customerId: string, name: string, current: any) => busy.run(async () => {
    const v = window.prompt(`Credit limit for ${name} (leave empty to use the learned one)`, current == null ? '' : String(current));
    if (v === null) return;
    const n = v.trim() === '' ? null : Number(v.replace(/,/g, ''));
    if (n !== null && (!Number.isFinite(n) || n < 0)) { toast.error('Enter a number of zero or more'); return; }
    try { await rpc('accounting', 'set_credit_limit', { p_customer: customerId, p_limit: n }); toast.success('Credit limit saved. Run the agent again to recheck.'); onChanged(); }
    catch (err: any) { toast.error('Limit not saved', { detail: err.message }); }
  });

  const chooseVendor = (key: string, vendor: string) => busy.run(async () => {
    try { await rpc('planning', 'set_proposal_vendor', { p_proposal: x.id, p_key: key, p_vendor: vendor }); onChanged(); }
    catch (err: any) { toast.error('Supplier not set', { detail: err.message }); }
  });

  return (
    <div className={`card ${p.proposal}`} style={{ boxShadow: 'none' }}>
      <div className={p.proposalHead}>
        <div>
          <h3>{x.title}</h3>
          <div className="muted small">{AGENTS[x.agent]?.name || x.agent} agent · {when(x.created_at)}{x.created_by_email ? `, run by ${x.created_by_email}` : ''}</div>
        </div>
        {x.agent !== 'close' && x.agent !== 'triage' && x.agent !== 'stock' && x.agent !== 'ship' && (!isRegistry(x.agent) || Number(x.total) > 0) && <strong className="num">{money(x.agent === 'cash' || x.agent === 'banking' || x.agent === 'bills' || x.agent === 'expenses' || x.agent === 'payroll' || x.agent === 'credit' || x.agent === 'chase' || x.agent === 'renewals' || x.agent === 'quotes' || x.agent === 'season' || x.agent === 'winback' || x.agent === 'margin' || x.agent === 'billcheck' || x.agent === 'prepay' || x.agent === 'markdown' || x.agent === 'payready' || x.agent === 'cashwatch' || isRegistry(x.agent) ? x.total : total, currency)}</strong>}
      </div>
      <div className="small">{x.summary}</div>
      {x.agent === 'collections' && x.status === 'pending' && <CollectionsDrafts proposalId={x.id} manager={manager} onReady={setDrafts} onDone={onChanged} />}
      {x.agent === 'collections' && !drafts && <div className="muted small">{emailConnected && !isDemo ? 'Approving sends these by email.' : `Email ${isDemo ? 'is off in the demo' : 'isn’t connected'}, so approving logs a follow-up for each customer and sends nothing.`}</div>}

      {x.agent !== 'cash' && !drafts && (
        <ul className={p.itemList}>
          {x.items.map((i) => {
            const skipped = skip.includes(i.key);
            return (
              <li key={i.key} className={skipped ? p.skipped : ''}>
                {manager ? <input type="checkbox" checked={!skipped} aria-label="Include" onChange={(e) => setSkip((s) => (e.target.checked ? s.filter((k) => k !== i.key) : [...s, i.key]))} /> : <span />}
                <div>
                  {x.agent === 'collections' && (
                    <>
                      <strong>{i.number}</strong> · {i.customer} · {i.days_late} days late <span className="chip">{i.level}</span>
                      <div className="muted small">{i.email ? `To ${i.email}` : i.warning}</div>
                      <details><summary>See the reminder</summary><pre>{`Subject: ${i.subject}\n\n${i.body}`}</pre></details>
                    </>
                  )}
                  {x.agent === 'purchasing' && (
                    <>
                      <strong>{i.name}</strong> <span className="muted small">{i.sku}</span>
                      <div className="muted small">{i.on_hand} in stock, reorder at {i.reorder_level}{Number(i.on_order) ? `, ${i.on_order} on order` : ''}. Order {i.quantity} at {money(i.unit_price, currency, 2)}.</div>
                      {i.vendor_id ? <div className="small">From {i.vendor}</div> : (
                        <div className="small">
                          <span className={p.warn}>{i.warning}</span>{' '}
                          {manager && vendors.length > 0 && (
                            <select aria-label={`Supplier for ${i.name}`} defaultValue="" disabled={busy.busy} onChange={(e) => e.target.value && chooseVendor(i.key, e.target.value)}>
                              <option value="">Choose a supplier</option>
                              {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
                            </select>
                          )}
                        </div>
                      )}
                    </>
                  )}
                  {x.agent === 'cashwatch' && (
                    <>
                      <strong>{i.kind === 'shortfall' ? 'Cash goes below zero' : i.kind === 'at_risk' ? `${i.customer} owes you` : i.kind === 'delay' ? `${i.bill_number} · ${i.vendor}` : 'Still to fund'}</strong> · <span className="num">{money(Number(i.amount), i.currency || currency)}</span> · <span className={`badge ${i.kind === 'shortfall' || i.kind === 'funding' ? 'rejected' : 'pending'}`}>{i.kind === 'shortfall' ? `Week of ${new Date(`${String(i.week_start).slice(0, 10)}T00:00:00`).toLocaleDateString()}` : i.kind === 'at_risk' ? 'Chase it' : i.kind === 'delay' ? 'Pay later' : `Needed by ${new Date(`${String(i.need_by).slice(0, 10)}T00:00:00`).toLocaleDateString()}`}</span>
                      <div className="muted small">{i.detail}</div>
                      {i.kind === 'at_risk' && i.if_missing != null && <div className="muted small">If it doesn’t arrive, the low point becomes {money(Number(i.if_missing), i.currency || currency)}</div>}
                    </>
                  )}
                  {x.agent === 'payready' && (
                    <>
                      <strong>{i.employee || (i.kind === 'hours' ? 'Attendance' : 'Team')}</strong> · <span className={`badge ${i.severity === 'high' ? 'rejected' : i.severity === 'medium' ? 'pending' : 'approved'}`}>{({ no_profile: 'Won’t be paid', no_salary: 'No salary', no_bank: 'No bank details', leave_clash: 'Worked on leave', missing_checkout: 'No check-out', long_day: 'Long day', overtime: 'Overtime', pending_leave: 'Leave undecided', coverage: 'Short-staffed', hours: 'To approve' } as Record<string, string>)[i.kind] || i.kind}</span>
                      {i.work_date ? <span className="muted small"> · {new Date(`${String(i.work_date).slice(0, 10)}T00:00:00`).toLocaleDateString()}</span> : null}
                      <div className="muted small">{i.detail}</div>
                      {i.kind === 'hours' && <div className="muted small">Approving approves these for the pay run on {i.pay_date ? new Date(`${String(i.pay_date).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''}</div>}
                    </>
                  )}
                  {x.agent === 'markdown' && (
                    <>
                      <strong>{i.name}</strong>{i.sku ? <span className="muted"> · {i.sku}</span> : null} · <span className="num">{money(Number(i.price), currency)} → {money(Number(i.new_price), currency)}</span> · <span className="badge pending">{i.markdown_pct}% off</span>
                      <div className="muted small">{i.reason}</div>
                      <div className="muted small">Costs you {money(Number(i.cost), currency)} · last sold {i.last_sale ? new Date(`${String(i.last_sale).slice(0, 10)}T00:00:00`).toLocaleDateString() : 'never'} · selling the excess at the new price brings in {money(Number(i.freed), currency)}</div>
                    </>
                  )}
                  {x.agent === 'prepay' && (
                    <>
                      <strong>{i.invoice_number} · {i.customer}</strong> · <span className="num">{money(Number(i.balance), i.currency || currency)}</span> · <span className="badge pending">Due {Number(i.due_in) === 0 ? 'today' : `in ${i.due_in} days`}</span>
                      {(Array.isArray(i.reasons) ? i.reasons : []).map((r: string, k: number) => <div key={k} className="muted small">{r}</div>)}
                      {i.email
                        ? <a className="small" href={`mailto:${encodeURIComponent(i.email)}?subject=${encodeURIComponent(i.subject || '')}&body=${encodeURIComponent(i.body || '')}`}>Open the reminder to {i.email}</a>
                        : <span className="muted small">No email on this customer: add one to send the reminder</span>}
                    </>
                  )}
                  {x.agent === 'billcheck' && (
                    <>
                      <strong>{i.bill_number} · {i.vendor}</strong>{i.vendor_ref ? <span className="muted"> · ref {i.vendor_ref}</span> : null} · <span className="num">{money(Number(i.balance), i.currency || currency)}</span> · <span className={`badge ${i.severity === 'high' ? 'rejected' : 'pending'}`}>{i.severity === 'high' ? 'Check first' : 'Worth a look'}</span>
                      <div className="muted small">
                        {i.status === 'draft' ? 'Draft' : 'Unpaid'} · billed {i.bill_date ? new Date(`${String(i.bill_date).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''}{i.due_date ? ` · due ${new Date(`${String(i.due_date).slice(0, 10)}T00:00:00`).toLocaleDateString()}` : ''}
                      </div>
                      {(Array.isArray(i.reasons) ? i.reasons : []).map((r: string, k: number) => <div key={k} className="small">{r}</div>)}
                      {i.bill_id && <BillMatch billId={i.bill_id} />}
                    </>
                  )}
                  {x.agent === 'margin' && (
                    <>
                      <strong>{i.name}</strong>{i.customer ? <span> · {i.customer}</span> : null} · <span className={`badge ${i.kind === 'below_cost' ? 'rejected' : 'pending'}`}>{i.kind === 'below_cost' ? 'Sold below cost' : i.kind === 'discount' ? 'Under agreed price' : 'Price too low'}</span> · <span className="num">{money(Number(i.lost), currency)}</span> <span className="muted small">{i.kind === 'stale_price' ? 'short on recent sales' : 'given away'}</span>
                      <div className="muted small">{i.reason}</div>
                      <div className="muted small">{i.kind === 'stale_price' ? `Approving changes the price from ${money(Number(i.list_price), currency)} to ${money(Number(i.new_price), currency)}` : 'Approving adds a task to fix this customer’s pricing'}</div>
                    </>
                  )}
                  {x.agent === 'winback' && (
                    <>
                      <strong>{i.customer}</strong> · <span className="num">{money(Number(i.yearly), currency)}</span> <span className="muted small">last 12 months</span> · <span className={`badge ${i.shrinking ? 'rejected' : 'pending'}`}>{i.days_since} days since last order</span>
                      <div className="muted small">
                        Usually orders every {i.usual_gap} days · last order {i.last_order ? new Date(`${String(i.last_order).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''} for {money(Number(i.last_amount), currency)} · average {money(Number(i.avg_order), currency)}
                        {i.shrinking ? ' · their orders were already getting smaller' : ''}
                      </div>
                      {Array.isArray(i.usual_items) && i.usual_items.length > 0 && <div className="muted small">Usually buys: {i.usual_items.join(', ')}</div>}
                      {i.email
                        ? <a className="small" href={`mailto:${encodeURIComponent(i.email)}?subject=${encodeURIComponent(i.subject || '')}&body=${encodeURIComponent(i.body || '')}`}>Open the check-in email to {i.email}</a>
                        : <span className="muted small">No email on this customer: add one to send the check-in</span>}
                    </>
                  )}
                  {x.agent === 'ship' && (
                    <>
                      <strong>{i.ref} · {i.customer || 'Customer'}</strong> · <span className={`badge ${i.short ? 'rejected' : 'pending'}`}>{i.stage === 'open' ? 'Not picked' : i.stage === 'picked' ? 'Not packed' : 'Not shipped'}</span>
                      <div className="muted small">
                        Waiting {i.waiting} days{i.usual_days != null ? ` · you usually ship in ${i.usual_days} days` : ` · flagged after ${i.wait_days} days until it learns your pace`} · can ship by {i.ship_by ? new Date(`${String(i.ship_by).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''}
                      </div>
                      <div className="muted small">{i.holdup}</div>
                      {i.email
                        ? <a className="small" href={`mailto:${encodeURIComponent(i.email)}?subject=${encodeURIComponent(i.subject || '')}&body=${encodeURIComponent(i.body || '')}`}>Open the heads-up email to {i.email}</a>
                        : <span className="muted small">No email on this customer: add one to send the heads-up</span>}
                    </>
                  )}
                  {x.agent === 'season' && (
                    <>
                      <strong>{i.name}</strong>{i.sku ? <span className="muted"> · {i.sku}</span> : null} · buy <span className="num">{i.quantity}</span> · <span className="num">{money(Number(i.amount), currency)}</span> · <span className="badge pending">{i.peak_month ? new Date(`${String(i.peak_month).slice(0, 10)}T00:00:00`).toLocaleDateString(undefined, { month: 'long' }) : ''} +{i.peak_pct}%</span>
                      <div className="muted small">{i.reason}</div>
                      <div className="muted small">
                        {i.vendor ? `From ${i.vendor}` : 'No supplier'} · {i.lead_days} days to arrive · order by {i.order_by ? new Date(`${String(i.order_by).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''}
                      </div>
                      {i.warning && <div className="small" style={{ color: 'var(--danger)' }}>{i.warning}</div>}
                    </>
                  )}
                  {x.agent === 'quotes' && (
                    <>
                      <strong>{i.number} · {i.company || i.contact || 'No customer'}</strong> <span className="num">{money(Number(i.total), currency)}</span> · <span className={`badge ${i.kind === 'expiring' ? 'rejected' : 'pending'}`}>{i.kind === 'unsent' ? 'Never sent' : i.kind === 'expiring' ? `Expires in ${i.expires_in} days` : `Waiting ${i.days_waiting} days`}</span>
                      <div className="muted small">
                        {i.kind === 'unsent' ? `Drafted ${i.days_waiting} days ago` : `Sent ${i.days_waiting} days ago`}
                        {i.usual_days != null ? ` · your customers usually accept in ${i.usual_days} days` : ` · flagged after ${i.wait_days} days until it learns your pace`}
                        {i.last_touch ? ` · last contact ${new Date(`${String(i.last_touch).slice(0, 10)}T00:00:00`).toLocaleDateString()}` : ' · no contact since'}
                        {i.deal ? ` · deal: ${i.deal}` : ''}
                      </div>
                      {i.status === 'sent'
                        ? (i.email
                          ? <a className="small" href={`mailto:${encodeURIComponent(i.email)}?subject=${encodeURIComponent(i.subject || '')}&body=${encodeURIComponent(i.body || '')}`}>Open the follow-up email to {i.email}</a>
                          : <span className="muted small">No email on this contact: add one to send the follow-up</span>)
                        : <span className="muted small">Approving adds a task to send it today</span>}
                    </>
                  )}
                  {x.agent === 'renewals' && (
                    <>
                      <strong>{i.title} · {i.counterparty}</strong> · <span className={`badge ${i.recommend === 'end' ? 'rejected' : i.recommend === 'renegotiate' ? 'pending' : 'approved'}`}>{i.recommend === 'end' ? 'End it' : i.recommend === 'renegotiate' ? 'Renegotiate' : 'Renew'}</span>
                      <div className="muted small">
                        {i.auto_renew ? `Renews for ${i.renewal_months} months on ` : 'Ends on '}{i.end_date ? new Date(`${String(i.end_date).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''}
                        {' · decide by '}{i.decide_by ? new Date(`${String(i.decide_by).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''}{Number(i.days_left) >= 0 ? ` (${i.days_left} days)` : ' (missed)'}
                        {i.value != null ? ` · worth ${money(Number(i.value), i.currency || currency)}` : ''}
                      </div>
                      <div className="muted small">{(Array.isArray(i.reasons) ? i.reasons : []).join(' · ')}</div>
                      {i.subject && (i.email
                        ? <a className="small" href={`mailto:${encodeURIComponent(i.email)}?subject=${encodeURIComponent(i.subject || '')}&body=${encodeURIComponent(i.body || '')}`}>Open the drafted email to {i.email}</a>
                        : <span className="muted small">No email on file for {i.counterparty}: add one to send the drafted email</span>)}
                    </>
                  )}
                  {x.agent === 'chase' && (
                    <>
                      <strong>{i.po_number} · {i.vendor}</strong> · <span className={`badge ${i.kind === 'late' ? 'rejected' : 'pending'}`}>{i.kind === 'late' ? `${i.days_late} days late` : 'Due soon, supplier is often late'}</span>
                      <div className="muted small">
                        Expected {i.expected_date ? new Date(`${String(i.expected_date).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''} · received {Number(i.received)} of {Number(i.ordered)}
                        {i.usual_late != null && Number(i.deliveries) > 0 ? ` · usually ${i.usual_late} days late over ${i.deliveries} deliveries` : ''}
                      </div>
                      {i.email
                        ? <a className="small" href={`mailto:${encodeURIComponent(i.email)}?subject=${encodeURIComponent(i.subject || '')}&body=${encodeURIComponent(i.body || '')}`}>Open the chase email to {i.email}</a>
                        : <span className="muted small">No email on this supplier: add one to send the chase</span>}
                    </>
                  )}
                  {x.agent === 'stock' && (
                    <>
                      <strong>{i.name}</strong>{i.sku ? <span className="muted"> · {i.sku}</span> : ''} · move <strong className="num">{i.quantity}</strong> from {i.from} to {i.to}
                      <div className="muted small">
                        {i.to} has {i.to_qty} left and uses about {i.to_daily} a day{i.days_left != null ? ` (${i.days_left} days)` : ''} · {i.from} has {i.from_qty}
                      </div>
                    </>
                  )}
                  {x.agent === 'credit' && (
                    <>
                      <strong>SO-{String(i.number).padStart(4, '0')} · {i.customer}</strong> · <span className="num">{money(i.amount, currency)}</span>
                      <div className="muted small">
                        Already owes {money(i.owed, currency)}{Number(i.open_orders) > 0 ? ` + ${money(i.open_orders, currency)} other open orders` : ''} · limit {i.limit != null ? money(i.limit, currency) : 'none'}{i.limit_source ? ` (${i.limit_source})` : ''}
                        {x.status === 'pending' && <> · <button type="button" className="small ghost" onClick={() => setLimit(i.customer_id, i.customer, i.limit_source === 'Credit limit you set' ? i.limit : null)}>Set limit</button></>}
                      </div>
                      {i.clean
                        ? <div className="small"><span className="badge active">Within credit: will be invoiced</span></div>
                        : <div className="small"><span className="badge pending">Stays open</span> {(i.flags || []).join(' · ')}</div>}
                    </>
                  )}
                  {x.agent === 'payroll' && (
                    <>
                      <strong>Pay run #{i.number}</strong> · {i.people} people · <span className="num">{money(i.amount, currency)}</span>{i.prev_net != null && <span className="muted small"> (last run {money(i.prev_net, currency)})</span>}
                      <div className="muted small">
                        {i.period_start ? new Date(`${String(i.period_start).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''} to {i.period_end ? new Date(`${String(i.period_end).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''} · paid {i.pay_date ? new Date(`${String(i.pay_date).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''}
                      </div>
                      {i.clean
                        ? <div className="small"><span className="badge active">Nothing found: will be approved</span></div>
                        : <div className="small"><span className="badge pending">Stays a draft</span><ul style={{ margin: '4px 0 0 18px' }}>{(i.flags || []).map((f: string) => <li key={f}>{f}</li>)}</ul></div>}
                    </>
                  )}
                  {x.agent === 'expenses' && (
                    <>
                      <strong>#{i.number} {i.employee}</strong> · {i.category} · <span className="num">{money(i.amount, currency)}</span>
                      <div className="muted small">
                        {i.date ? new Date(`${String(i.date).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''} · {i.description}
                      </div>
                      {Array.isArray(i.checks) && i.checks.length > 0 && <div className="small row">{i.checks.map((c: string) => <span key={c} className="badge active">{c}</span>)}</div>}
                    </>
                  )}
                  {x.agent === 'bills' && (
                    <>
                      <strong>{i.vendor}</strong>{i.bill_number ? ` · ${i.bill_number}` : ''} · <span className="muted">{i.file}</span>
                      <div className="muted small">
                        {i.date ? new Date(`${String(i.date).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''}{i.due_date ? ` · due ${new Date(`${String(i.due_date).slice(0, 10)}T00:00:00`).toLocaleDateString()}` : ''} · {i.account} <span className="badge active">{i.account_source}</span> · supplier {i.confidence}% match
                      </div>
                    </>
                  )}
                  {x.agent === 'triage' && (
                    <>
                      <strong>#{i.number} {i.subject}</strong>{i.customer ? ` · ${i.customer}` : ''}
                      <div className="small">
                        {i.from?.priority !== i.to?.priority && <><span className="badge inactive">{i.from?.priority}</span> → <span className={`badge ${i.to?.priority === 'urgent' ? 'rejected' : i.to?.priority === 'high' ? 'pending' : 'active'}`}>{i.to?.priority}</span> </>}
                        {i.from?.type !== i.to?.type && <> · {i.to?.type}</>}
                        {i.to?.team && i.from?.team_id !== i.to?.team_id && <> · team {i.to.team}</>}
                      </div>
                      {Array.isArray(i.why) && i.why.length > 0 && <div className="muted small">{i.why.join(' · ')}</div>}
                      {i.link && <Link className="small" href={i.link}>Open ticket</Link>}
                    </>
                  )}
                  {x.agent === 'banking' && (
                    <>
                      <strong>{i.detail || 'Bank line'}</strong> → {i.memo || 'Ledger entry'}
                      <div className="muted small">
                        Bank {i.date ? new Date(`${String(i.date).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''} · Ledger {i.entry_date ? new Date(`${String(i.entry_date).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''} · <span className="badge active">{i.confidence}% sure</span>
                      </div>
                    </>
                  )}
                  {isRegistry(x.agent) && (
                    <>
                      <strong>{i.title}</strong>
                      <div className="muted small">{i.why}</div>
                      {i.task && <div className="small">To-do: {i.task}</div>}
                    </>
                  )}
                  {x.agent === 'close' && (
                    <>
                      <strong>{i.label}</strong> · {i.detail}
                      <div className="muted small">{i.date ? new Date(`${String(i.date).slice(0, 10)}T00:00:00`).toLocaleDateString() : ''}</div>
                    </>
                  )}
                </div>
                <div style={{ textAlign: 'right' }}>
                  {i.amount !== undefined && <span className="num small">{money(i.base_amount ?? i.amount, currency, x.agent === 'close' ? 2 : 0)}</span>}
                  {(x.agent === 'close' || isRegistry(x.agent)) && i.link && <div><Link className="small" href={i.link}>Open</Link></div>}
                </div>
              </li>
            );
          })}
        </ul>
      )}
      <ProposalEvidence proposalId={x.id} />
      {x.agent === 'cash' && x.items[0] && (
        <dl className={p.kv}>
          <div><dt>Spare cash to put to work</dt><dd>{money(x.items[0].amount, currency)}</dd></div>
          <div><dt>Rate today (3-month T-bills)</dt><dd>{Number(x.items[0].rate).toFixed(2)}%</dd></div>
          <div><dt>Earns about</dt><dd>{money(x.items[0].per_year, currency)} a year</dd></div>
          <div><dt>Cash in the bank</dt><dd>{money(x.items[0].cash_in_bank, currency)}</dd></div>
        </dl>
      )}

      {drafts ? null : manager ? (
        <div className="stack" style={{ gap: 8 }}>
          {(
            <label className="small">If you turn it down, why? The agent learns from this
              <select value={reason} onChange={(e) => setReason(e.target.value)}>
                <option value="">No reason</option>
                <option value="wrong_timing">Wrong timing</option>
                <option value="wrong_amount">Wrong amount</option>
                <option value="wrong_items">Wrong customers or items</option>
                <option value="not_needed">Not needed</option>
                <option value="other">Something else</option>
              </select>
            </label>
          )}
          <label className="small">Note for the audit trail (optional)<input maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} placeholder={x.agent === 'cash' ? 'Why now, or why not' : 'Anything the team should know'} /></label>
          <div className="row-actions">
            <button className={first ? 'primary' : ''} disabled={busy.busy || (x.agent !== 'cash' && skip.length === x.items.length)} onClick={(e) => decide(true, e.currentTarget)}>
              {x.agent === 'collections' ? (emailConnected && !isDemo ? 'Approve and send' : 'Approve') : x.agent === 'purchasing' ? 'Approve and make orders' : x.agent === 'banking' ? 'Approve and match' : x.agent === 'triage' ? 'Approve and update tickets' : x.agent === 'bills' ? 'Approve and create draft bills' : x.agent === 'expenses' ? 'Approve these claims' : x.agent === 'payroll' ? 'Approve clean pay runs' : x.agent === 'credit' ? 'Invoice orders within credit' : x.agent === 'stock' ? 'Approve and move stock' : x.agent === 'chase' ? 'Record these chases' : x.agent === 'renewals' ? 'Approve these decisions' : x.agent === 'quotes' ? 'Log these follow-ups' : x.agent === 'season' ? 'Make purchase requests' : x.agent === 'ship' ? 'Note these delays' : x.agent === 'winback' ? 'Log these check-ins' : x.agent === 'margin' ? 'Fix these leaks' : x.agent === 'billcheck' ? 'Hold these bills' : x.agent === 'prepay' ? 'Log these reminders' : x.agent === 'markdown' ? 'Lower these prices' : x.agent === 'payready' ? 'Approve clean hours' : x.agent === 'cashwatch' ? 'Chase and delay' : x.agent === 'close' ? 'Accept the checklist' : isRegistry(x.agent) ? 'Add to my to-do list' : 'Approve'}
            </button>
            <button disabled={busy.busy} onClick={() => decide(false)}>Turn down</button>
            {skip.length > 0 && <span className="muted small">{skip.length} left out</span>}
          </div>
          {x.agent === 'cash' && x.items[0]?.link && <div className="muted small">After approving, <Link href={x.items[0].link}>place the order in Portfolio</Link>. ErpJoy never moves money on its own.</div>}
        </div>
      ) : <div className="muted small">Waiting for an owner or admin.</div>}
    </div>
  );
}

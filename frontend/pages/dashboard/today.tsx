import Link from 'next/link';
import { useEffect, useMemo, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ApprovalLag from '@/components/ApprovalLag';
import BrainTodayCard from '@/components/BrainTodayCard';
import BusinessPulse from '@/components/BusinessPulse';
import CountryPackChanges from '@/components/CountryPackChanges';
import IndustryStart from '@/components/IndustryStart';
import MyWork from '@/components/MyWork';
import TargetPlan from '@/components/TargetPlan';
import OverdueTasksByOwner from '@/components/OverdueTasksByOwner';
import { SampleDataBanner } from '@/components/OriginBadge';
import { celebrate } from '@/components/Celebrate';
import EdgeCard from '@/components/EdgeCard';
import BreakEvenClock from '@/components/BreakEvenClock';
import RealProfitCard from '@/components/RealProfitCard';
import RoleToday from '@/components/RoleToday';
import SeasonPrep from '@/components/SeasonPrep';
import StaffHome from '@/components/StaffHome';
import WhyThis from '@/components/WhyThis';
import EmptyState from '@/components/EmptyState';
import GoLiveCard from '@/components/GoLiveCard';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import b from '@/styles/brain.module.css';
import { toast } from '@/components/Toast';
import { money, today } from '@/lib/api';
import { cachedGet, forget } from '@/lib/cache';
import { rpc } from '@/lib/db';
import { change, compactMoney, count, monthRange, plural } from '@/lib/format';
import { hideSetup, useSetup } from '@/lib/setup';
import { approvalWhy, todoWhy } from '@/lib/todayWhy';
import { store } from '@/lib/ui';

export default function Today() {
  return <AppShell><TodayPage /></AppShell>;
}

// One API read for a tile. "hidden" means no access (403), so the tile isn't drawn at all.
type Source<T> = { data: T | null; state: 'loading' | 'ok' | 'hidden' | 'error'; retry?: () => void };

function useSource<T = any>(path: string | null): Source<T> {
  const [source, setSource] = useState<Source<T>>({ data: null, state: 'loading' });
  const [attempt, setAttempt] = useState(0);
  useEffect(() => {
    if (!path) return;
    let current = true;
    if (attempt) { forget(path); setSource({ data: null, state: 'loading' }); }
    cachedGet(path)
      .then((data) => current && setSource({ data, state: 'ok' }))
      .catch((err) => current && setSource({ data: null, state: err?.status === 403 ? 'hidden' : 'error' }));
    return () => { current = false; };
  }, [path, attempt]);
  return { ...source, retry: () => setAttempt((n) => n + 1) };
}

type Action = { id: string; kind: string; title: string; detail: string; link: string; link_label: string; priority: number };
type Feed = { actions: Action[]; note?: string; unavailable?: string[] };

// Honest guesses at how long each kind of job takes
const MINUTES: Record<string, number> = { overdue_invoice: 1, bank_match: 3, stock: 3, chat: 2, leave: 1, pay_run: 5, quiet_deal: 2 };
const KIND_ICONS: Record<string, string> = { overdue_invoice: 'invoice', bank_match: 'bank', stock: 'inventory', chat: 'chat', leave: 'leave', pay_run: 'money', quiet_deal: 'deal', setup: 'sparkle' };
const KIND_LABELS: Record<string, string> = { overdue_invoice: 'Money owed', bank_match: 'Banking', stock: 'Stock', chat: 'Chat', leave: 'Leave', pay_run: 'Payroll', quiet_deal: 'Deals', setup: 'Setup' };

const greetingFor = (hour: number) => (hour < 5 ? 'Good evening' : hour < 12 ? 'Good morning' : hour < 18 ? 'Good afternoon' : 'Good evening');

// "sam.jones@x.com" becomes "Sam". Anything that doesn't look like a name is left out.
const firstName = (email: string) => {
  const part = (email.split('@')[0] || '').split(/[._+-]/)[0];
  if (!part || part.length < 2 || /\d/.test(part) || ['info', 'admin', 'hello', 'contact', 'office', 'team', 'sales', 'accounts'].includes(part.toLowerCase())) return '';
  return part[0].toUpperCase() + part.slice(1).toLowerCase();
};

function TodayPage() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const [from, to] = useMemo(() => monthRange(0), []);
  const day = today();
  const [now, setNow] = useState<Date | null>(null);
  useEffect(() => setNow(new Date()), []);

  const allFeed = useSource<Feed>('/api/analytics/assistant/actions');
  const dashboard = useSource<any>(`/api/analytics/dashboard?from=${from}&to=${to}`);
  const leads = useSource<any>('/api/crm/leads/summary');
  const quotes = useSource<any[]>('/api/crm/quotes');
  const invoices = useSource<any[]>('/api/accounting/invoices');
  const away = useSource<any[]>(`/api/hr/leave/out?from=${day}&to=${day}`);
  const setup = useSetup(tenant || undefined);
  const marks = useMarks(tenant);
  const inbox = useInbox(tenant);
  // Leave you decide is listed under approvals, so the to-do feed doesn't repeat it
  const leaveInApprovals = !!inbox.data?.items?.some((item: Approval) => item.kind === 'leave');
  const feed = useMemo(() => (leaveInApprovals && allFeed.data
    ? { ...allFeed, data: { ...allFeed.data, actions: allFeed.data.actions?.filter((action) => action.kind !== 'leave') } } : allFeed), [allFeed, leaveInApprovals]);
  const [focus, setFocus] = useState(false);
  useEffect(() => { if (tenant) setFocus(store.get<boolean>(focusKey(tenant), false)); }, [tenant]);
  const toggleFocus = () => { const next = !focus; setFocus(next); store.set(focusKey(tenant), next); };

  const name = account ? firstName(account.me.user.email) : '';
  const dateLine = now ? now.toLocaleDateString(undefined, { weekday: 'long', month: 'long', day: 'numeric' }) : '';
  const greeting = now ? greetingFor(now.getHours()) : 'Hello';

  return (
    <div className="today">
      <header className="today-head">
        <p className="eyebrow">{dateLine || ' '}</p>
        <h1 className="greeting">{greeting}{name ? `, ${name}` : ''}</h1>
        {!account?.isManager && <NeedsYou feed={feed} inbox={inbox} marks={marks} tenant={tenant} />}
        <button type="button" className={`small always ${b.touch} ${focus ? 'primary' : 'ghost'}`} aria-pressed={focus} onClick={toggleFocus}
          title="Show only the three things that matter most" style={{ marginTop: 8 }}>
          <Icon name="star" size={14} /> {focus ? 'Focus on: top 3 only' : 'Focus'}
        </button>
      </header>

      {!account?.isManager && tenant && <StaffHome tenant={tenant} />}
      {tenant && <SampleDataBanner key={tenant} />}
      {account?.isManager && tenant && <RoleToday tenant={tenant} approvals={inbox.data?.items?.length || 0} />}
      {!account?.isManager && tenant && <BusinessPulse tenant={tenant} />}
      {tenant && <TargetPlan key={`target-${tenant}`} card />}
      {tenant && <IndustryStart tenant={tenant} />}

      {focus ? (
        <div className="today-main" style={{ maxWidth: 760 }}>
          <FocusCard feed={feed} inbox={inbox} marks={marks} setup={setup} tenant={tenant} onExit={toggleFocus} />
        </div>
      ) : (
      <>
      {!account?.isManager && <WorkflowStrip leads={leads} dashboard={dashboard} quotes={quotes} invoices={invoices} from={from} />}

      <div className="today-grid">
        <div className="today-main">
          {/* Staff see their own work first; owners and admins see it under their approvals */}
          {!account?.isManager && tenant && <MyWork tenant={tenant} />}
          <Approvals inbox={inbox} marks={marks} />
          {tenant && <CountryPackChanges variant="notice" reloadKey={tenant} />}
          {account?.isManager && tenant && <MyWork tenant={tenant} />}
          {account?.isManager && tenant && <OverdueTasksByOwner tenant={tenant} />}
          {account?.isManager && tenant && <GoLiveCard tenant={tenant} />}
          {tenant && <EdgeCard tenant={tenant} />}
          <ToDo feed={feed} tenant={tenant} setup={setup} marks={marks} />
          <GettingStarted tenant={tenant} setup={setup} />
        </div>
        <aside className="today-side" aria-label="Business performance">
          {account?.isManager && tenant && <RealProfitCard tenant={tenant} />}
          {account?.isManager && tenant && <BreakEvenClock tenant={tenant} />}
          {account?.isManager && tenant && <SeasonPrep tenant={tenant} />}
          {account?.isManager && tenant && <ApprovalLag tenant={tenant} />}
          <BrainTodayCard />
          <Performance dashboard={dashboard} away={away} />
        </aside>
      </div>
      </>
      )}
      <p className="muted small"><Link href="/dashboard/morning">Get your work by email each morning</Link></p>
    </div>
  );
}

// The answer above the fold: how many decisions and jobs are waiting, and the oldest decision
function NeedsYou({ feed, inbox, marks, tenant }: { feed: Source<Feed>; inbox: Inbox; marks: Marks; tenant: string }) {
  if (feed.state === 'loading' || inbox.state === 'loading') return <Skeleton width={260} height={16} style={{ marginTop: 6 }} />;
  const done = tenant ? store.get<string[]>(doneKey(tenant, today()), []) : [];
  const decisions = (inbox.data?.items || []).filter((item) => !marks.isSnoozed(item.key));
  const jobs = (feed.data?.actions || []).filter((action) => !done.includes(action.id) && !marks.isSnoozed(`todo:${action.id}`));
  const oldest = decisions.reduce<Approval | null>((old, item) => (!old || (item.since && item.since < old.since) ? item : old), null);
  const oldestDays = oldest?.since ? Math.floor((Date.now() - new Date(oldest.since).getTime()) / 86400000) : 0;
  const parts = [decisions.length ? plural(decisions.length, 'decision') : '', jobs.length ? plural(jobs.length, 'job') : ''].filter(Boolean);
  return (
    <p className="today-needs" aria-live="polite" style={{ margin: '4px 0 0', fontSize: 'var(--text-lg)', fontWeight: 550 }}>
      {parts.length ? `${parts.join(' and ')} need${parts.length === 1 && (decisions.length || jobs.length) === 1 ? 's' : ''} you today.` : 'Nothing needs you right now.'}
      {oldest && oldestDays >= 2 && (
        <span className="muted" style={{ fontWeight: 400, fontSize: 'var(--text-sm)', display: 'block' }}>
          <Icon name="clock" size={13} /> Oldest waiting: {oldest.title}, {oldestDays} days. <Link href={oldest.link}>Decide now</Link>
        </span>
      )}
    </p>
  );
}

// Leads → Deals → Quotes → Invoices awaiting payment → Paid this month.
// The products are one flow, and this strip is where you see it.
function WorkflowStrip({ leads, dashboard, quotes, invoices, from }: {
  leads: Source<any>; dashboard: Source<any>; quotes: Source<any[]>; invoices: Source<any[]>; from: string;
}) {
  const day = today();
  const [lastFrom] = monthRange(-1);
  type Stage = { key: string; tone: string; title: string; href: string; source: Source<any>; value?: number; word: string; subs: string[] };

  const quoteRows = quotes.data || [];
  const invoiceRows = invoices.data || [];
  const awaiting = invoiceRows.filter((row) => row.status === 'sent' || row.status === 'partial');
  const owed = awaiting.reduce((sum, row) => sum + Number(row.base_amount ?? row.amount) - Number(row.base_settled ?? row.amount_paid ?? 0), 0);
  const paidIn = (start: string, end?: string) => invoiceRows.filter((row) => {
    const paid = String(row.paid_at || '').slice(0, 10);
    return row.status === 'paid' && paid >= start && (!end || paid < end);
  });
  const paidNow = paidIn(from);
  const paidBefore = paidIn(lastFrom, from);
  const pipeline = dashboard.data?.pipeline;
  const won = dashboard.data?.current;

  const stages: Stage[] = [
    {
      key: 'leads', tone: 'tone-1', title: 'Leads', href: '/dashboard/crm/leads', source: leads,
      value: Number(leads.data?.open || 0), word: 'open',
      subs: [`${count(leads.data?.new)} new`, `${count(leads.data?.unassigned)} unassigned`]
    },
    {
      key: 'deals', tone: 'tone-2', title: 'Deals', href: '/dashboard/crm/pipeline', source: dashboard,
      value: Number(pipeline?.open_deals || 0), word: 'in progress',
      subs: [`${compactMoney(pipeline?.value)} in pipeline`, `${count(won?.won_deals)} won this month`]
    },
    {
      key: 'quotes', tone: 'tone-3', title: 'Quotes', href: '/dashboard/crm/quotes', source: quotes,
      value: quoteRows.filter((row) => row.status === 'sent' && !(row.valid_until && row.valid_until < day)).length, word: 'waiting for a reply',
      subs: [
        plural(quoteRows.filter((row) => row.status === 'draft').length, 'draft'),
        `${count(quoteRows.filter((row) => row.status === 'accepted' && String(row.issue_date || '') >= from).length)} accepted this month`
      ]
    },
    {
      key: 'awaiting', tone: 'tone-4', title: 'Invoices', href: '/dashboard/accounting', source: invoices,
      value: awaiting.length, word: 'awaiting payment',
      subs: [compactMoney(owed), `${count(awaiting.filter((row) => row.due_date && row.due_date < day).length)} overdue`]
    },
    {
      key: 'paid', tone: 'tone-5', title: 'Paid', href: '/dashboard/accounting', source: invoices,
      value: paidNow.length, word: 'paid this month',
      subs: [compactMoney(paidNow.reduce((sum, row) => sum + Number(row.base_amount ?? row.amount), 0)), `${count(paidBefore.length)} last month`]
    }
  ];

  const shown = stages.filter(({ source }) => source.state !== 'hidden' && source.state !== 'error');
  if (!shown.length && stages.every(({ source }) => source.state !== 'loading')) return null;

  return (
    <section className="flow" aria-label="From lead to paid">
      <ol className="flow-track">
        {shown.map((stage, index) => (
          <li key={stage.key} className={`flow-step ${stage.tone}`}>
            <Link href={stage.href} className="flow-card">
              <span className="flow-title">{stage.title}</span>
              {stage.source.state === 'loading'
                ? <><Skeleton width={48} height={28} style={{ margin: '6px 0 4px' }} /><Skeleton width="80%" height={10} /></>
                : (
                  <>
                    <span className="flow-count">{count(stage.value)}</span>
                    <span className="flow-word">{stage.word}</span>
                    <span className="flow-subs">
                      {stage.subs.map((sub) => <span key={sub}>{sub}</span>)}
                    </span>
                  </>
                )}
            </Link>
            {index < shown.length - 1 && <Icon name="chevron-right" size={16} className="flow-arrow" />}
          </li>
        ))}
      </ol>
    </section>
  );
}

const doneKey = (tenant: string, day: string) => `getly:todo-done:${tenant}:${day}`;
const cheeredKey = (tenant: string, day: string) => `getly:caught-up:${tenant}:${day}`;

type Row = { id: string; kind: string; title: string; detail: string; link: string; linkLabel: string; minutes: number };

function ToDo({ feed, tenant, setup, marks }: { feed: Source<Feed>; tenant: string; setup: ReturnType<typeof useSetup>; marks: Marks }) {
  const day = today();
  const [done, setDone] = useState<string[]>([]);
  const [checking, setChecking] = useState<string[]>([]);
  const box = useRef<HTMLDivElement>(null);
  const cheered = useRef(false);

  useEffect(() => {
    if (tenant) setDone(store.get<string[]>(doneKey(tenant, day), []));
  }, [tenant]);

  const save = (list: string[]) => {
    setDone(list);
    store.set(doneKey(tenant, day), list);
  };

  const rows = todoRows(feed, setup);
  const allOpen = marks.arrange(rows.filter((row) => !done.includes(row.id)), (row) => `todo:${row.id}`);
  const [kind, setKind] = useState('all');
  const kinds = Array.from(new Set(allOpen.map((row) => row.kind)));
  const filter = kinds.includes(kind) ? kind : 'all';
  const open = filter === 'all' ? allOpen : allOpen.filter((row) => row.kind === filter);
  const snoozedCount = rows.filter((row) => !done.includes(row.id) && marks.isSnoozed(`todo:${row.id}`)).length;
  const ready = feed.state !== 'loading';
  const caughtUp = ready && feed.state === 'ok' && !feed.data?.note && allOpen.length === 0;

  // A small celebration the first time each day that everything is clear
  useEffect(() => {
    if (!caughtUp || cheered.current || !tenant) return;
    cheered.current = true;
    if (!store.get(cheeredKey(tenant, day), false)) {
      store.set(cheeredKey(tenant, day), true);
      setTimeout(() => celebrate({ from: box.current?.querySelector('.empty-art') }), 250);
    }
  }, [caughtUp, tenant]);

  const check = (row: Row) => {
    setChecking((list) => [...list, row.id]);
    // Let the tick draw before the row folds away
    setTimeout(() => {
      setChecking((list) => list.filter((id) => id !== row.id));
      const next = [...store.get<string[]>(doneKey(tenant, day), []), row.id];
      save(next);
      toast.success('Done for today', {
        detail: 'It comes back tomorrow if it still needs you.',
        action: { label: 'Undo', onClick: () => save(store.get<string[]>(doneKey(tenant, day), []).filter((id) => id !== row.id)) }
      });
    }, 520);
  };

  if (feed.state === 'hidden') return null;

  return (
    <section className="card todo" ref={box} aria-labelledby="todo-title">
      <div className="section-head">
        <div>
          <h2 id="todo-title">To do</h2>
          <p className="muted">Things across your apps that need you, most urgent first.</p>
        </div>
        {ready && allOpen.length > 0 && <span className="count-pill" aria-label={`${allOpen.length} open`}>{allOpen.length}</span>}
      </div>

      {ready && kinds.length > 1 && kinds.length <= 4 && (
        <Segmented size="sm" label="Show to-dos for" value={filter} onChange={setKind}
          options={[{ value: 'all', label: `All (${allOpen.length})` },
            ...kinds.map((k) => ({ value: k, label: `${KIND_LABELS[k] || 'Other'} (${allOpen.filter((row) => row.kind === k).length})` }))]} />
      )}
      {ready && kinds.length > 4 && (
        <label className="small" style={{ display: 'flex', gap: 8, alignItems: 'center' }}>Show
          <select value={filter} onChange={(e) => setKind(e.target.value)} className={b.touch} style={{ width: 'auto' }}>
            <option value="all">All ({allOpen.length})</option>
            {kinds.map((k) => <option key={k} value={k}>{KIND_LABELS[k] || 'Other'} ({allOpen.filter((row) => row.kind === k).length})</option>)}
          </select>
        </label>
      )}

      {!ready && (
        <div className="todo-list" aria-busy="true">
          {[0, 1, 2].map((n) => (
            <div className="todo-row" key={n}>
              <Skeleton width={22} height={22} radius={999} />
              <div style={{ flex: 1, display: 'grid', gap: 6 }}><Skeleton width="55%" height={13} /><Skeleton width="80%" height={11} /></div>
            </div>
          ))}
        </div>
      )}

      {feed.state === 'error' && <ErrorNotice message="We couldn’t check for things to do just now." onRetry={feed.retry} />}
      {feed.data?.note && <p className="muted">{feed.data.note}</p>}

      {ready && open.length > 0 && (
        <ul className="todo-list">
          {open.map((row) => {
            const ticking = checking.includes(row.id);
            return (
              <li key={row.id} className={`todo-row ${ticking ? 'is-checking' : ''}`}>
                <button type="button" className={`todo-check always ${b.touch}`} aria-label={`Mark "${row.title}" as done for today`} onClick={() => check(row)} disabled={ticking}>
                  <svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="10" /><path d="M7.5 12.5l3 3 6-6.5" /></svg>
                </button>
                <span className="todo-icon" aria-hidden="true"><Icon name={KIND_ICONS[row.kind] || 'sparkle'} size={16} /></span>
                <Link href={row.link} className="todo-text">
                  <strong>{row.title}</strong>
                  <span>{row.detail}</span>
                </Link>
                <span className="todo-meta">
                  <WhyThis title={row.title} detail={row.detail} why={todoWhy(row.kind)} />
                  <ItemControls itemKey={`todo:${row.id}`} title={row.title} marks={marks} />
                  <span className="chip" title={KIND_LABELS[row.kind]} aria-label={`About ${row.minutes === 1 ? '1 minute' : `${row.minutes} minutes`}`}>{row.minutes === 1 ? '1 minute' : `${row.minutes} minutes`}</span>
                  <Link href={row.link} className="button ghost small todo-go">{row.linkLabel}<Icon name="arrow-right" size={14} /></Link>
                </span>
              </li>
            );
          })}
        </ul>
      )}

      {caughtUp && (
        <EmptyState
          tone="done"
          icon="inbox"
          compact
          title="You're all caught up"
          line="Nothing needs you right now. Time is yours again."
          action={{ label: 'Ask the assistant', href: '/dashboard/assistant' }}
        />
      )}

      {snoozedCount > 0 && <SnoozedNote count={snoozedCount} onShow={() => marks.wakeAll(rows.map((row) => `todo:${row.id}`))} />}

      {feed.data?.unavailable && feed.data.unavailable.length > 0 && (
        <p className="muted small">We couldn&apos;t check {feed.data.unavailable.join(', ')} just now.</p>
      )}
    </section>
  );
}

// ---- Snooze, pin and focus ----

const focusKey = (tenant: string) => `getly:today-focus:${tenant}`;

function todoRows(feed: Source<Feed>, setup: ReturnType<typeof useSetup>): Row[] {
  const nextStep = setup.steps.find((step) => !step.done);
  return [
    ...(feed.data?.actions || []).map((action) => ({
      id: action.id, kind: action.kind, title: action.title, detail: action.detail, link: action.link,
      linkLabel: action.link_label, minutes: MINUTES[action.kind] || 2
    })),
    ...(nextStep && !setup.hidden ? [{
      id: `setup:${nextStep.key}`, kind: 'setup', title: nextStep.title, detail: nextStep.line, link: nextStep.href,
      linkLabel: 'Start', minutes: nextStep.minutes
    }] : [])
  ];
}

type Mark = { key: string; snoozed_until: string | null; pinned: boolean };
type Marks = {
  ready: boolean;
  isPinned: (key: string) => boolean;
  isSnoozed: (key: string) => boolean;
  arrange: <T>(rows: T[], keyOf: (row: T) => string) => T[];
  pin: (key: string, pinned: boolean) => void;
  snooze: (key: string, until: Date, title: string) => void;
  wakeAll: (keys: string[]) => void;
};

// Snoozes and pins are saved per person, so they follow you to any device
function useMarks(tenant: string): Marks {
  const [list, setList] = useState<Mark[]>([]);
  const [ready, setReady] = useState(false);
  const load = () => rpc<Mark[]>('core', 'today_marks').then((rows) => { setList(rows || []); setReady(true); }).catch(() => setReady(true));
  useEffect(() => { if (tenant) load(); }, [tenant]); // eslint-disable-line react-hooks/exhaustive-deps

  const find = (key: string) => list.find((m) => m.key === key);
  const isPinned = (key: string) => !!find(key)?.pinned;
  const isSnoozed = (key: string) => {
    const until = find(key)?.snoozed_until;
    return !!until && new Date(until).getTime() > Date.now();
  };
  const save = async (key: string, args: { p_until?: string | null; p_pin?: boolean | null; p_clear?: boolean }, next: Mark[]) => {
    const before = list;
    setList(next);
    try {
      await rpc('core', 'today_mark', { p_key: key, p_until: null, p_pin: null, p_clear: false, ...args });
    } catch (err: any) {
      setList(before);
      toast.error(err.message);
      throw err;
    }
  };
  const upsert = (key: string, change: Partial<Mark>) => {
    const current = find(key) || { key, snoozed_until: null, pinned: false };
    return [...list.filter((m) => m.key !== key), { ...current, ...change }];
  };
  return {
    ready,
    isPinned,
    isSnoozed,
    arrange: (rows, keyOf) => {
      const shown = rows.filter((row) => !isSnoozed(keyOf(row)));
      return [...shown.filter((row) => isPinned(keyOf(row))), ...shown.filter((row) => !isPinned(keyOf(row)))];
    },
    pin: (key, pinned) => { save(key, { p_pin: pinned }, upsert(key, { pinned })).catch(() => undefined); },
    snooze: (key, until, title) => {
      save(key, { p_until: until.toISOString() }, upsert(key, { snoozed_until: until.toISOString() }))
        .then(() => toast.success('Snoozed', {
          detail: `"${title}" comes back ${until.toLocaleString(undefined, { weekday: 'short', hour: 'numeric', minute: '2-digit' })}.`,
          action: { label: 'Undo', onClick: () => { save(key, { p_clear: true }, upsert(key, { snoozed_until: null })).catch(() => undefined); } }
        }))
        .catch(() => undefined);
    },
    wakeAll: (keys) => {
      const sleeping = keys.filter(isSnoozed);
      setList(list.map((m) => (sleeping.includes(m.key) ? { ...m, snoozed_until: null } : m)));
      Promise.all(sleeping.map((key) => rpc('core', 'today_mark', { p_key: key, p_until: null, p_pin: null, p_clear: true })))
        .catch(() => { toast.error('We couldn’t bring everything back. Try again.'); load(); });
    }
  };
}

const SNOOZES: { label: string; at: () => Date }[] = [
  { label: 'Later today', at: () => new Date(Date.now() + 3 * 3600000) },
  { label: 'Tomorrow', at: () => { const d = new Date(); d.setDate(d.getDate() + 1); d.setHours(9, 0, 0, 0); return d; } },
  { label: 'Next week', at: () => { const d = new Date(); d.setDate(d.getDate() + (((8 - d.getDay()) % 7) || 7)); d.setHours(9, 0, 0, 0); return d; } }
];

function ItemControls({ itemKey, title, marks }: { itemKey: string; title: string; marks: Marks }) {
  const pinned = marks.isPinned(itemKey);
  return (
    <>
      <button type="button" className={`ghost small always ${b.touch}`} aria-pressed={pinned}
        aria-label={pinned ? `Unpin "${title}"` : `Pin "${title}" to the top`} title={pinned ? 'Unpin' : 'Pin to top'}
        onClick={() => marks.pin(itemKey, !pinned)} style={pinned ? { color: 'var(--accent)' } : undefined}>
        <Icon name="star" size={14} />
      </button>
      <select aria-label={`Snooze "${title}"`} title="Snooze" value="" className={b.touch}
        onChange={(e) => { const option = SNOOZES[Number(e.target.value)]; if (option) marks.snooze(itemKey, option.at(), title); }}
        style={{ width: 'auto', minWidth: 0, padding: '2px 6px', fontSize: 12 }}>
        <option value="" disabled>Snooze</option>
        {SNOOZES.map((option, n) => <option key={option.label} value={n}>{option.label}</option>)}
      </select>
    </>
  );
}

function SnoozedNote({ count: n, onShow }: { count: number; onShow: () => void }) {
  return (
    <p className="muted small" style={{ marginBottom: 0 }}>
      {plural(n, 'item')} snoozed.{' '}
      <button type="button" className={`always ${b.touch}`} onClick={onShow} style={{ padding: 0, background: 'none', border: 0, color: 'var(--accent)', cursor: 'pointer', font: 'inherit' }}>
        Bring {n === 1 ? 'it' : 'them'} back now
      </button>
    </p>
  );
}

type Approval = { key: string; kind: string; title: string; detail: string; link: string; since: string; amount: number | null };
type Inbox = Source<{ items: Approval[]; skipped: string[] }>;

const APPROVAL_LABELS: Record<string, string> = {
  leave: 'Leave', expense: 'Expense', bill: 'Bill', purchase_order: 'Purchase order', purchase_request: 'Purchase request',
  timesheet: 'Timesheet', job_request: 'Contractor', project_time: 'Project time',
  overtime: 'Overtime', staff_loan: 'Staff loan', quote_discount: 'Quote discount', contract: 'Contract',
  access_request: 'Access request', rota_claim: 'Rota shift', spend_request: 'Spend request', stock_change: 'Stock change', approval_chain: 'Approval chain'
};
const APPROVAL_ICONS: Record<string, string> = {
  leave: 'leave', expense: 'money', bill: 'invoice', purchase_order: 'item', purchase_request: 'inventory',
  timesheet: 'clock', job_request: 'workforce', project_time: 'projects',
  overtime: 'clock', staff_loan: 'money', quote_discount: 'quote', contract: 'docs',
  access_request: 'governance', rota_claim: 'scheduler', spend_request: 'finance', stock_change: 'inventory', approval_chain: 'check'
};

function useInbox(tenant: string): Inbox {
  const [source, setSource] = useState<Inbox>({ data: null, state: 'loading' });
  const [attempt, setAttempt] = useState(0);
  useEffect(() => {
    if (!tenant) return;
    let current = true;
    if (attempt) setSource({ data: null, state: 'loading' });
    rpc<any>('core', 'approvals_inbox')
      .then((data) => current && setSource({ data, state: 'ok' }))
      .catch(() => current && setSource({ data: null, state: 'error' }));
    return () => { current = false; };
  }, [tenant, attempt]);
  return { ...source, retry: () => setAttempt((n) => n + 1) };
}

const waited = (since: string) => {
  const days = Math.floor((Date.now() - new Date(since).getTime()) / 86400000);
  return days <= 0 ? 'Today' : days === 1 ? 'Waiting 1 day' : `Waiting ${days} days`;
};

function ApprovalRow({ item, marks }: { item: Approval; marks: Marks }) {
  const amount = item.amount !== null && item.amount !== undefined ? money(item.amount) : '';
  return (
    <li className="todo-row">
      <span className="todo-icon" aria-hidden="true"><Icon name={APPROVAL_ICONS[item.kind] || 'check'} size={16} /></span>
      <Link href={item.link} className="todo-text">
        <strong>{item.title}</strong>
        <span>{[APPROVAL_LABELS[item.kind], item.detail, amount].filter(Boolean).join(' · ')}</span>
      </Link>
      <span className="todo-meta">
        <WhyThis title={item.title} detail={item.detail} since={item.since} why={approvalWhy(item.kind)} />
        <ItemControls itemKey={item.key} title={item.title} marks={marks} />
        {item.since && <span className="chip">{waited(item.since)}</span>}
        <Link href={item.link} className="button ghost small todo-go">Decide<Icon name="arrow-right" size={14} /></Link>
      </span>
    </li>
  );
}

// One place for every decision waiting on you, from every app
function Approvals({ inbox, marks }: { inbox: Inbox; marks: Marks }) {
  const account = useAccount();
  if (inbox.state === 'error') {
    return (
      <section className="card todo" aria-labelledby="approvals-title">
        <h2 id="approvals-title">Waiting for your approval</h2>
        <ErrorNotice message="We couldn’t check what’s waiting for your approval just now." onRetry={inbox.retry} />
      </section>
    );
  }
  if (inbox.state !== 'ok' || !inbox.data) return null;
  const all = inbox.data.items || [];
  if (all.length === 0) return null;
  const shown = marks.arrange(all, (item) => item.key);
  const snoozed = all.filter((item) => marks.isSnoozed(item.key)).length;
  return (
    <section className="card todo" aria-labelledby="approvals-title">
      <div className="section-head">
        <div>
          <h2 id="approvals-title">Waiting for your approval</h2>
          <p className="muted">{account?.canEdit === false ? 'Leave, overtime and shift requests from your team, oldest first.' : 'Leave, expenses, bills, orders and timesheets from every app, oldest first.'}</p>
        </div>
        {shown.length > 0 && <span className="count-pill">{shown.length}</span>}
      </div>
      {shown.length > 0
        ? <ul className="todo-list">{shown.map((item) => <ApprovalRow key={item.key} item={item} marks={marks} />)}</ul>
        : <p className="muted">Everything here is snoozed for now.</p>}
      {snoozed > 0 && <SnoozedNote count={snoozed} onShow={() => marks.wakeAll(all.map((item) => item.key))} />}
      {inbox.data.skipped?.length > 0 && <p className="muted small">We couldn&apos;t check {inbox.data.skipped.join(', ')} just now.</p>}
    </section>
  );
}

// Focus: just the three things that matter most. Pinned first, then approvals, then the to-do list.
function FocusCard({ feed, inbox, marks, setup, tenant, onExit }: {
  feed: Source<Feed>; inbox: Inbox; marks: Marks; setup: ReturnType<typeof useSetup>; tenant: string; onExit: () => void;
}) {
  const done = tenant ? store.get<string[]>(doneKey(tenant, today()), []) : [];
  type Pick = { key: string; approval?: Approval; row?: Row };
  const picks: Pick[] = [
    ...(inbox.data?.items || []).map((approval) => ({ key: approval.key, approval })),
    ...todoRows(feed, setup).filter((row) => !done.includes(row.id)).map((row) => ({ key: `todo:${row.id}`, row }))
  ];
  const ordered = marks.arrange(picks, (pick) => pick.key);
  const top = ordered.slice(0, 3);
  const loading = feed.state === 'loading' || inbox.state === 'loading';
  const rest = ordered.length - top.length;

  return (
    <section className="card todo" aria-labelledby="focus-title">
      <div className="section-head">
        <div>
          <h2 id="focus-title">Your top 3</h2>
          <p className="muted">Pinned things first, then decisions people are waiting on, then the rest. Everything else is hidden until you leave focus.</p>
        </div>
        <button type="button" className="ghost small always" onClick={onExit}>Show everything</button>
      </div>
      {loading && <div className="todo-list" aria-busy="true">{[0, 1, 2].map((n) => <div className="todo-row" key={n}><Skeleton width="70%" height={13} /></div>)}</div>}
      {!loading && top.length === 0 && (
        <EmptyState tone="done" icon="inbox" compact title="Nothing needs you right now" line="Enjoy the quiet, or leave focus to see everything." />
      )}
      {!loading && top.length > 0 && (
        <ul className="todo-list">
          {top.map((pick) => (pick.approval
            ? <ApprovalRow key={pick.key} item={pick.approval} marks={marks} />
            : pick.row && (
              <li key={pick.key} className="todo-row">
                <span className="todo-icon" aria-hidden="true"><Icon name={KIND_ICONS[pick.row.kind] || 'sparkle'} size={16} /></span>
                <Link href={pick.row.link} className="todo-text"><strong>{pick.row.title}</strong><span>{pick.row.detail}</span></Link>
                <span className="todo-meta">
                  <WhyThis title={pick.row.title} detail={pick.row.detail} why={todoWhy(pick.row.kind)} />
                  <ItemControls itemKey={pick.key} title={pick.row.title} marks={marks} />
                  <Link href={pick.row.link} className="button ghost small todo-go">{pick.row.linkLabel}<Icon name="arrow-right" size={14} /></Link>
                </span>
              </li>
            )))}
        </ul>
      )}
      {!loading && rest > 0 && <p className="muted small">{plural(rest, 'more thing')} waiting after these.</p>}
    </section>
  );
}

function Ring({ done, total }: { done: number; total: number }) {
  const r = 18;
  const length = 2 * Math.PI * r;
  const part = total ? done / total : 0;
  return (
    <svg className="ring" viewBox="0 0 44 44" role="img" aria-label={`${done} of ${total} done`}>
      <circle className="ring-track" cx="22" cy="22" r={r} />
      <circle className="ring-fill" cx="22" cy="22" r={r} strokeDasharray={length} strokeDashoffset={length * (1 - part)} />
      <text x="22" y="26" textAnchor="middle">{done}/{total}</text>
    </svg>
  );
}

function GettingStarted({ tenant, setup }: { tenant: string; setup: ReturnType<typeof useSetup> }) {
  if (!tenant || setup.hidden || setup.loading || !setup.total) return null;
  if (setup.finished && !setup.justFinished) return null;

  if (setup.complete) {
    return (
      <section className="card setup-card is-complete" id="setup">
        <EmptyState
          tone="done"
          icon="party"
          compact
          title="You're all set"
          line="Every app is ready to go. This list won't show again."
        />
      </section>
    );
  }

  return (
    <section className="card setup-card" id="setup" aria-labelledby="setup-title">
      <div className="section-head">
        <div className="setup-title">
          <Ring done={setup.done} total={setup.total} />
          <div>
            <h2 id="setup-title">Getting started</h2>
            <p className="muted">A few steps to get the most from ErpJoy. Each one ticks itself when it&apos;s done.</p>
          </div>
        </div>
        <button type="button" className="ghost small always" onClick={() => hideSetup(tenant)}>Hide</button>
      </div>
      <ol className="steps">
        {setup.steps.map((step) => (
          <li key={step.key} className={`step ${step.done ? 'is-done' : ''}`}>
            <span className="step-mark" aria-hidden="true">{step.done ? <Icon name="check" size={14} strokeWidth={2.5} /> : null}</span>
            {step.done
              ? <span className="step-text"><strong>{step.title}</strong><span className="sr-only"> (done)</span></span>
              : (
                <Link href={step.href} className="step-text">
                  <strong>{step.title}</strong>
                  <span>{step.line}</span>
                </Link>
              )}
            {!step.done && <span className="chip">{step.minutes === 1 ? '1 minute' : `${step.minutes} minutes`}</span>}
          </li>
        ))}
      </ol>
    </section>
  );
}

function Spark({ values, label }: { values: number[]; label: string }) {
  if (values.length < 2 || values.every((value) => value === 0)) return null;
  const width = 96;
  const height = 32;
  const max = Math.max(...values);
  const min = Math.min(0, ...values);
  const span = max - min || 1;
  const x = (n: number) => (n / (values.length - 1)) * (width - 2) + 1;
  const y = (value: number) => height - 2 - ((value - min) / span) * (height - 6);
  const line = values.map((value, n) => `${n ? 'L' : 'M'}${x(n).toFixed(1)},${y(value).toFixed(1)}`).join(' ');
  const area = `${line} L${x(values.length - 1).toFixed(1)},${height} L${x(0).toFixed(1)},${height} Z`;
  return (
    <svg className="spark" viewBox={`0 0 ${width} ${height}`} role="img" aria-label={label} preserveAspectRatio="none">
      <path className="spark-area" d={area} />
      <path className="spark-line" d={line} />
      <circle className="spark-dot" cx={x(values.length - 1)} cy={y(values[values.length - 1])} r="2.5" />
    </svg>
  );
}

function PerfCard({ title, value, note, href, trend, delta, icon, fmt = count }: {
  title: string; value: string; note?: string; href: string; trend?: number[]; delta?: ReturnType<typeof change>; icon: string; fmt?: (n: number) => string;
}) {
  // The trend in words: what a keyboard or screen-reader user gets instead of the picture
  const hasTrend = !!trend && trend.length > 1 && trend.some((v) => v !== 0);
  const trendWords = hasTrend ? `12-month high ${fmt(Math.max(...trend!))}, last month ${fmt(trend![trend!.length - 2])}` : '';
  return (
    <Link href={href} className="perf-card">
      <span className="perf-icon" aria-hidden="true"><Icon name={icon} size={16} /></span>
      <span className="perf-body">
        <span className="perf-title">{title}</span>
        <span className="perf-value">{value}</span>
        {(delta || note) && (
          <span className="perf-note">
            {delta && !delta.flat && <span className={`delta ${delta.up ? 'is-up' : 'is-down'}`}>{delta.up ? '↑' : '↓'} {Math.abs(delta.percent)}%</span>}
            {delta && delta.flat && <span className="delta">No change</span>}
            {note && <span>{note}</span>}
          </span>
        )}
        {trendWords && <span className="perf-note muted">{trendWords}</span>}
      </span>
      {hasTrend && <Spark values={trend!} label={`${title} by month, oldest first: ${trend!.map(fmt).join(', ')}`} />}
      <Icon name="chevron-right" size={16} className="perf-chevron" />
    </Link>
  );
}

function Performance({ dashboard, away }: { dashboard: Source<any>; away: Source<any[]> }) {
  const data = dashboard.data;
  const trend = (key: string) => (data?.trend || []).map((row: any) => Number(row[key]) || 0);
  const out = away.data || [];

  return (
    <section className="perf" aria-labelledby="perf-title">
      <h2 id="perf-title" className="side-title">Business performance</h2>
      {dashboard.state === 'loading' && [0, 1, 2].map((n) => (
        <div className="perf-card is-skeleton" key={n}><Skeleton width={32} height={32} radius={8} /><span className="perf-body"><Skeleton width="50%" height={11} /><Skeleton width="70%" height={20} style={{ marginTop: 6 }} /></span></div>
      ))}
      {data && (
        <>
          <PerfCard
            title="Invoiced this month" icon="invoice" href="/dashboard/analytics"
            value={money(data.current.revenue, data.currency)}
            delta={change(data.current.revenue, data.previous.revenue)} note="vs last month"
            trend={trend('revenue')} fmt={(n) => compactMoney(n, data.currency)}
          />
          <PerfCard
            title="Money owed to you" icon="money" href="/dashboard/accounting/follow-ups"
            value={money(data.receivables.outstanding, data.currency)}
            note={Number(data.receivables.overdue_count) > 0
              ? `${money(data.receivables.overdue, data.currency)} overdue on ${plural(data.receivables.overdue_count, 'invoice')}`
              : 'Nothing overdue. Nice.'}
          />
          <PerfCard
            title="Open pipeline" icon="deal" href="/dashboard/crm/pipeline"
            value={money(data.pipeline.value, data.currency)}
            note={`${money(data.pipeline.weighted, data.currency)} likely to close`}
            trend={trend('won_value')} fmt={(n) => compactMoney(n, data.currency)}
          />
          {data.marketing?.upcoming && (
            <PerfCard
              title="Upcoming bookings" icon="scheduler" href="/dashboard/scheduler"
              value={count(data.marketing.upcoming.bookings)}
              note={`In the next 7 days · ${money(data.marketing.upcoming.value, data.currency)}`}
              trend={trend('bookings')}
            />
          )}
          <PerfCard
            title="Stock alerts" icon="inventory" href="/dashboard/inventory/reorder"
            value={count(data.stock.low)}
            note={Number(data.stock.low) ? 'Items low or out of stock' : 'All stocked up'}
          />
        </>
      )}
      {away.state === 'ok' && (
        <PerfCard
          title="People out today" icon="leave" href="/dashboard/hr/leave"
          value={count(new Set(out.map((row) => row.employee_id)).size)}
          note={out.length ? out.slice(0, 3).map((row) => row.name).join(', ') + (out.length > 3 ? ` and ${out.length - 3} more` : '') : 'Everyone is in'}
        />
      )}
      {dashboard.state === 'error' && <ErrorNotice message="We couldn’t load your numbers just now." onRetry={dashboard.retry} />}
    </section>
  );
}

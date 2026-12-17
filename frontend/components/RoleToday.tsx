import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { cachedGet } from '@/lib/cache';
import { compactMoney, count, plural } from '@/lib/format';
import { store } from '@/lib/ui';

// Today, seen through one role at a time. Same four zones for every role:
// one sentence, one north star, four vital signs, three things to do now.

type Lens = 'owner' | 'finance' | 'sales' | 'support' | 'people';

type Pulse = {
  money_visible: boolean; currency: string;
  cash?: number; sales_mtd?: number; sales_last_mtd?: number; profit_mtd?: number;
  receivable?: number; overdue?: number; overdue_count?: number;
  payables_14d?: number; payables_14d_count?: number; payables_late_count?: number;
  payroll_next_date?: string; payroll_next_net?: number;
  pipeline: number; pipeline_count: number; won_mtd: number; won_mtd_count: number;
  low_stock_count: number; tickets_open: number; tickets_unanswered: number; tickets_breached: number;
};
type Overdue = { totals: { overdue: number; very_late: number; owners: number; no_owner: number } };
type Leads = { open?: number; new?: number; unassigned?: number };

type Vital = { label: string; value: string; note: string; warn?: boolean };
type Act = { key: string; title: string; why: string; href: string; cta: string; warn?: boolean };
type View = { question: string; sentence: string; star: { label: string; value: string; note: string }; vitals: Vital[]; acts: Act[] };

const LENSES: { id: Lens; name: string; question: string }[] = [
  { id: 'owner', name: 'Owner', question: 'Am I winning, am I safe, what only I decide?' },
  { id: 'finance', name: 'Finance', question: 'Will we have the cash, and are the books right?' },
  { id: 'sales', name: 'Sales', question: 'Who do I talk to next?' },
  { id: 'support', name: 'Support', question: 'Is any client about to be let down?' },
  { id: 'people', name: 'People', question: 'Is everyone here, paid and supported?' }
];

const lensKey = (tenant: string) => `erpjoy.today.lens.v1:${tenant}`;

function useRead<T>(load: () => Promise<T>, tenant: string): T | null {
  const [data, setData] = useState<T | null>(null);
  useEffect(() => {
    if (!tenant) return;
    let live = true;
    load().then((d) => live && setData(d)).catch(() => live && setData(null));
    return () => { live = false; };
  }, [tenant]); // eslint-disable-line react-hooks/exhaustive-deps
  return data;
}

function buildView(lens: Lens, p: Pulse | null, o: Overdue | null, l: Leads | null, approvals: number): View {
  const m = (n?: number) => (p?.money_visible ? compactMoney(n || 0, p.currency) : '—');
  const late = o?.totals.overdue || 0;
  const leadsOpen = Number(l?.open || 0);
  const unassigned = Number(l?.unassigned || 0);
  const overdueInv = p?.overdue_count || 0;
  const breached = p?.tickets_breached || 0;
  const q = LENSES.find((x) => x.id === lens)!.question;

  // Worst problem first. Never "nothing needs you" while work is late.
  const problems: string[] = [];
  if (late) problems.push(`${plural(late, 'task')} ${late === 1 ? 'is' : 'are'} late`);
  if (unassigned) problems.push(`${plural(unassigned, 'lead')} ${unassigned === 1 ? 'has' : 'have'} no owner`);
  if (overdueInv) problems.push(`${plural(overdueInv, 'invoice')} overdue`);
  if (breached) problems.push(`${plural(breached, 'client')} past reply time`);
  if (approvals) problems.push(`${plural(approvals, 'approval')} waiting`);
  const lead = problems.length ? `${problems.slice(0, 2).join(' and ')}.` : 'Nothing is late.';
  const cashOk = (p?.cash || 0) >= 0;

  const overdueAct: Act = { key: 'late', title: `Clear ${plural(late, 'late task')}`, why: o && o.totals.owners === 1 ? 'They all sit with one person. Spread them or close them.' : 'Close, reassign or reschedule the oldest first.', href: '/dashboard/crm/tasks', cta: 'Triage', warn: true };
  const leadAct: Act = { key: 'lead', title: `Give ${plural(unassigned, 'lead')} an owner`, why: 'Leads answered fast win far more often.', href: '/dashboard/crm/leads', cta: 'Assign', warn: true };
  const approveAct: Act = { key: 'appr', title: `Decide ${plural(approvals, 'request')}`, why: 'People are waiting on you.', href: '/dashboard/today#approvals-title', cta: 'Decide' };

  if (lens === 'finance') return {
    question: q,
    sentence: overdueInv ? `${plural(overdueInv, 'invoice')} overdue (${m(p?.overdue)}). Chase them first.` : `Nothing is late to collect. ${cashOk ? 'Cash is above zero.' : 'Cash is below zero.'}`,
    star: { label: 'Cash today', value: m(p?.cash), note: p?.payroll_next_date ? `Payroll ${m(p.payroll_next_net)} on ${new Date(p.payroll_next_date).toLocaleDateString(undefined, { day: 'numeric', month: 'short' })}` : 'Across bank and cash accounts' },
    vitals: [
      { label: 'Owed to you', value: m(p?.receivable), note: `${count(overdueInv)} overdue`, warn: overdueInv > 0 },
      { label: 'You owe · 14 days', value: m(p?.payables_14d), note: plural(p?.payables_14d_count || 0, 'bill'), warn: (p?.payables_late_count || 0) > 0 },
      { label: 'Profit this month', value: m(p?.profit_mtd), note: 'Sales minus costs booked' },
      { label: 'Sales this month', value: m(p?.sales_mtd), note: `Last month by now ${m(p?.sales_last_mtd)}` }
    ],
    acts: [
      ...(overdueInv ? [{ key: 'chase', title: 'Chase overdue invoices', why: 'Oldest first. Each has a pay link.', href: '/dashboard/accounting', cta: 'Chase', warn: true }] : []),
      { key: 'bank', title: 'Match bank lines', why: 'Keeps cash and books in step.', href: '/dashboard/finance', cta: 'Open' },
      ...(approvals ? [approveAct] : [])
    ].slice(0, 3)
  };

  if (lens === 'sales') return {
    question: q,
    sentence: leadsOpen ? `${plural(leadsOpen, 'open lead')}${late ? ` and ${plural(late, 'late follow-up')}` : ''}. Start with the newest.` : 'No open leads. Add or import some to fill the pipeline.',
    star: { label: 'Won this month', value: m(p?.won_mtd), note: plural(p?.won_mtd_count || 0, 'deal') },
    vitals: [
      { label: 'Open leads', value: count(leadsOpen), note: `${count(l?.new)} new · ${count(unassigned)} unassigned`, warn: unassigned > 0 },
      { label: 'Late follow-ups', value: count(late), note: late ? `${count(o?.totals.very_late)} over a week` : 'All on time', warn: late > 0 },
      { label: 'Pipeline', value: m(p?.pipeline), note: plural(p?.pipeline_count || 0, 'open deal') },
      { label: 'Won this month', value: count(p?.won_mtd_count), note: 'deals' }
    ],
    acts: [
      { key: 'call', title: 'Call the newest leads', why: 'Fresh leads convert best.', href: '/dashboard/crm/leads', cta: 'Start' },
      ...(late ? [overdueAct] : []),
      { key: 'quote', title: 'Turn a warm lead into a quote', why: 'No quotes out today means no revenue next month.', href: '/dashboard/crm/quotes', cta: 'New quote' }
    ].slice(0, 3)
  };

  if (lens === 'support') return {
    question: q,
    sentence: breached ? `${plural(breached, 'client')} past your reply time. Answer them first.` : p?.tickets_unanswered ? `${plural(p.tickets_unanswered, 'client')} waiting for a first reply.` : 'No client is waiting. Set reply-time targets so breaches show early.',
    star: { label: 'Clients waiting', value: count(p?.tickets_unanswered), note: `${count(p?.tickets_open)} open tickets` },
    vitals: [
      { label: 'Past reply time', value: count(breached), note: 'Right now', warn: breached > 0 },
      { label: 'Open tickets', value: count(p?.tickets_open), note: 'All clients' },
      { label: 'Waiting first reply', value: count(p?.tickets_unanswered), note: 'Oldest first', warn: (p?.tickets_unanswered || 0) > 0 },
      { label: 'Stock running low', value: count(p?.low_stock_count), note: 'Parts and items', warn: (p?.low_stock_count || 0) > 0 }
    ],
    acts: [
      { key: 'tickets', title: breached ? 'Answer breached tickets' : 'Open the ticket queue', why: 'Oldest and most urgent first.', href: '/dashboard/chat/tickets', cta: 'Open', warn: breached > 0 },
      { key: 'sla', title: 'Set reply-time targets', why: 'Without a target, a breach can not be seen.', href: '/dashboard/chat/tickets', cta: 'Set' },
      ...(approvals ? [approveAct] : [])
    ].slice(0, 3)
  };

  if (lens === 'people') return {
    question: q,
    sentence: approvals ? `${plural(approvals, 'request')} waiting for you. Leave and expenses first.` : 'No requests waiting.',
    star: { label: 'Next payroll', value: p?.payroll_next_date ? new Date(p.payroll_next_date).toLocaleDateString(undefined, { day: 'numeric', month: 'short' }) : 'Not set', note: p?.payroll_next_date ? `${m(p.payroll_next_net)} net` : 'Add employees to start payroll' },
    vitals: [
      { label: 'Requests waiting', value: count(approvals), note: 'Leave, expenses, timesheets', warn: approvals > 0 },
      { label: 'Late tasks', value: count(late), note: o ? plural(o.totals.owners, 'person', 'people') : '—', warn: late > 0 },
      { label: 'Tasks with no owner', value: count(o?.totals.no_owner), note: 'Assign them' },
      { label: 'Payroll net', value: m(p?.payroll_next_net), note: 'Next run' }
    ],
    acts: [
      ...(approvals ? [approveAct] : []),
      { key: 'emp', title: 'Add or update employees', why: 'Leave, expenses and payroll start here.', href: '/dashboard/hr', cta: 'Open' },
      { key: 'invite', title: 'Invite a teammate', why: 'The right access for each person.', href: '/dashboard/team', cta: 'Invite' }
    ].slice(0, 3)
  };

  return {
    question: q,
    sentence: `${lead} ${cashOk ? 'Cash is safe.' : 'Cash is below zero.'}`,
    star: { label: 'Sales this month', value: m(p?.sales_mtd), note: `Last month by now ${m(p?.sales_last_mtd)}` },
    vitals: [
      { label: 'Cash', value: m(p?.cash), note: 'All accounts', warn: !cashOk },
      { label: 'Owed to you', value: m(p?.receivable), note: `${count(overdueInv)} overdue`, warn: overdueInv > 0 },
      { label: 'Late tasks', value: count(late), note: late ? `${count(o?.totals.very_late)} over a week` : 'All on time', warn: late > 0 },
      { label: 'Open leads', value: count(leadsOpen), note: `${count(unassigned)} with no owner`, warn: unassigned > 0 }
    ],
    acts: [
      ...(late ? [overdueAct] : []),
      ...(unassigned ? [leadAct] : []),
      ...(approvals ? [approveAct] : []),
      { key: 'pl', title: 'Check profit this month', why: `Profit so far ${m(p?.profit_mtd)}.`, href: '/dashboard/finance', cta: 'Open' }
    ].slice(0, 3)
  };
}

export default function RoleToday({ tenant, defaultLens = 'owner', approvals = 0 }: { tenant: string; defaultLens?: Lens; approvals?: number }) {
  const [lens, setLens] = useState<Lens>(defaultLens);
  useEffect(() => { if (tenant) setLens(store.get<Lens>(lensKey(tenant), defaultLens)); }, [tenant, defaultLens]);
  const pick = (next: Lens) => { setLens(next); store.set(lensKey(tenant), next); };

  const pulse = useRead<Pulse>(() => rpc<Pulse>('core', 'business_pulse'), tenant);
  const overdue = useRead<Overdue>(() => rpc<Overdue>('analytics', 'ot7240_overdue_tasks'), tenant);
  const leads = useRead<Leads>(() => cachedGet('/api/crm/leads/summary'), tenant);
  const v = buildView(lens, pulse, overdue, leads, approvals);
  const ink = (warn?: boolean) => (warn ? 'var(--warning-text, #B45309)' : 'inherit');

  return (
    <section aria-labelledby="role-today-title" style={{ display: 'flex', flexDirection: 'column', gap: 14, margin: '8px 0 20px' }}>
      <div role="group" aria-label="See Today as" style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
        {LENSES.map((x) => (
          <button key={x.id} type="button" aria-pressed={lens === x.id} onClick={() => pick(x.id)}
            className={`small always ${lens === x.id ? 'primary' : 'ghost'}`} style={{ minHeight: 40 }}>{x.name}</button>
        ))}
      </div>

      <div>
        <p className="eyebrow" style={{ margin: 0 }}>{v.question}</p>
        <h2 id="role-today-title" style={{ margin: '6px 0 0', fontSize: 26, lineHeight: 1.25, fontWeight: 600 }}>{v.sentence}</h2>
      </div>

      <div className="card" style={{ display: 'flex', flexWrap: 'wrap', gap: 16, alignItems: 'baseline', padding: '18px 20px' }}>
        <span className="muted" style={{ fontSize: 13 }}>North star · {v.star.label}</span>
        <strong style={{ fontSize: 34, fontVariantNumeric: 'tabular-nums' }}>{v.star.value}</strong>
        <span className="muted" style={{ fontSize: 13 }}>{v.star.note}</span>
      </div>

      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))', gap: 12 }}>
        {v.vitals.map((x) => (
          <div key={x.label} className="card" style={{ padding: 16 }}>
            <div className="muted" style={{ fontSize: 12 }}>{x.label}</div>
            <div style={{ fontSize: 24, fontWeight: 600, marginTop: 4, color: ink(x.warn), fontVariantNumeric: 'tabular-nums' }}>{x.value}</div>
            <div className="muted" style={{ fontSize: 12, marginTop: 2 }}>{x.note}</div>
          </div>
        ))}
      </div>

      {v.acts.length > 0 && (
        <div className="card" style={{ padding: 18 }}>
          <h3 style={{ margin: '0 0 4px', fontSize: 15 }}>Do now, biggest first</h3>
          <ul style={{ listStyle: 'none', margin: 0, padding: 0 }}>
            {v.acts.map((a) => (
              <li key={a.key} style={{ display: 'flex', flexWrap: 'wrap', gap: 12, alignItems: 'center', padding: '12px 0', borderTop: '1px solid var(--border, #ECECE8)' }}>
                <div style={{ flex: '1 1 240px', minWidth: 0 }}>
                  <strong style={{ color: ink(a.warn) }}>{a.title}</strong>
                  <div className="muted" style={{ fontSize: 13, marginTop: 2 }}>{a.why}</div>
                </div>
                <Link href={a.href} className="button small">{a.cta}</Link>
              </li>
            ))}
          </ul>
        </div>
      )}
    </section>
  );
}

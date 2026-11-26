// The autonomy ladder for every module. Each action an agent could take has a risk and a
// ceiling: the highest level it may ever reach, however good its record. Money out, people
// decisions, legal and access changes are capped low on purpose; routine drafting and data
// hygiene may go all the way. Levels are earned (see pages/dashboard/brain/autopilot.tsx) and
// every promotion needs a person's approval.

export type Level = 0 | 1 | 2 | 3 | 4 | 5;
export type Risk = 'low' | 'medium' | 'high' | 'critical';

export const LEVEL_INFO: Record<Level, { name: string; line: string; trust: number; decisions: number; streak: number }> = {
  0: { name: 'L0 · Off', line: 'The agent does nothing.', trust: 0, decisions: 0, streak: 0 },
  1: { name: 'L1 · Suggest', line: 'Drafts a proposal. A person approves each one.', trust: 0, decisions: 0, streak: 0 },
  2: { name: 'L2 · Batch approve', line: 'Groups similar proposals so one approval covers the batch.', trust: 75, decisions: 5, streak: 2 },
  3: { name: 'L3 · Auto within limit', line: 'Acts on its own under the safe limit. Anything bigger waits for you.', trust: 85, decisions: 10, streak: 3 },
  4: { name: 'L4 · Auto, then report', line: 'Acts on its own and reports daily. Undo stays open for 24 hours.', trust: 92, decisions: 25, streak: 8 },
  5: { name: 'L5 · Full autopilot', line: 'Runs end to end. Only exceptions reach a person.', trust: 97, decisions: 50, streak: 20 }
};

// Hard cap by risk, so no rule can push a dangerous action past it
export const RISK_CAP: Record<Risk, Level> = { low: 5, medium: 4, high: 3, critical: 1 };

export type Action = {
  id: string; name: string; risk: Risk; ceiling: Level; guard: string;
  // Live means a running agent exists today and its level comes from real decisions
  live?: 'collections' | 'purchasing' | 'banking' | 'triage' | 'bills' | 'expenses' | 'payroll' | 'credit' | 'stock' | 'chase' | 'renewals' | 'quotes' | 'season' | 'ship' | 'winback' | 'margin' | 'billcheck' | 'prepay' | 'markdown' | 'payready' | 'cashwatch' | 'close' | 'cash' | 'mfglate' | 'projburn' | 'fieldgaps' | 'bookings' | 'mktdeliver' | 'subsrisk' | 'socialreply' | 'shopship' | 'payband' | 'training' | 'contractors' | 'docchase' | 'grcdue' | 'einvfail' | 'accessrisk' | 'devices';
};
export type ModuleAutonomy = { key: string; name: string; path: string; actions: Action[] };

const a = (id: string, name: string, risk: Risk, ceiling: Level, guard: string, live?: Action['live']): Action =>
  ({ id, name, risk, ceiling: Math.min(ceiling, RISK_CAP[risk]) as Level, guard, live });

export const MODULES: ModuleAutonomy[] = [
  { key: 'accounting', name: 'Accounting', path: '/dashboard/accounting', actions: [
    a('ar.remind', 'Send overdue invoice reminders', 'low', 5, 'Stops at legal-notice step; max reminders per run', 'collections'),
    a('bank.match', 'Match bank lines to ledger entries', 'low', 5, 'Only one-to-one exact-amount matches within 7 days; unmatch any time', 'banking'),
    a('bill.capture', 'Turn read supplier bills into draft bills', 'low', 4, 'Drafts only; matched supplier, no duplicate, no tax to choose', 'bills'),
    a('close.checklist', 'Month-end close checklist and accruals', 'high', 3, 'Never posts to a closed period', 'close'),
    a('journal.post', 'Post journal entries', 'high', 2, 'Two-person approval above limit')
  ]},
  { key: 'finance', name: 'Finance', path: '/dashboard/finance', actions: [
    a('cash.forecast', 'Refresh 13-week cash forecast', 'low', 5, 'Read-only'),
    a('cash.alert', 'Alert on cash shortfall', 'low', 5, 'Notify only'),
    a('cash.idle', 'Propose placing spare cash', 'critical', 1, 'You place every order yourself', 'cash'),
    a('pay.run', 'Prepare supplier payment run', 'critical', 1, 'Money out: always a person')
  ]},
  { key: 'inventory', name: 'Inventory', path: '/dashboard/inventory', actions: [
    a('cash.shortfall', 'Warn before cash runs short', 'medium', 3, '13-week forecast; chases overdue invoices, moves discount-free bills past the low week in the forecast; never moves money', 'cashwatch'),
    a('bill.hold', 'Hold suspicious bills before payment', 'medium', 3, 'Duplicates, bank changes, spikes, new suppliers, rushed terms; only holds, a person releases', 'billcheck'),
    a('po.reorder', 'Draft reorder purchase orders', 'medium', 4, 'Spend limit per run; last price paid', 'purchasing'),
    a('stock.adjust', 'Fix stock counts after cycle count', 'medium', 3, 'Variance under 2% only'),
    a('stock.markdown', 'Mark down slow stock', 'medium', 3, 'Over six months of cover; 10-30% by how slow; never below cost plus 10% or a price-book floor', 'markdown'),
    a('stock.transfer', 'Rebalance stock between locations', 'medium', 4, 'Tops up locations under 7 days of cover to 14; source keeps 14 days and the main location its reorder level', 'stock'),
    a('season.buy', 'Buy ahead of busy months', 'medium', 3, 'Seasonal forecast from your sales history; covers lead time plus a month; makes purchase requests, not orders', 'season'),
    a('ship.late', 'Warn customers about late orders', 'low', 3, 'Learns your shipping pace; names the hold-up; drafts the heads-up, you send it; once every 3 days per order', 'ship')
  ]},
  { key: 'procurement', name: 'Procurement', path: '/dashboard/accounting/purchase-orders', actions: [
    a('rfq.send', 'Send requests for quote to suppliers', 'low', 4, 'Approved supplier list only'),
    a('po.approve', 'Approve purchase orders', 'high', 3, 'Within budget line and safe limit'),
    a('po.chase', 'Chase late supplier deliveries', 'low', 3, 'Drafts the email; you send it from your own mail; once every 3 days per order', 'chase'),
    a('supplier.onboard', 'Onboard a new supplier', 'high', 2, 'Bank details verified by a person')
  ]},
  { key: 'crm', name: 'CRM', path: '/dashboard/crm', actions: [
    a('lead.score', 'Score and route new leads', 'low', 5, 'Reversible'),
    a('deal.followup', 'Send follow-up emails on stale deals', 'low', 4, 'Your templates; max 1 per contact per week'),
    a('record.dedupe', 'Merge duplicate contacts', 'medium', 4, 'Undo kept for 30 days')
  ]},
  { key: 'discovery', name: 'Discovery', path: '/dashboard/discovery', actions: [
    a('prospect.find', 'Find prospects matching your ideal customer', 'low', 5, 'Research only'),
    a('prospect.outreach', 'Send first outreach', 'medium', 3, 'Daily cap; opt-out honoured')
  ]},
  { key: 'chat', name: 'Chat', path: '/dashboard/chat', actions: [
    a('ticket.triage', 'Set priority, type and team on new tickets', 'low', 5, 'Saved through the normal ticket path; skipped if a person changed it first', 'triage'),
    a('ticket.reply', 'Answer common questions', 'medium', 4, 'From your help articles only; hands off on anger or refunds'),
    a('refund.issue', 'Issue refunds', 'critical', 1, 'Money out: always a person')
  ]},
  { key: 'social', name: 'Social', path: '/dashboard/social', actions: [
    a('post.draft', 'Draft posts from your calendar', 'low', 5, 'Drafts only'),
    a('post.publish', 'Publish scheduled posts', 'medium', 3, 'Brand-safety check first'),
    a('comment.reply', 'Reply to comments', 'medium', 3, 'Never on complaints')
  ]},
  { key: 'marketing', name: 'Marketing', path: '/dashboard/marketing', actions: [
    a('segment.build', 'Build audience segments', 'low', 5, 'Read-only'),
    a('campaign.send', 'Send email campaigns', 'high', 2, 'Test send and consent check'),
    a('budget.shift', 'Shift ad budget between channels', 'high', 3, 'Max 15% per day')
  ]},
  { key: 'shop', name: 'Shop / E-commerce', path: '/dashboard/shop', actions: [
    a('order.fulfil', 'Release paid orders to fulfilment', 'low', 5, 'Fraud score under threshold'),
    a('price.update', 'Adjust prices', 'high', 3, 'Within your min and max margin'),
    a('order.cancel', 'Cancel risky orders', 'high', 2, 'Customer notified')
  ]},
  { key: 'subscriptions', name: 'Subscriptions', path: '/dashboard/subscriptions', actions: [
    a('dunning.retry', 'Retry failed card payments', 'low', 5, 'Smart retry schedule'),
    a('churn.save', 'Offer save discounts to churning customers', 'medium', 3, 'Your discount table only')
  ]},
  { key: 'revenue', name: 'Revenue', path: '/dashboard/revenue', actions: [
    a('rev.recognise', 'Schedule revenue recognition', 'high', 3, 'Your policy; auditor trail kept'),
    a('quote.approve', 'Approve quotes and discounts', 'high', 3, 'Discount under your cap'),
    a('customer.winback', 'Check in with customers going quiet', 'low', 3, 'Each customer’s own order rhythm; drafts the email, you send it; once every 14 days per customer', 'winback'),
    a('price.margin', 'Fix margin leaks', 'medium', 3, 'Below cost, under agreed price, or under your floor; only raises an item price nobody changed since', 'margin'),
    a('invoice.prereminder', 'Remind customers likely to pay late, before due', 'low', 3, 'Behind, usually late, slowing or unusually large; drafts it, you send it; once a week per invoice', 'prepay'),
    a('quote.followup', 'Follow up quotes going cold', 'low', 3, 'Learns your acceptance pace; drafts the email, you send it; once every 3 days per quote', 'quotes'),
    a('order.credit', 'Credit-check and invoice sales orders', 'medium', 3, 'Within credit limit (set or learned), nothing over 30 days late; invoiced as you', 'credit')
  ]},
  { key: 'spend', name: 'Spend', path: '/dashboard/spend', actions: [
    a('expense.check', 'Check expense claims against policy', 'low', 5, 'Flags only'),
    a('expense.approve', 'Approve in-policy expense claims', 'medium', 4, 'Only claims passing every policy, receipt, duplicate and usual-amount check; approved as you through the normal manager rules', 'expenses'),
    a('card.freeze', 'Freeze a card on suspected fraud', 'medium', 4, 'Owner told at once; one-click unfreeze')
  ]},
  { key: 'travel', name: 'Travel', path: '/dashboard/travel', actions: [
    a('trip.book', 'Book in-policy travel', 'medium', 3, 'Policy class and price cap')
  ]},
  { key: 'tax', name: 'Tax', path: '/dashboard/accounting/taxes', actions: [
    a('tax.code', 'Apply tax codes to transactions', 'medium', 4, 'Country rules pack; low-confidence goes to you'),
    a('tax.file', 'File tax returns', 'critical', 1, 'Legal filing: always a person')
  ]},
  { key: 'hr', name: 'HR', path: '/dashboard/hr', actions: [
    a('leave.approve', 'Approve leave within balance', 'low', 4, 'Team cover rule respected'),
    a('onboard.tasks', 'Run new-starter checklist', 'low', 5, 'Tasks only'),
    a('hr.decision', 'Performance or termination actions', 'critical', 1, 'People decisions: always a person')
  ]},
  { key: 'workforce', name: 'Hiring', path: '/dashboard/workforce', actions: [
    a('cv.screen', 'Screen and rank applicants', 'high', 2, 'Bias check; a person decides every reject'),
    a('interview.schedule', 'Schedule interviews', 'low', 5, 'Calendars only')
  ]},
  { key: 'compensation', name: 'Compensation', path: '/dashboard/compensation', actions: [
    a('payroll.ready', 'Check payroll before the pay run', 'low', 3, 'Missing profiles, leave clashes, missing check-outs, overtime; only approves complete hours', 'payready'),
    a('payroll.prepare', 'Check and approve the payroll run', 'high', 2, 'Any pay swing over 20%, run swing over 15%, missing person, leaver, duplicate or missing IBAN keeps it a draft; approved as you', 'payroll'),
    a('payroll.submit', 'Submit payroll', 'critical', 1, 'Money out: always a person')
  ]},
  { key: 'projects', name: 'Projects', path: '/dashboard/projects', actions: [
    a('task.assign', 'Assign tasks by skill and load', 'low', 5, 'Reversible'),
    a('time.invoice', 'Turn approved time into invoices', 'medium', 4, 'Client rate card only')
  ]},
  { key: 'field', name: 'Field service', path: '/dashboard/field', actions: [
    a('job.dispatch', 'Dispatch jobs to nearest technician', 'low', 5, 'Skill and shift match'),
    a('route.optimise', 'Re-route the day', 'low', 5, 'Customer windows kept')
  ]},
  { key: 'manufacturing', name: 'Manufacturing', path: '/dashboard/manufacturing', actions: [
    a('mo.plan', 'Plan manufacturing orders from demand', 'medium', 4, 'Capacity check'),
    a('quality.hold', 'Put failed batches on hold', 'medium', 4, 'Release always a person')
  ]},
  { key: 'iot', name: 'Devices', path: '/dashboard/iot', actions: [
    a('device.alert', 'Raise maintenance tickets from sensor alerts', 'low', 5, 'Dedupe within 1 hour'),
    a('device.shutdown', 'Shut down a device on danger reading', 'high', 3, 'Safety thresholds you set')
  ]},
  { key: 'scheduler', name: 'Scheduler', path: '/dashboard/scheduler', actions: [
    a('meeting.book', 'Book and move meetings', 'low', 5, 'Working hours kept')
  ]},
  { key: 'docs', name: 'Documents', path: '/dashboard/docs', actions: [
    a('doc.file', 'Classify and file documents', 'low', 5, 'Reversible'),
    a('contract.redline', 'Redline contracts against your playbook', 'high', 2, 'Signing always a person')
  ]},
  { key: 'contracts', name: 'Contracts', path: '/dashboard/revenue', actions: [
    a('renewal.remind', 'Remind before renewals and notice dates', 'low', 5, 'Notify only'),
    a('renewal.decide', 'Recommend renew, renegotiate or end', 'medium', 3, 'From delivery, spend and payment history; you approve; emails sent from your own mail', 'renewals'),
    a('contract.sign', 'Sign contracts', 'critical', 1, 'Legal: always a person')
  ]},
  { key: 'analytics', name: 'Analytics', path: '/dashboard/analytics', actions: [
    a('anomaly.flag', 'Flag anomalies in any metric', 'low', 5, 'Read-only'),
    a('report.send', 'Send scheduled reports', 'low', 5, 'Recipients you chose')
  ]},
  { key: 'integrations', name: 'Integrations', path: '/dashboard/integrations', actions: [
    a('sync.repair', 'Retry and repair failed syncs', 'low', 5, 'Idempotent retries only')
  ]},
  { key: 'compliance', name: 'Compliance & Audit', path: '/dashboard/governance/compliance', actions: [
    a('control.test', 'Test controls continuously', 'low', 5, 'Evidence saved'),
    a('sanction.screen', 'Screen customers and suppliers on sanction lists', 'medium', 4, 'Matches block and go to a person')
  ]},
  { key: 'access', name: 'Access & Security', path: '/dashboard/access', actions: [
    a('access.review', 'Flag unused or risky access', 'low', 5, 'Flags only'),
    a('access.revoke', 'Lock an account on attack signals', 'high', 3, 'Owner told at once'),
    a('access.grant', 'Grant permissions', 'critical', 1, 'Access: always a person')
  ]},
  { key: 'sustainability', name: 'Sustainability', path: '/dashboard/governance/esg', actions: [
    a('carbon.calc', 'Calculate emissions from spend and travel', 'low', 5, 'Method shown')
  ]}
];

export const ALL_ACTIONS = MODULES.flatMap((m) => m.actions.map((x) => ({ ...x, module: m.name })));

// The level an agent has earned from its record, never above its ceiling
export function earnedLevel(ceiling: Level, trust: number | null, decisions: number, streak: number): Level {
  let lv: Level = 1;
  for (const l of [2, 3, 4, 5] as Level[]) {
    const r = LEVEL_INFO[l];
    if ((trust ?? 0) >= r.trust && decisions >= r.decisions && streak >= r.streak) lv = l;
  }
  return Math.min(lv, ceiling) as Level;
}

// Accounts receivable: a rule-based customer credit score and a ranked collections queue.
// Pure functions, no database and no AI. Every number comes from a rule written below, and each
// result carries plain-English reasons so people can see why.

const DAY_MS = 24 * 60 * 60 * 1000;
const HISTORY_DAYS = 365;

// Score rules: start at 100 and take points off
const MAX_LATE_DAYS_PENALTY = 30; // 0.75 points per average day late, up to 30
const LATE_DAYS_WEIGHT = 0.75;
const LATE_SHARE_PENALTY = 20; // share of paid invoices that were late x 20
const OVER_LIMIT_PENALTY = 25; // overdue / credit limit x 25, up to 25
const NO_LIMIT_OVERDUE_PENALTY = 20; // with no limit: overdue / open balance x 20
const NEW_CUSTOMER_PENALTY = 10; // under 90 days
const YOUNG_CUSTOMER_PENALTY = 5; // under a year
const DISPUTE_PENALTY = 5; // per open or recent dispute, up to 15
const MAX_DISPUTE_PENALTY = 15;
// With no paid invoices yet we assume a little late, like the existing chase list does
const NEUTRAL_DAYS_LATE = 15;
const NEUTRAL_LATE_SHARE = 0.5;

const BANDS = [
  { band: 'A', min: 85, limitMonths: 3 },
  { band: 'B', min: 70, limitMonths: 2 },
  { band: 'C', min: 55, limitMonths: 1.5 },
  { band: 'D', min: 40, limitMonths: 1 },
  { band: 'E', min: -Infinity, limitMonths: 0 },
];

// Share of an overdue balance treated as at risk, by how late it is
const DAY_BUCKETS = [
  { over: 180, factor: 1 },
  { over: 90, factor: 0.75 },
  { over: 60, factor: 0.5 },
  { over: 30, factor: 0.25 },
  { over: 0, factor: 0.1 },
];
const MIN_RISK = 0.1;

const round2 = (value) => Math.round(value * 100) / 100;
const toDay = (value) => {
  if (!value) return null;
  const time = Date.parse(String(value).slice(0, 10));
  return Number.isFinite(time) ? Math.floor(time / DAY_MS) : null;
};
const num = (value) => {
  const number = Number(value);
  return Number.isFinite(number) ? number : 0;
};
const plural = (count, word) => `${count} ${word}${count === 1 ? '' : 's'}`;
const money = (value) => round2(value).toFixed(2);

const bandFor = (score) => BANDS.find((entry) => score >= entry.min).band;

const daysFactor = (days) => {
  if (!(days > 0)) return 0;
  return DAY_BUCKETS.find((bucket) => days > bucket.over).factor;
};

const isOpen = (invoice) => invoice.status !== 'void' && invoice.status !== 'paid' && num(invoice.balance) > 0.004;

const paymentMetrics = (invoices, today) => {
  const paid = invoices.filter((invoice) => invoice.status === 'paid' && toDay(invoice.paidAt) !== null
    && today - toDay(invoice.paidAt) <= HISTORY_DAYS);
  const lateness = paid.map((invoice) => Math.max(0, toDay(invoice.paidAt) - (toDay(invoice.dueDate) ?? toDay(invoice.invoiceDate) ?? toDay(invoice.paidAt))));
  const lateCount = lateness.filter((days) => days > 0).length;
  return {
    paidCount: paid.length,
    avgDaysLate: paid.length ? round2(lateness.reduce((sum, days) => sum + days, 0) / paid.length) : null,
    lateShare: paid.length ? round2(lateCount / paid.length) : null,
  };
};

const balanceMetrics = (invoices, today) => {
  const open = invoices.filter(isOpen);
  const overdue = open.filter((invoice) => !invoice.disputed && today > (toDay(invoice.dueDate) ?? toDay(invoice.invoiceDate) ?? today));
  return {
    openBalance: round2(open.reduce((sum, invoice) => sum + num(invoice.balance), 0)),
    overdueBalance: round2(overdue.reduce((sum, invoice) => sum + num(invoice.balance), 0)),
  };
};

const tenureDays = (invoices, firstSeen, today) => {
  const days = [toDay(firstSeen), ...invoices.filter((invoice) => invoice.status !== 'void').map((invoice) => toDay(invoice.invoiceDate))]
    .filter((day) => day !== null);
  return days.length ? Math.max(0, today - Math.min(...days)) : 0;
};

const latenessPenalty = (metrics, reasons) => {
  if (!metrics.paidCount) {
    reasons.push('No payment history yet, so we assume a little late');
    return Math.min(MAX_LATE_DAYS_PENALTY, NEUTRAL_DAYS_LATE * LATE_DAYS_WEIGHT) + NEUTRAL_LATE_SHARE * LATE_SHARE_PENALTY;
  }
  if (metrics.lateShare === 0) reasons.push('Pays on time');
  else reasons.push(`Pays ${metrics.avgDaysLate} days late on average; ${Math.round(metrics.lateShare * 100)}% of ${plural(metrics.paidCount, 'paid invoice')} were late`);
  return Math.min(MAX_LATE_DAYS_PENALTY, metrics.avgDaysLate * LATE_DAYS_WEIGHT) + metrics.lateShare * LATE_SHARE_PENALTY;
};

const exposurePenalty = ({ openBalance, overdueBalance }, creditLimit, reasons) => {
  const limit = num(creditLimit);
  if (limit > 0) {
    if (openBalance > limit) reasons.push(`Over credit limit by ${money(openBalance - limit)}`);
    if (overdueBalance > 0) reasons.push(`${money(overdueBalance)} overdue, ${Math.round((overdueBalance / limit) * 100)}% of the credit limit`);
    return Math.min(OVER_LIMIT_PENALTY, (overdueBalance / limit) * OVER_LIMIT_PENALTY);
  }
  reasons.push('No credit limit set');
  if (overdueBalance <= 0 || openBalance <= 0) return 0;
  reasons.push(`${money(overdueBalance)} overdue of ${money(openBalance)} owed`);
  return (overdueBalance / openBalance) * NO_LIMIT_OVERDUE_PENALTY;
};

const tenurePenalty = (days, reasons) => {
  if (days < 90) {
    reasons.push('Customer for under 90 days');
    return NEW_CUSTOMER_PENALTY;
  }
  if (days < 365) {
    reasons.push('Customer for under a year');
    return YOUNG_CUSTOMER_PENALTY;
  }
  return 0;
};

const disputePenalty = (count, reasons) => {
  if (!(count > 0)) return 0;
  reasons.push(`${plural(count, 'dispute')} in the last year`);
  return Math.min(MAX_DISPUTE_PENALTY, count * DISPUTE_PENALTY);
};

// Monthly billing over the last year (or the customer's life, if shorter) times the band's months
const suggestLimit = (invoices, band, tenure, today, reasons) => {
  const months = BANDS.find((entry) => entry.band === band).limitMonths;
  const billed = invoices
    .filter((invoice) => invoice.status !== 'void' && toDay(invoice.invoiceDate) !== null && today - toDay(invoice.invoiceDate) <= HISTORY_DAYS)
    .reduce((sum, invoice) => sum + num(invoice.amount), 0);
  const monthsSeen = Math.min(12, Math.max(1, Math.round(tenure / 30)));
  const limit = billed > 0 ? Math.floor(((billed / monthsSeen) * months) / 10) * 10 : 0;
  if (months === 0) reasons.push('Suggest cash or payment up front until they catch up');
  else if (limit === 0) reasons.push('Suggest cash or a small trial limit until they have a track record');
  else reasons.push(`Suggested limit is ${months} month${months === 1 ? '' : 's'} of their usual billing`);
  return limit;
};

/**
 * Score one customer 0-100 from payment history.
 * input: { asOf: 'YYYY-MM-DD', creditLimit, disputeCount, firstSeen?,
 *          invoices: [{ id, invoiceNumber, invoiceDate, dueDate, paidAt, status, amount, balance, disputed }] }
 * Amounts are in the company's own currency.
 */
const scoreCustomer = ({ asOf, creditLimit = null, invoices = [], disputeCount = 0, firstSeen = null }) => {
  const today = toDay(asOf);
  const reasons = [];
  const payments = paymentMetrics(invoices, today);
  const balances = balanceMetrics(invoices, today);
  const tenure = tenureDays(invoices, firstSeen, today);

  const penalty = latenessPenalty(payments, reasons)
    + exposurePenalty(balances, creditLimit, reasons)
    + tenurePenalty(tenure, reasons)
    + disputePenalty(num(disputeCount), reasons);
  const raw = Math.max(0, Math.min(100, 100 - penalty));
  const score = Math.round(raw);
  const band = bandFor(raw);
  const suggestedLimit = suggestLimit(invoices, band, tenure, today, reasons);

  return {
    score,
    band,
    suggestedLimit,
    reasons,
    metrics: { ...payments, ...balances, tenureDays: tenure, disputeCount: num(disputeCount), creditLimit: num(creditLimit) > 0 ? num(creditLimit) : null },
  };
};

const nextAction = (days, customer) => {
  const band = customer?.band || null;
  const limit = num(customer?.creditLimit);
  const overLimit = limit > 0 && num(customer?.openBalance) > limit;
  const risky = band === 'D' || band === 'E' || !customer;
  if (days > 90 || ((band === 'E' || !customer) && days > 60)) return 'escalate';
  if (days > 60 || (overLimit && days > 30) || (risky && days > 30)) return 'stop_supply';
  if (days > 30 || risky) return 'call';
  return 'reminder';
};

const ACTION_REASONS = {
  escalate: 'Hand to a manager or collections agency',
  stop_supply: 'Hold new orders until this is paid',
  call: 'Phone the customer',
  reminder: 'Send a polite reminder',
};

const queueItem = (invoice, customer, today) => {
  const days = today - (toDay(invoice.dueDate) ?? today);
  const risk = customer ? Math.max(MIN_RISK, (100 - num(customer.score)) / 100) : 1;
  const balance = round2(num(invoice.balance));
  const action = nextAction(days, customer);
  const reasons = [`${plural(days, 'day')} overdue`];
  if (customer) reasons.push(`Customer band ${customer.band} (score ${customer.score})`);
  else reasons.push('No credit score for this customer');
  if (num(customer?.creditLimit) > 0 && num(customer?.openBalance) > num(customer.creditLimit)) reasons.push('Customer is over their credit limit');
  reasons.push(ACTION_REASONS[action]);
  return {
    invoiceId: invoice.id,
    invoiceNumber: invoice.invoiceNumber || null,
    customerId: invoice.customerId,
    customerName: customer?.name || null,
    band: customer?.band || null,
    score: customer ? customer.score : null,
    dueDate: invoice.dueDate,
    daysOverdue: days,
    balance,
    daysFactor: daysFactor(days),
    risk: round2(risk),
    valueAtRisk: round2(balance * daysFactor(days) * risk),
    action,
    reasons,
  };
};

const byPriority = (a, b) => b.valueAtRisk - a.valueAtRisk
  || b.balance - a.balance
  || b.daysOverdue - a.daysOverdue
  || String(a.invoiceNumber || a.invoiceId).localeCompare(String(b.invoiceNumber || b.invoiceId));

/**
 * Rank overdue invoices by value at risk = balance x days-overdue factor x customer risk.
 * customers: [{ customerId, name, score, band, creditLimit, openBalance }]
 * invoices:  [{ id, invoiceNumber, customerId, dueDate, balance, disputed }] (open invoices)
 * Disputed invoices are listed apart; they are not chased until the dispute is settled.
 */
const buildCollectionsQueue = ({ asOf, customers = [], invoices = [] }) => {
  const today = toDay(asOf);
  const customerById = new Map(customers.map((customer) => [customer.customerId, customer]));
  const overdue = invoices.filter((invoice) => num(invoice.balance) > 0.004 && today > (toDay(invoice.dueDate) ?? today));

  const items = overdue.filter((invoice) => !invoice.disputed)
    .map((invoice) => queueItem(invoice, customerById.get(invoice.customerId), today))
    .sort(byPriority);
  const disputed = overdue.filter((invoice) => invoice.disputed)
    .map((invoice) => ({ invoiceId: invoice.id, invoiceNumber: invoice.invoiceNumber || null, customerId: invoice.customerId,
      balance: round2(num(invoice.balance)), daysOverdue: today - toDay(invoice.dueDate), action: 'resolve_dispute' }));

  return {
    items,
    disputed,
    totals: {
      invoices: items.length,
      overdue: round2(items.reduce((sum, item) => sum + item.balance, 0)),
      valueAtRisk: round2(items.reduce((sum, item) => sum + item.valueAtRisk, 0)),
    },
  };
};

module.exports = { scoreCustomer, buildCollectionsQueue, bandFor, daysFactor, nextAction, ACTIONS: Object.keys(ACTION_REASONS) };

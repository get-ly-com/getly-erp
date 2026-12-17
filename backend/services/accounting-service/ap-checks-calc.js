// Accounts payable checks (pure functions, no database).
//   findDuplicates     suspected duplicate supplier invoices, scored 0-100 with the reasons, same supplier only.
//   planEarlyPayments  which open bills to pay early to take their discount, given the cash available.
// The route file (./ap-checks.js) loads bills and terms and stores reviews; the rules live here.

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;
const DAY_MS = 86400000;
const DEFAULT_WINDOW_DAYS = 7;
const FUZZY_THRESHOLD = 0.8;
const AMOUNT_TOLERANCE = 0.005;

// Score per rule; higher means more likely a real duplicate.
const SCORES = {
  exact: 100,
  same_number: 90,
  same_number_ignoring_zeros: 85,
  similar_number_same_amount: 70, // plus up to 20 for how alike the numbers are
  same_amount_within_window: 60,
};

const DECISION_MESSAGES = {
  pay_early: 'Pay early to take the discount',
  skip_invalid_bill: 'Bill has no id, a bad amount or a bad bill date',
  skip_no_discount: 'No early-payment discount on this bill',
  skip_invalid_terms: 'Payment terms could not be read (expected e.g. "2/10 net 30")',
  skip_window_closed: 'The discount window has already closed',
  skip_below_hurdle: 'The annualised return is below the minimum rate',
  skip_not_enough_cash: 'Not enough cash left after higher-return bills',
};

const round2 = (value) => Math.round((value + Number.EPSILON) * 100) / 100;

const toDay = (value) => {
  if (!ISO_DATE.test(value || '')) return null;
  const ms = Date.parse(`${value}T00:00:00Z`);
  return Number.isNaN(ms) ? null : ms;
};

const addDays = (isoDate, days) => new Date(toDay(isoDate) + days * DAY_MS).toISOString().slice(0, 10);

// ---------- invoice numbers ----------

const normaliseInvoiceNumber = (value) => (value === null || value === undefined ? '' : String(value))
  .toLowerCase()
  .replace(/[^a-z0-9]/g, '');

// "inv0001" and "inv1" become the same key
const stripLeadingZeros = (normalised) => normalised.replace(/(^|[^0-9])0+(?=[0-9])/g, '$1');

const levenshtein = (a, b) => {
  let previous = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i += 1) {
    const current = [i];
    for (let j = 1; j <= b.length; j += 1) {
      const cost = a[i - 1] === b[j - 1] ? 0 : 1;
      current.push(Math.min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost));
    }
    previous = current;
  }
  return previous[b.length];
};

// 1 means equal, 0 means nothing in common (or one side empty)
const similarity = (a, b) => {
  if (!a || !b) return 0;
  if (a === b) return 1;
  return 1 - levenshtein(a, b) / Math.max(a.length, b.length);
};

const pairKey = (idA, idB) => [String(idA), String(idB)].sort().join('|');

// ---------- duplicates ----------

const cleanInvoice = (row, index) => {
  const id = row && row.id !== undefined && row.id !== null ? String(row.id) : '';
  const supplierId = row && row.supplierId !== undefined && row.supplierId !== null ? String(row.supplierId) : '';
  const amount = typeof row?.amount === 'string' && row.amount.trim() === '' ? NaN : Number(row?.amount);
  if (!id || !supplierId || !Number.isFinite(amount)) return { error: { index, id: id || null, reason: 'Needs id, supplier and a numeric amount' } };
  const number = normaliseInvoiceNumber(row.invoiceNumber);
  return {
    invoice: {
      id,
      supplierId,
      invoiceNumber: row.invoiceNumber ?? null,
      amount,
      date: toDay(row.date) === null ? null : row.date,
      status: row.status || null,
      number,
      numberNoZeros: stripLeadingZeros(number),
      index,
    },
  };
};

const comparePair = (a, b, windowDays) => {
  const sameAmount = Math.abs(a.amount - b.amount) < AMOUNT_TOLERANCE;
  const days = a.date && b.date ? Math.abs(toDay(a.date) - toDay(b.date)) / DAY_MS : null;
  const reasons = ['Same supplier'];
  if (sameAmount) reasons.push(`Same amount (${round2(a.amount)})`);
  if (days !== null) reasons.push(`Dated ${days} days apart`);

  let rule = null;
  let score = 0;
  if (a.number && a.number === b.number) {
    rule = sameAmount ? 'exact' : 'same_number';
    score = SCORES[rule];
    reasons.splice(1, 0, `Same invoice number once case and punctuation are ignored (${a.invoiceNumber} / ${b.invoiceNumber})`);
  } else if (a.numberNoZeros && a.numberNoZeros === b.numberNoZeros) {
    rule = 'same_number_ignoring_zeros';
    score = SCORES[rule] + (sameAmount ? 10 : 0);
    reasons.splice(1, 0, `Same invoice number once leading zeros are ignored (${a.invoiceNumber} / ${b.invoiceNumber})`);
  } else {
    const alike = similarity(a.number, b.number);
    if (sameAmount && alike >= FUZZY_THRESHOLD) {
      rule = 'similar_number_same_amount';
      score = SCORES[rule] + Math.round((alike - FUZZY_THRESHOLD) / (1 - FUZZY_THRESHOLD) * 20);
      reasons.splice(1, 0, `Invoice numbers ${Math.round(alike * 100)}% alike (${a.invoiceNumber} / ${b.invoiceNumber})`);
    } else if (sameAmount && days !== null && days <= windowDays) {
      rule = 'same_amount_within_window';
      score = SCORES[rule];
      reasons.push(`Within the ${windowDays}-day window`);
    }
  }
  if (!rule) return null;
  const brief = (x) => ({ id: x.id, invoiceNumber: x.invoiceNumber, amount: x.amount, date: x.date });
  return { key: pairKey(a.id, b.id), a: brief(a), b: brief(b), score: Math.min(score, 100), rule, reasons };
};

const findDuplicates = (invoices, options = {}) => {
  const windowDays = options.windowDays === undefined ? DEFAULT_WINDOW_DAYS : Number(options.windowDays);
  if (!Number.isInteger(windowDays) || windowDays < 0 || windowDays > 365) throw new Error('Window days must be a whole number from 0 to 365');

  const skipped = [];
  const seen = new Set();
  const bySupplier = new Map();
  (Array.isArray(invoices) ? invoices : []).forEach((row, index) => {
    const { invoice, error } = cleanInvoice(row, index);
    if (error) { skipped.push(error); return; }
    if (invoice.status === 'void' || seen.has(invoice.id)) return;
    seen.add(invoice.id);
    const group = bySupplier.get(invoice.supplierId) || [];
    bySupplier.set(invoice.supplierId, [...group, invoice]);
  });

  const pairs = [];
  for (const group of bySupplier.values()) {
    for (let i = 0; i < group.length; i += 1) {
      for (let j = i + 1; j < group.length; j += 1) {
        const pair = comparePair(group[i], group[j], windowDays);
        if (pair) pairs.push(pair);
      }
    }
  }
  pairs.sort((x, y) => y.score - x.score || x.key.localeCompare(y.key));
  return { windowDays, pairs, skipped };
};

// ---------- terms ----------

const TERMS_PATTERN = /^\s*(\d+(?:\.\d+)?)\s*%?\s*\/\s*(\d+)\s*,?\s*(?:n(?:et)?)\s*\/?\s*(\d+)\s*$/i;

const validTerms = (discountPct, discountDays, netDays) => Number.isFinite(discountPct) && discountPct > 0 && discountPct < 100
  && Number.isInteger(discountDays) && discountDays > 0
  && Number.isInteger(netDays) && netDays > discountDays;

// "2/10 net 30" -> { discountPct: 2, discountDays: 10, netDays: 30 }; null when it can't be read or makes no sense
const parseTerms = (terms) => {
  if (terms && typeof terms === 'object') {
    const discountPct = Number(terms.discountPct);
    const discountDays = Number(terms.discountDays);
    const netDays = Number(terms.netDays);
    return validTerms(discountPct, discountDays, netDays) ? { discountPct, discountDays, netDays } : null;
  }
  if (typeof terms !== 'string') return null;
  const match = TERMS_PATTERN.exec(terms);
  if (!match) return null;
  const parsed = { discountPct: Number(match[1]), discountDays: Number(match[2]), netDays: Number(match[3]) };
  return validTerms(parsed.discountPct, parsed.discountDays, parsed.netDays) ? parsed : null;
};

// Cost of not taking the discount, as a yearly percentage: d/(100-d) * 365/(net - discount days)
const annualisedRate = ({ discountPct, discountDays, netDays }) => (discountPct / (100 - discountPct)) * (365 / (netDays - discountDays)) * 100;

// ---------- discount plan ----------

const NET_ONLY = /^\s*n(?:et)?\s*\/?\s*\d+\s*$/i;

const hasNoDiscount = (terms) => terms === null || terms === undefined || terms === ''
  || (typeof terms === 'string' && NET_ONLY.test(terms))
  || (typeof terms === 'object' && !(Number(terms.discountPct) > 0));

const billTerms = (bill) => (bill.terms !== undefined && bill.terms !== null
  ? bill.terms
  : (bill.discountPct !== undefined ? { discountPct: bill.discountPct, discountDays: bill.discountDays, netDays: bill.netDays } : null));

const assessBill = (bill, asOfDay, minAnnualRate) => {
  const id = bill && bill.id !== undefined && bill.id !== null ? String(bill.id) : '';
  const amount = Number(bill?.amount);
  const base = { id: id || null, amount: Number.isFinite(amount) ? round2(amount) : null };
  if (!id || !Number.isFinite(amount) || amount <= 0 || toDay(bill.billDate) === null) return { ...base, decision: 'skip_invalid_bill' };

  const rawTerms = billTerms(bill);
  if (hasNoDiscount(rawTerms)) return { ...base, billDate: bill.billDate, decision: 'skip_no_discount' };
  const terms = parseTerms(rawTerms);
  if (!terms) return { ...base, billDate: bill.billDate, decision: 'skip_invalid_terms' };

  const savings = round2(amount * terms.discountPct / 100);
  const assessed = {
    ...base,
    billDate: bill.billDate,
    ...terms,
    payBy: addDays(bill.billDate, terms.discountDays),
    dueDate: addDays(bill.billDate, terms.netDays),
    annualRate: round2(annualisedRate(terms)),
    payAmount: round2(amount - savings),
    savings,
  };
  if (asOfDay > toDay(assessed.payBy)) return { ...assessed, payAmount: 0, savings: 0, decision: 'skip_window_closed' };
  if (assessed.annualRate < minAnnualRate) return { ...assessed, payAmount: 0, savings: 0, decision: 'skip_below_hurdle' };
  return { ...assessed, decision: 'candidate', potentialSavings: savings };
};

// Highest annualised return first; a bill that doesn't fit is passed over so smaller ones can still use the cash.
const planEarlyPayments = (bills, options = {}) => {
  const cash = Number(options.cash);
  if (!Number.isFinite(cash) || cash < 0) throw new Error('Cash must be zero or more');
  const asOf = options.asOf || new Date().toISOString().slice(0, 10);
  const asOfDay = toDay(asOf);
  if (asOfDay === null) throw new Error('The as-of date must be YYYY-MM-DD');
  const minAnnualRate = options.minAnnualRate === undefined ? 0 : Number(options.minAnnualRate);
  if (!Number.isFinite(minAnnualRate) || minAnnualRate < 0) throw new Error('Minimum annual rate must be zero or more');

  const assessed = (Array.isArray(bills) ? bills : []).map((bill) => assessBill(bill, asOfDay, minAnnualRate));
  const ranked = assessed
    .map((row, index) => ({ row, index }))
    .filter(({ row }) => row.decision === 'candidate')
    .sort((x, y) => y.row.annualRate - x.row.annualRate || y.row.savings - x.row.savings || x.index - y.index);

  let cashLeft = round2(cash);
  const chosen = new Map();
  ranked.forEach(({ row, index }, rank) => {
    const fits = row.payAmount <= cashLeft + AMOUNT_TOLERANCE;
    if (fits) cashLeft = round2(cashLeft - row.payAmount);
    chosen.set(index, { ...row, rank: rank + 1, decision: fits ? 'pay_early' : 'skip_not_enough_cash' });
  });

  const decisions = assessed.map((row, index) => {
    const final = chosen.get(index) || row;
    const paid = final.decision === 'pay_early';
    const { potentialSavings, ...rest } = final;
    return {
      ...rest,
      payAmount: paid ? final.payAmount : 0,
      savings: paid ? final.savings : 0,
      ...(potentialSavings !== undefined && !paid ? { missedSavings: potentialSavings } : {}),
      reason: DECISION_MESSAGES[final.decision],
    };
  });

  const paid = decisions.filter((d) => d.decision === 'pay_early');
  return {
    asOf,
    minAnnualRate,
    decisions,
    totals: {
      cashAvailable: round2(cash),
      billsPaidEarly: paid.length,
      cashUsed: round2(paid.reduce((sum, d) => sum + d.payAmount, 0)),
      savings: round2(paid.reduce((sum, d) => sum + d.savings, 0)),
      cashLeft,
    },
  };
};

// Mark each discount-plan decision as already flagged for early payment, given the ids an accountant
// has flagged (accounting.ap_early_payment_flags). Ids are compared as strings, so a bare uuid and one
// read back from the database still match. No side effects, no money moves either way.
const withFlags = (decisions, flaggedIds) => {
  const flagged = new Set((Array.isArray(flaggedIds) ? flaggedIds : [])
    .filter((id) => id !== null && id !== undefined)
    .map((id) => String(id)));
  return (Array.isArray(decisions) ? decisions : [])
    .map((decision) => ({ ...decision, flagged: decision.id !== null && flagged.has(String(decision.id)) }));
};

module.exports = {
  DECISION_MESSAGES,
  SCORES,
  normaliseInvoiceNumber,
  similarity,
  pairKey,
  findDuplicates,
  parseTerms,
  annualisedRate,
  planEarlyPayments,
  withFlags,
};

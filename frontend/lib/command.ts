// The finance command centre: what a CFO would tell the owner to do with the company's money
// this week, worked out from the books (treasury.command_centre, treasury.overview), the
// investments (treasury.portfolio) and live rates. Every number here is arithmetic on those,
// and each action says how its value was worked out, so nobody has to take it on trust.

import { Overview, Week, effectiveRate, isLine } from '@/lib/treasury';
import { PortfolioData } from '@/lib/portfolio';

export type Tier = 'small' | 'mid' | 'enterprise';
export const TIER_LABEL: Record<Tier, string> = { small: 'Small business', mid: 'Mid-size company', enterprise: 'Enterprise group' };

export type Centre = {
  base: string; as_of: string; company: string; size_tier: Tier | null; staff: number;
  revenue_12m: number; expenses_12m: number;
  ar_open: number; ar_overdue: number; ar_overdue_count: number; ap_open: number; ap_billed_12m: number;
  avg_days_late: number | null; avg_days_to_pay: number | null; late_share: number | null; paid_invoices_12m: number;
  late_customers: { party: string; customer_id: string | null; amount: number; invoices: number; oldest_days: number }[];
  fx: { currency: string; volume: number; documents: number }[];
  group: null | { name: string; currency: string; total_companies: number; companies: { id: string; name: string; currency: string; cash: number; is_current: boolean }[] };
};

// Worked out from size unless the company has chosen
export function detectTier(c: Centre): Tier {
  const companies = c.group?.total_companies ?? 1;
  if (companies > 1 || c.staff >= 250 || Number(c.revenue_12m) >= 50_000_000) return 'enterprise';
  if (c.staff >= 20 || Number(c.revenue_12m) >= 2_000_000 || c.fx.length > 0) return 'mid';
  return 'small';
}

const clamp = (v: number, lo = 0, hi = 1) => Math.min(hi, Math.max(lo, v));

export type Pillar = { key: string; label: string; score: number; max: number; value: string; how: string };
export type Action = {
  key: string; tone: 'danger' | 'warn' | 'good' | 'info'; title: string; line: string;
  value: number; per: 'year' | 'now' | null; how: string; cta?: { label: string; href: string };
};

// reminders: automatic payment reminders are sending, switched on but waiting for email to be connected, or off (null when unknown)
export type Reminders = 'sending' | 'waiting' | 'off' | null;
export type Inputs = { centre: Centre; overview: Overview; weeks: Week[]; portfolio: PortfolioData | null; tbill: number | null; sofr: number | null; reminders?: Reminders };

export function measure({ centre: c, overview: o, weeks, portfolio, tbill, sofr, reminders = null }: Inputs) {
  const remindersOn = reminders === 'sending';
  const waiting = reminders === 'waiting';
  const cash = o.cash.reduce((s, a) => s + Number(a.balance), 0);
  const monthlyCosts = Number(c.expenses_12m) / 12;
  const runway = monthlyCosts > 0 ? cash / monthlyCosts : null;
  const revenue = Number(c.revenue_12m);
  // With little history (new books), open invoices against a few months of sales give a wildly high figure;
  // use the measured average time paid invoices took instead.
  const young = Number(c.paid_invoices_12m) < 20 && c.avg_days_to_pay !== null;
  const dso = young ? Number(c.avg_days_to_pay) : revenue > 0 ? (Number(c.ar_open) / revenue) * 365 : null;
  const dpo = Number(c.ap_billed_12m) > 0 ? (Number(c.ap_open) / Number(c.ap_billed_12m)) * 365 : null;
  // The forecast assumes overdue invoices arrive this week, so its weeks can all sit above today's cash.
  // The real low is never above what is in the bank now.
  const low = Math.min(cash, weeks.length ? weeks.reduce((m, w) => Math.min(m, w.closing), Infinity) : cash);
  const lowWeek = weeks.find((w) => w.closing === low);
  const minCash = Number(o.min_cash);
  // Cash the next 13 weeks never need, above the minimum the company set
  const idle = Math.max(0, low - minCash);
  const debt = o.facilities.reduce((s, f) => s + Number(f.drawn), 0);
  const interest = o.facilities.reduce((s, f) => {
    const r = effectiveRate(f, sofr);
    return Number.isFinite(r) ? s + (Number(f.drawn) * r) / 100 : s;
  }, 0);
  const profit = revenue - Number(c.expenses_12m);
  const cover = interest > 0 ? (profit + interest) / interest : null;
  const invested = portfolio ? portfolio.positions.reduce((s, p) => s + Number(p.cost), 0) : 0;
  const risky = portfolio ? portfolio.positions.filter((p) => p.asset_class !== 'cash' && Number(p.quantity) > 0) : [];
  const largest = invested > 0 && risky.length ? Math.max(...risky.map((p) => Number(p.cost))) / invested * 100 : 0;
  const overdueBills = o.items.filter((i) => i.direction === 'out' && i.due_date < o.as_of);

  // ---------- Health, out of 100 ----------
  const pillars: Pillar[] = [
    {
      key: 'liquidity', label: 'Cash cushion', max: 25,
      score: 25 * clamp((runway ?? 12) / 6) * (low < minCash ? 0.4 : 1),
      value: runway === null ? 'No costs recorded' : `${runway.toFixed(1)} months of costs`,
      how: `Cash divided by average monthly costs; full marks at 6 months or more${low < minCash ? ', cut because the forecast dips below your minimum' : ''}.`
    },
    {
      key: 'collections', label: 'Getting paid', max: 25,
      score: dso === null ? 12.5 : 25 * clamp((60 - dso) / 30) * (1 - clamp(Number(c.ar_overdue) / Math.max(1, Number(c.ar_open))) * 0.4),
      value: dso === null ? 'No sales yet' : `${Math.round(dso)} days to get paid`,
      how: 'Days sales outstanding: money owed by customers over 12 months of sales, times 365. Full marks at 30 days or less, none at 60, less if a large share is overdue.'
    },
    {
      key: 'debt', label: 'Borrowing', max: 20,
      score: cover === null ? 20 : 20 * clamp((cover - 1) / 3),
      value: cover === null ? 'No interest to pay' : `Profit covers interest ${cover.toFixed(1)} times`,
      how: 'Profit before interest over 12 months divided by interest a year at today’s rates. Full marks at 4 times or more, none at 1.'
    },
    {
      key: 'idle', label: 'Spare cash working', max: 15,
      score: cash <= 0 ? 0 : 15 * clamp(1 - idle / cash),
      value: idle > 0 ? `${Math.round((idle / Math.max(1, cash)) * 100)}% of cash is spare` : 'No spare cash sitting idle',
      how: 'Spare cash is what the 13-week forecast never needs above your minimum. It loses points while it sits in the bank earning nothing.'
    },
    {
      key: 'concentration', label: 'Spread of investments', max: 15,
      score: invested === 0 ? 15 : 15 * clamp((50 - largest) / 30),
      value: invested === 0 ? 'Nothing invested' : `Largest holding ${largest.toFixed(0)}%`,
      how: 'The largest single investment, not counting cash and T-bill funds, as a share of what was invested. Full marks at 20% or less, none at 50%.'
    }
  ];
  const health = Math.round(pillars.reduce((s, p) => s + p.score, 0));

  // ---------- Actions, most valuable first ----------
  const actions: Action[] = [];
  const rate = tbill ?? 0;

  if (low < minCash && lowWeek) {
    const lines = o.facilities.filter(isLine).reduce((s, f) => s + Math.max(0, Number(f.limit_amount || 0) - Number(f.drawn)), 0);
    actions.push({
      key: 'shortfall', tone: 'danger', value: minCash - low, per: 'now',
      title: `Cash falls ${money(minCash - low, c.base)} below your minimum in the week of ${day(lowWeek.start)}`,
      line: lines > 0 ? `You have ${money(lines, c.base)} free on credit lines to cover it, or move bills and chase invoices first.` : 'Chase invoices, move bills or arrange a credit line before then.',
      how: 'Lowest closing balance in the 13-week forecast compared with the minimum cash you set.',
      cta: { label: 'See the forecast', href: '/dashboard/finance/treasury' }
    });
  }

  if (Number(c.ar_overdue) > 0) {
    actions.push({
      key: 'overdue', tone: 'warn', value: Number(c.ar_overdue), per: 'now',
      title: `Collect ${money(Number(c.ar_overdue), c.base)} that customers owe and is overdue`,
      line: `${c.ar_overdue_count} ${c.ar_overdue_count === 1 ? 'invoice' : 'invoices'}${c.late_customers[0] ? `, the largest from ${c.late_customers[0].party}` : ''}. ${remindersOn ? 'Automatic reminders are sending, so they’re being chased for you.' : waiting ? 'Automatic reminders are switched on and start the moment email is connected.' : 'Turn on automatic reminders and they’re chased for you from now on.'}`,
      how: 'Open invoices past their due date, in your base currency.',
      cta: { label: remindersOn || waiting ? 'See reminders' : 'Turn on reminders', href: '/dashboard/accounting/reminders' }
    });
  }

  if (overdueBills.length) {
    const amount = overdueBills.reduce((s, i) => s + Number(i.base_open), 0);
    actions.push({
      // Paying is a cost, not a gain, so it ranks by urgency rather than size
      key: 'bills', tone: 'warn', value: 0, per: 'now',
      title: `Pay ${overdueBills.length} overdue ${overdueBills.length === 1 ? 'bill' : 'bills'} (${money(amount, c.base)})`,
      line: 'Late payments cost fees and goodwill with suppliers, and your cash forecast already allows for paying them.',
      how: 'Open bills past their due date.',
      cta: { label: 'Open bills', href: '/dashboard/accounting/bills' }
    });
  }

  // Spare cash: repay a credit line first (it can be drawn again), then earn the T-bill rate
  let spare = idle;
  const line = o.facilities.filter((f) => isLine(f) && Number(f.drawn) > 0)
    .sort((a, b) => effectiveRate(b, sofr) - effectiveRate(a, sofr))[0];
  if (spare > 100 && line && Number.isFinite(effectiveRate(line, sofr))) {
    const amount = Math.min(spare, Number(line.drawn));
    const r = effectiveRate(line, sofr);
    actions.push({
      key: 'repay', tone: 'good', value: (amount * r) / 100, per: 'year',
      title: `Pay ${money(amount, c.base)} off the ${line.lender} credit line at ${r.toFixed(2)}%`,
      line: `It’s spare cash the forecast doesn’t need, and you can draw it again if you need it. That beats T-bills${rate ? ` at ${rate.toFixed(2)}%` : ''}.`,
      how: 'Interest saved a year on the amount repaid, at today’s rate on the line.',
      cta: { label: 'Open loans', href: '/dashboard/finance/treasury' }
    });
    spare -= amount;
  }
  const dear = o.facilities.filter((f) => !isLine(f) && f.kind !== 'lease' && Number(f.drawn) > 0 && effectiveRate(f, sofr) > rate + 2)
    .sort((a, b) => effectiveRate(b, sofr) - effectiveRate(a, sofr))[0];
  if (spare > 500 && rate > 0) {
    actions.push({
      key: 'invest', tone: 'good', value: (spare * rate) / 100, per: 'year',
      title: `Put ${money(spare, c.base)} of spare cash into T-bills at ${rate.toFixed(2)}%`,
      line: `The forecast never needs it over the next 13 weeks.${dear ? ` Or ask ${dear.lender} about paying down the ${effectiveRate(dear, sofr).toFixed(2)}% loan early, which would save more if there’s no early repayment fee.` : ''}`,
      how: 'Spare cash times today’s 3-month Treasury bill yield, from the US Treasury.',
      cta: { label: 'Buy T-bill fund', href: `/dashboard/finance/portfolio?buy=SGOV&amount=${Math.floor(spare)}` }
    });
  }

  if (dso !== null && dso > 35 && revenue > 0) {
    const freed = ((dso - 30) / 365) * revenue;
    actions.push({
      key: 'dso', tone: 'info', value: freed, per: 'now',
      title: `Get paid ${Math.round(dso - 30)} days sooner to free ${money(freed, c.base)}`,
      line: `Customers take about ${Math.round(dso)} days. ${remindersOn ? 'Reminders are sending; pay-now links and deposits on big orders bring it down further.' : 'Automatic reminders before and after the due date, with a pay-now link, bring that toward 30.'}`,
      how: 'Cash tied up in unpaid invoices beyond 30 days of sales: (days to get paid − 30) ÷ 365 × sales over 12 months.',
      cta: { label: remindersOn ? 'Invoices' : waiting ? 'See reminders' : 'Set up reminders', href: remindersOn ? '/dashboard/accounting' : '/dashboard/accounting/reminders' }
    });
  }

  const fxVolume = c.fx.reduce((s, f) => s + Number(f.volume), 0);
  if (fxVolume > 0) {
    actions.push({
      key: 'fx', tone: 'info', value: fxVolume * 0.025, per: 'year',
      title: `Cut the cost of changing ${money(fxVolume, c.base)} a year between currencies`,
      line: `Banks often add around 3% to the exchange rate for smaller firms, against well under 1% from FX specialists. Hedge what customers owe you in ${c.fx.map((f) => f.currency).join(', ')} so rate moves don’t eat the margin.`,
      how: 'Foreign-currency invoices and bills over 12 months times a 2.5% saving (a typical 3% bank markup against about 0.5%). An estimate, not a quote.',
      cta: { label: 'FX and hedges', href: '/dashboard/finance/treasury' }
    });
  }

  actions.sort((a, b) => (b.tone === 'danger' ? 1 : 0) - (a.tone === 'danger' ? 1 : 0) || b.value - a.value);

  return { cash, runway, dso, dpo, low, lowWeek, idle, debt, interest, cover, invested, pillars, health, actions, fxVolume };
}

const money = (v: number, currency: string) =>
  new Intl.NumberFormat('en-US', { style: 'currency', currency, maximumFractionDigits: 0 }).format(v || 0);
const day = (v: string) => new Date(`${v}T00:00:00Z`).toLocaleDateString('en-US', { month: 'short', day: 'numeric', timeZone: 'UTC' });


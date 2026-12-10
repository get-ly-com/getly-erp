import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { getBaseCurrency } from '@/lib/api';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import css from '@/styles/discovery-savings.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// "Your current tools vs ErpJoy": ErpJoy's own sales tool, used from Discovery in the ErpJoy company.
// The salesperson types the prospect's current costs and the ErpJoy price they are quoting. ErpJoy has
// no list price, so nothing here holds a ErpJoy price: the quote is always typed. All sums are plain
// rules (no AI), and every figure that rests on an assumption is marked as an estimate with a note.
// Saving uses discovery.savings_quote_* (migration 1515); without it the page still works and prints.

export default function DiscoverySavingsPage() {
  return <AppShell><DiscoverySavings /></AppShell>;
}

type Kind = 'accounting' | 'inventory' | 'pos' | 'reviews' | 'email' | 'returns' | 'shipping' | 'sync' | 'other';
type AppRow = { id: string; kind: Kind; name: string; monthly: string; replaced: boolean };
type Form = {
  prospect: string; currency: string;
  platformName: string; platformFee: string; platformReplaced: boolean;
  gatewayPlan: string; surchargePct: string; cardSales: string;
  apps: AppRow[];
  hours: string; hourlyCost: string; hoursAfter: string;
  lostOrders: string; margin: string; lostAfter: string;
  getlyMonthly: string; getlySetup: string;
};
type Saved = { id: string; prospect: string; currency: string; inputs: Form; summary: Record<string, number>; updated_at: string; created_by: string | null };

const KINDS: { kind: Kind; label: string; example: string }[] = [
  { kind: 'accounting', label: 'Accounting', example: 'QuickBooks or Xero' },
  { kind: 'inventory', label: 'Inventory sync', example: 'Stock sync app' },
  { kind: 'pos', label: 'Point of sale', example: 'POS app' },
  { kind: 'reviews', label: 'Reviews', example: 'Reviews app' },
  { kind: 'email', label: 'Email marketing', example: 'Email marketing app' },
  { kind: 'returns', label: 'Returns', example: 'Returns app' },
  { kind: 'shipping', label: 'Shipping rates', example: 'Shipping app' },
  { kind: 'sync', label: 'Sync connector', example: 'Store to books connector' },
  { kind: 'other', label: 'Other', example: 'Other app' }
];
const KIND_LABEL = Object.fromEntries(KINDS.map((k) => [k.kind, k.label])) as Record<Kind, string>;

// Which apps ErpJoy replaces by default. Email marketing stays off until the salesperson ticks it.
// A sync connector only exists to join the store to the books, so one system makes it unneeded.
const REPLACED_BY_DEFAULT: Record<Kind, boolean> = {
  accounting: true, inventory: true, pos: true, reviews: true, returns: true, shipping: true, sync: true, email: false, other: false
};

// Shopify's extra fee when a store takes cards through a third-party gateway instead of Shopify Payments
const GATEWAY_PLANS: { key: string; label: string; pct: string }[] = [
  { key: 'none', label: 'No surcharge', pct: '0' },
  { key: 'basic', label: 'Shopify Basic (2%)', pct: '2' },
  { key: 'shopify', label: 'Shopify (1%)', pct: '1' },
  { key: 'advanced', label: 'Shopify Advanced (0.6%)', pct: '0.6' },
  { key: 'custom', label: 'Other rate', pct: '' }
];

// When "hours with ErpJoy" is left empty, a quarter of today's hours is kept for checking
const HOURS_KEPT_SHARE = 0.25;

const SOURCES = {
  shopify: 'https://www.fena.co/blog/shopify-basic-plan-payment-fees-uk-what-youre-actually-paying-per-order',
  webgility: 'https://www.webgility.com/research/ecommerce-accounting-report-2026'
};

let seq = 0;
const newId = () => `a${Date.now().toString(36)}${(seq += 1)}`;
const appRow = (kind: Kind, name = '', monthly = ''): AppRow => ({ id: newId(), kind, name, monthly, replaced: REPLACED_BY_DEFAULT[kind] });

const blankForm = (currency: string): Form => ({
  prospect: '', currency,
  platformName: '', platformFee: '', platformReplaced: true,
  gatewayPlan: 'none', surchargePct: '0', cardSales: '',
  apps: [appRow('accounting', 'QuickBooks or Xero')],
  hours: '', hourlyCost: '', hoursAfter: '',
  lostOrders: '', margin: '', lostAfter: '',
  getlyMonthly: '', getlySetup: ''
});

const num = (value: string | number | null | undefined) => {
  const n = Number(String(value ?? '').replace(/,/g, '').trim());
  return Number.isFinite(n) ? n : 0;
};
const filled = (value: string) => String(value ?? '').trim() !== '';
const round2 = (n: number) => Math.round(n * 100) / 100;

type Line = { key: string; label: string; today: number; after: number; estimate: boolean; note: string; ref?: number };

function work(f: Form, cur: string) {
  const lines: Line[] = [];
  const platformFee = num(f.platformFee);
  const surcharge = (num(f.surchargePct) / 100) * num(f.cardSales);
  const keepPlatform = !f.platformReplaced;

  lines.push({
    key: 'platform', label: `Store platform plan${f.platformName.trim() ? ` (${f.platformName.trim()})` : ''}`,
    today: platformFee, after: keepPlatform ? platformFee : 0, estimate: false,
    note: keepPlatform ? 'Kept: the prospect stays on this platform' : 'Replaced by the ErpJoy shop'
  });
  lines.push({
    key: 'surcharge', label: `Third-party gateway surcharge (${num(f.surchargePct)}% of ${fmt(num(f.cardSales), cur)} online card sales)`,
    today: surcharge, after: keepPlatform ? surcharge : 0, estimate: true, ref: 1,
    note: keepPlatform ? 'Kept with the platform' : 'ErpJoy adds nothing on top of the prospect’s own gateway'
  });
  for (const a of f.apps) {
    const cost = num(a.monthly);
    if (!a.name.trim() && cost === 0) continue;
    lines.push({
      key: a.id, label: `${a.name.trim() || KIND_LABEL[a.kind]} (${KIND_LABEL[a.kind].toLowerCase()})`,
      today: cost, after: a.replaced ? 0 : cost, estimate: false,
      note: a.replaced ? 'Replaced by ErpJoy' : 'Kept alongside ErpJoy'
    });
  }

  const hours = num(f.hours);
  const rate = num(f.hourlyCost);
  const hoursAfter = filled(f.hoursAfter) ? Math.min(num(f.hoursAfter), hours) : round2(hours * HOURS_KEPT_SHARE);
  lines.push({
    key: 'hours', label: `Reconciling payouts, stock and books (${fmtHours(hours)} today, ${fmtHours(hoursAfter)} with ErpJoy, at ${fmt(rate, cur)} an hour)`,
    today: hours * rate, after: hoursAfter * rate, estimate: true, ref: filled(f.hoursAfter) ? 2 : 3,
    note: filled(f.hoursAfter) ? 'Hours with ErpJoy typed by the salesperson' : `Assumes ${Math.round(HOURS_KEPT_SHARE * 100)}% of today’s hours stay`
  });

  const lost = num(f.lostOrders);
  const margin = num(f.margin);
  if (lost > 0 || filled(f.lostAfter)) {
    const lostAfter = filled(f.lostAfter) ? Math.min(num(f.lostAfter), lost) : 0;
    lines.push({
      key: 'oversell', label: `Orders lost to overselling (${lost} today, ${lostAfter} with ErpJoy, at ${fmt(margin, cur)} margin each)`,
      today: lost * margin, after: lostAfter * margin, estimate: true, ref: 4,
      note: filled(f.lostAfter) ? 'Orders with ErpJoy typed by the salesperson' : 'Assumes none, since shop and till share one stock count'
    });
  }

  const getly = num(f.getlyMonthly);
  lines.push({ key: 'getly', label: 'ErpJoy, as quoted', today: 0, after: getly, estimate: false, ref: 5, note: 'Quoted price for this prospect' });

  const today = lines.reduce((s, l) => s + l.today, 0);
  const after = lines.reduce((s, l) => s + l.after, 0);
  const monthlySaving = today - after;
  const setup = num(f.getlySetup);
  const payback = setup <= 0 ? 0 : monthlySaving > 0 ? setup / monthlySaving : null;
  return {
    lines, today, after, monthlySaving, yearlyToday: today * 12, yearlyAfter: after * 12, yearlySaving: monthlySaving * 12,
    setup, firstYear: monthlySaving * 12 - setup, payback, hours, hoursAfter, hoursFreed: Math.max(hours - hoursAfter, 0)
  };
}

function fmt(value: number, currency: string) {
  try { return value.toLocaleString(undefined, { style: 'currency', currency, maximumFractionDigits: 2 }); }
  catch { return `${currency} ${value.toLocaleString(undefined, { maximumFractionDigits: 2 })}`; }
}
function fmtHours(h: number) { return `${round2(h)} ${round2(h) === 1 ? 'hour' : 'hours'}`; }

function DiscoverySavings() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [form, setForm] = useState<Form>(() => blankForm(getBaseCurrency() || 'USD'));
  const [quoteId, setQuoteId] = useState<string | null>(null);
  const [saved, setSaved] = useState<Saved[] | null>(null);
  const [savingOn, setSavingOn] = useState(true);
  const [loadError, setLoadError] = useState('');
  const [find, setFind] = useState('');
  const [preparedOn] = useState(() => new Date().toLocaleDateString(undefined, { day: 'numeric', month: 'long', year: 'numeric' }));
  const busy = useSubmit();

  const currency = /^[A-Za-z]{3}$/.test(form.currency.trim()) ? form.currency.trim().toUpperCase() : 'USD';
  const r = useMemo(() => work(form, currency), [form, currency]);
  const money = (n: number) => fmt(n, currency);

  const set = <K extends keyof Form>(key: K, value: Form[K]) => setForm((cur) => ({ ...cur, [key]: value }));
  const setApp = (id: string, patch: Partial<AppRow>) => setForm((cur) => ({ ...cur, apps: cur.apps.map((a) => (a.id === id ? { ...a, ...patch } : a)) }));
  const addApp = (kind: Kind) => setForm((cur) => ({ ...cur, apps: [...cur.apps, appRow(kind, KINDS.find((k) => k.kind === kind)?.example || '')] }));
  const removeApp = (id: string) => setForm((cur) => ({ ...cur, apps: cur.apps.filter((a) => a.id !== id) }));

  const shownSaved = useMemo(() => {
    const q = find.trim().toLowerCase();
    return (saved || []).filter((s) => !q || `${s.prospect} ${s.created_by || ''}`.toLowerCase().includes(q));
  }, [saved, find]);

  const load = useCallback(async () => {
    try {
      setSaved(await rpc<Saved[]>('discovery', 'savings_quotes_list') || []);
      setSavingOn(true); setLoadError('');
    } catch (err: any) {
      // Not switched on yet (the saving functions are missing): the calculator still works
      if (err?.status === 501) { setSavingOn(false); setSaved([]); return; }
      setLoadError(err.message);
    }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  const summary = () => ({
    monthly_today: round2(r.today), monthly_with_getly: round2(r.after), monthly_saving: round2(r.monthlySaving),
    yearly_saving: round2(r.yearlySaving), setup: round2(r.setup), first_year_net: round2(r.firstYear),
    payback_months: r.payback == null ? -1 : round2(r.payback), hours_freed: round2(r.hoursFreed)
  });

  const save = () => busy.run(async () => {
    if (!form.prospect.trim()) { toast.error('Give the prospect a name first'); return; }
    if (!filled(form.getlyMonthly)) { toast.error('Type the ErpJoy price you are quoting first'); return; }
    try {
      const out = await rpc<Saved>('discovery', 'savings_quote_save', {
        p_id: quoteId, p_prospect: form.prospect.trim(), p_currency: currency, p_inputs: form, p_summary: summary()
      });
      setQuoteId(out?.id || quoteId);
      toast.success(quoteId ? 'Quote updated' : 'Quote saved', { detail: `${form.prospect.trim()}, ${money(r.monthlySaving)} a month (estimate)` });
      await load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  const open = (q: Saved) => {
    const base = blankForm(q.currency || currency);
    const inputs = { ...base, ...(q.inputs || {}) } as Form;
    inputs.apps = (inputs.apps || []).map((a) => ({ ...a, id: a.id || newId() }));
    setForm(inputs); setQuoteId(q.id);
    toast.info(`Opened ${q.prospect}`);
  };

  const remove = async (q: Saved) => {
    if (!(await confirmDialog(`Remove the saved quote for ${q.prospect}? This can’t be undone.`))) return;
    busy.run(async () => {
      try {
        await rpc('discovery', 'savings_quote_remove', { p_id: q.id });
        if (quoteId === q.id) setQuoteId(null);
        toast.success('Quote removed'); await load();
      } catch (err: any) { toast.error('Not removed', { detail: err.message }); }
    });
  };

  const startNew = () => { setForm(blankForm(currency)); setQuoteId(null); };

  const exportCsv = () => {
    const name = form.prospect.trim() || 'prospect';
    const rows: (string | number)[][] = [
      ['Your current tools vs ErpJoy'],
      ['Prospect', name],
      ['Prepared', preparedOn],
      ['Currency', currency],
      ['All figures are estimates from the numbers entered. The ErpJoy price is a custom quote for this prospect.'],
      [],
      ['Line', 'Today per month', 'With ErpJoy per month', 'Saving per month', 'Estimate', 'Note']
    ];
    for (const l of r.lines) rows.push([l.label, round2(l.today), round2(l.after), round2(l.today - l.after), l.estimate ? 'Estimate' : 'Entered', l.note]);
    rows.push(['Total per month', round2(r.today), round2(r.after), round2(r.monthlySaving), 'Estimate', '']);
    rows.push(['Total per year', round2(r.yearlyToday), round2(r.yearlyAfter), round2(r.yearlySaving), 'Estimate', '']);
    rows.push([]);
    rows.push(['One-off setup', round2(r.setup)]);
    rows.push(['First-year saving after setup (estimate)', round2(r.firstYear)]);
    rows.push(['Payback on setup in months (estimate)', r.payback == null ? 'Does not pay back at these numbers' : round2(r.payback)]);
    rows.push(['Hours freed per month (estimate)', round2(r.hoursFreed)]);
    rows.push([]);
    rows.push(['Sources']);
    rows.push(['Shopify third-party gateway surcharge: 2% Basic, 1% Shopify, 0.6% Advanced (Fena, summarising Shopify’s docs)', SOURCES.shopify]);
    rows.push(['54% of e-commerce businesses say books and stock don’t match (Webgility 2026, a vendor that sells accounting sync)', SOURCES.webgility]);
    const safe = name.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '') || 'prospect';
    downloadCsv(`getly-savings-${safe}.csv`, rows);
  };

  const noQuote = !filled(form.getlyMonthly);
  const saveTone = (n: number) => (n > 0 ? css.saving : n < 0 ? css.cost : undefined);
  const paybackText = r.setup <= 0 ? 'No setup fee' : r.payback == null ? 'Does not pay back at these numbers' : `${round2(r.payback)} ${round2(r.payback) === 1 ? 'month' : 'months'}`;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Savings calculator</h1>
          <p className="muted">Compare what a prospect pays for their current tools with the ErpJoy price you are quoting. Type their numbers and your quote; every result is an estimate.</p>
        </div>
        <div className={`row-actions ${css.noPrint} no-print`}>
          <Link href="/dashboard/discovery" className="button">Back to Discovery</Link>
          <button type="button" onClick={exportCsv}>Download CSV</button>
          <button type="button" onClick={() => window.print()}>Print</button>
          {canEdit && savingOn && <button type="button" className="primary" disabled={busy.busy} onClick={save}>{quoteId ? 'Update quote' : 'Save quote'}</button>}
        </div>
      </div>

      <div className={css.printOnly}>
        <h2 style={{ margin: 0 }}>Your current tools vs ErpJoy{form.prospect.trim() ? `: ${form.prospect.trim()}` : ''}</h2>
        <p className="muted">Prepared {preparedOn}. Figures in {currency}. All results are estimates from the numbers entered.</p>
      </div>

      <div className={`card ${css.noPrint}`}>
        <h2>Prospect</h2>
        <div className="form-grid">
          <label>Prospect name<input value={form.prospect} onChange={(e) => set('prospect', e.target.value)} placeholder="Company name" maxLength={200} /></label>
          <label>Currency<input value={form.currency} onChange={(e) => set('currency', e.target.value.toUpperCase().slice(0, 3))} placeholder="USD" maxLength={3} aria-describedby="currency-hint" /></label>
        </div>
        <p id="currency-hint" className="muted small">Three-letter code, like USD, GBP or AED. Every amount below is per month in this currency.</p>
      </div>

      <div className={`card ${css.noPrint}`}>
        <h2>Their store platform</h2>
        <div className="form-grid">
          <label>Platform and plan<input value={form.platformName} onChange={(e) => set('platformName', e.target.value)} placeholder="Shopify Basic" /></label>
          <label>Plan fee per month<input inputMode="decimal" value={form.platformFee} onChange={(e) => set('platformFee', e.target.value)} placeholder="0" /></label>
          <label>Gateway surcharge
            <select value={form.gatewayPlan} onChange={(e) => {
              const plan = GATEWAY_PLANS.find((p) => p.key === e.target.value);
              setForm((cur) => ({ ...cur, gatewayPlan: e.target.value, surchargePct: plan?.key === 'custom' ? cur.surchargePct : plan?.pct || '0' }));
            }}>
              {GATEWAY_PLANS.map((p) => <option key={p.key} value={p.key}>{p.label}</option>)}
            </select>
          </label>
          <label>Surcharge %<input inputMode="decimal" value={form.surchargePct} disabled={form.gatewayPlan !== 'custom'} onChange={(e) => set('surchargePct', e.target.value)} /></label>
          <label>Online card sales per month<input inputMode="decimal" value={form.cardSales} onChange={(e) => set('cardSales', e.target.value)} placeholder="0" /></label>
        </div>
        <p className="muted small">Shopify charges this extra fee when a store takes cards through its own gateway instead of Shopify Payments.<sup className={css.ref}>1</sup> Card processing fees themselves are left out of both sides, since the prospect pays their gateway either way.</p>
        <label className={css.check}><input type="checkbox" checked={form.platformReplaced} onChange={(e) => set('platformReplaced', e.target.checked)} /> ErpJoy replaces this platform (their shop moves to ErpJoy)</label>
      </div>

      <div className={`card ${css.noPrint}`}>
        <h2>Their apps</h2>
        {form.apps.length === 0 && <p className="muted">No apps yet. Add the ones they pay for each month.</p>}
        {form.apps.map((a) => (
          <div key={a.id} className={css.appRow}>
            <label>App name<input value={a.name} onChange={(e) => setApp(a.id, { name: e.target.value })} placeholder={KINDS.find((k) => k.kind === a.kind)?.example} /></label>
            <label>Type
              <select value={a.kind} onChange={(e) => { const kind = e.target.value as Kind; setApp(a.id, { kind, replaced: REPLACED_BY_DEFAULT[kind] }); }}>
                {KINDS.map((k) => <option key={k.kind} value={k.kind}>{k.label}</option>)}
              </select>
            </label>
            <label>Cost per month<input inputMode="decimal" value={a.monthly} onChange={(e) => setApp(a.id, { monthly: e.target.value })} placeholder="0" /></label>
            <label className={css.replaces}><input type="checkbox" checked={a.replaced} onChange={(e) => setApp(a.id, { replaced: e.target.checked })} /> ErpJoy replaces it</label>
            <button type="button" className="ghost small" onClick={() => removeApp(a.id)} aria-label={`Remove ${a.name || 'app'}`}>Remove</button>
          </div>
        ))}
        <div className={css.presets}>
          <span className="muted">Add:</span>
          {KINDS.map((k) => <button key={k.kind} type="button" className="ghost small" onClick={() => addApp(k.kind)}>{k.label}</button>)}
        </div>
        <p className="muted small">Ticked by default for accounting, inventory, point of sale, returns, reviews, shipping rates and sync connectors. Email marketing stays unticked unless the prospect will move it to ErpJoy too.</p>
      </div>

      <div className={`card ${css.noPrint}`}>
        <h2>Time spent matching things up</h2>
        <div className="form-grid">
          <label>Hours per month today<input inputMode="decimal" value={form.hours} onChange={(e) => set('hours', e.target.value)} placeholder="0" /></label>
          <label>Cost per hour<input inputMode="decimal" value={form.hourlyCost} onChange={(e) => set('hourlyCost', e.target.value)} placeholder="0" /></label>
          <label>Hours per month with ErpJoy<input inputMode="decimal" value={form.hoursAfter} onChange={(e) => set('hoursAfter', e.target.value)} placeholder={`${round2(num(form.hours) * HOURS_KEPT_SHARE)} (estimate)`} /></label>
        </div>
        <p className="muted small">Hours spent matching payouts to orders, stock counts to the store and sales to the books.<sup className={css.ref}>2</sup> Leave hours with ErpJoy empty to assume a quarter of today’s time stays for checking.<sup className={css.ref}>3</sup></p>
      </div>

      <div className={`card ${css.noPrint}`}>
        <h2>Overselling (optional)</h2>
        <div className="form-grid">
          <label>Orders lost per month<input inputMode="decimal" value={form.lostOrders} onChange={(e) => set('lostOrders', e.target.value)} placeholder="0" /></label>
          <label>Average margin per order<input inputMode="decimal" value={form.margin} onChange={(e) => set('margin', e.target.value)} placeholder="0" /></label>
          <label>Orders lost with ErpJoy<input inputMode="decimal" value={form.lostAfter} onChange={(e) => set('lostAfter', e.target.value)} placeholder="0 (estimate)" /></label>
        </div>
        <p className="muted small">Orders cancelled because the store sold stock that was already gone.<sup className={css.ref}>4</sup></p>
      </div>

      <div className={`card ${css.noPrint}`}>
        <h2>ErpJoy quote</h2>
        <div className="form-grid">
          <label>Quoted price per month<input inputMode="decimal" value={form.getlyMonthly} onChange={(e) => set('getlyMonthly', e.target.value)} placeholder="Type your quote" required /></label>
          <label>One-off setup<input inputMode="decimal" value={form.getlySetup} onChange={(e) => set('getlySetup', e.target.value)} placeholder="0" /></label>
        </div>
        <p className="muted small">ErpJoy has no list price. Type the price you are quoting this prospect.<sup className={css.ref}>5</sup></p>
      </div>

      <div className={`card ${css.result}`} aria-live="polite">
        <h2>Result <span className="muted small">(estimate)</span></h2>
        {noQuote && <p className="muted no-print">Type the ErpJoy price you are quoting to see the full comparison.</p>}
        <div className="stats">
          <div className="card"><span className="stat-label">Today, per month</span><span className="stat-value">{money(r.today)}</span><span className="muted">{money(r.yearlyToday)} a year</span></div>
          <div className="card"><span className="stat-label">With ErpJoy, per month</span><span className="stat-value">{money(r.after)}</span><span className="muted">{money(r.yearlyAfter)} a year</span></div>
          <div className="card"><span className="stat-label">Saving, per month</span><span className={`stat-value ${saveTone(r.monthlySaving) || ''}`}>{money(r.monthlySaving)}</span><span className="muted">{money(r.yearlySaving)} a year</span></div>
          <div className="card"><span className="stat-label">Payback on setup</span><span className="stat-value">{paybackText}</span><span className="muted">First year after setup: {money(r.firstYear)}</span></div>
          <div className="card"><span className="stat-label">Hours freed, per month</span><span className="stat-value">{round2(r.hoursFreed)}</span><span className="muted">{round2(r.hoursFreed * 12)} hours a year</span></div>
        </div>
      </div>

      <div className={`card table-wrap ${css.result}`}>
        <h2>Line by line, per month</h2>
        <table>
          <thead>
            <tr><th>Line</th><th className="num">Today</th><th className="num">With ErpJoy</th><th className="num">Saving</th><th>Basis</th></tr>
          </thead>
          <tbody>
            {r.lines.map((l) => (
              <tr key={l.key}>
                <td className="wrap">{l.label}{l.ref && <sup className={css.ref}>{l.ref}</sup>}</td>
                <td className="num">{money(l.today)}</td>
                <td className="num">{money(l.after)}</td>
                <td className={`num ${saveTone(l.today - l.after) || ''}`}>{money(l.today - l.after)}</td>
                <td className="wrap small">{l.estimate ? <span className="badge new">Estimate</span> : <span className="badge archived">Entered</span>} <span className="muted">{l.note}</span></td>
              </tr>
            ))}
            <tr className={css.total}>
              <td>Total per month</td><td className="num">{money(r.today)}</td><td className="num">{money(r.after)}</td>
              <td className={`num ${saveTone(r.monthlySaving) || ''}`}>{money(r.monthlySaving)}</td><td className="small"><span className="badge new">Estimate</span></td>
            </tr>
            <tr>
              <td>Total per year</td><td className="num">{money(r.yearlyToday)}</td><td className="num">{money(r.yearlyAfter)}</td>
              <td className={`num ${saveTone(r.yearlySaving) || ''}`}>{money(r.yearlySaving)}</td><td className="small"><span className="badge new">Estimate</span></td>
            </tr>
            <tr>
              <td>One-off setup</td><td className="num">{money(0)}</td><td className="num">{money(r.setup)}</td>
              <td className={`num ${saveTone(-r.setup) || ''}`}>{money(-r.setup)}</td><td className="small"><span className="badge archived">Entered</span></td>
            </tr>
          </tbody>
        </table>
      </div>

      <div className={`card ${css.result}`}>
        <h2>Notes and sources</h2>
        <ol className={`${css.notes} small`}>
          <li>Shopify adds 2% on Basic, 1% on Shopify and 0.6% on Advanced when a store uses a third-party card gateway. Source: Fena, summarising Shopify’s own docs, <a href={SOURCES.shopify} target="_blank" rel="noopener noreferrer">fena.co</a>. Rates change, so check the prospect’s current plan.</li>
          <li>54% of e-commerce businesses say their books and stock don’t match. Source: Webgility, Ecommerce accounting report 2026, <a href={SOURCES.webgility} target="_blank" rel="noopener noreferrer">webgility.com</a>. This is vendor research: Webgility sells accounting sync software.</li>
          <li>When hours with ErpJoy are left empty, the estimate keeps {Math.round(HOURS_KEPT_SHARE * 100)}% of today’s hours for checking, because orders, stock, payouts and books sit in one record in ErpJoy. This is an assumption, not a measured figure.</li>
          <li>When orders lost with ErpJoy are left empty, the estimate assumes none, because the shop and the till share one stock count. This is an assumption, not a promise.</li>
          <li>The ErpJoy price is the custom quote typed for this prospect. ErpJoy has no public price list.</li>
        </ol>
        <p className="muted small">Every result here is an estimate worked from the numbers entered. Card processing fees from the prospect’s gateway are left out of both sides.</p>
      </div>

      <div className={`card ${css.noPrint}`}>
        <div className="row-actions" style={{ justifyContent: 'space-between' }}>
          <h2 style={{ margin: 0 }}>Saved quotes</h2>
          <button type="button" className="ghost small" onClick={startNew}>Start a new quote</button>
        </div>
        <ErrorNotice title="Saved quotes didn’t load" message={loadError} onRetry={load} />
        {!savingOn ? (
          <p className="muted">Saving quotes isn’t switched on yet. Print or download a CSV to keep this one.</p>
        ) : saved === null ? (
          loadError ? null : <div role="status" aria-label="Loading saved quotes"><SkeletonTable rows={3} columns={4} /></div>
        ) : saved.length === 0 ? (
          <EmptyState compact icon="quote" title="No saved quotes yet" line={canEdit ? 'Fill in the prospect and your quote above, then press Save quote to keep it here.' : 'Quotes saved by your team show here.'} />
        ) : (
          <>
          {saved.length > 5 && (
            <label className="no-print">Find a saved quote
              <input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="Prospect or person" />
            </label>
          )}
          {shownSaved.length === 0 ? (
            <EmptyState compact icon="search" title="No saved quotes match" line={`Nothing matches "${find.trim()}".`} action={{ label: 'Clear search', onClick: () => setFind('') }} />
          ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Prospect</th><th className="num">Saving per month</th><th>Updated</th><th>By</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {shownSaved.map((q) => (
                  <tr key={q.id}>
                    <td className="wrap"><strong>{q.prospect}</strong>{quoteId === q.id && <span className="badge active" style={{ marginLeft: 6 }}>Open</span>}</td>
                    <td className="num">{fmt(num(q.summary?.monthly_saving), q.currency || currency)}</td>
                    <td>{new Date(q.updated_at).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' })}</td>
                    <td className="wrap">{q.created_by || <span className="muted">·</span>}</td>
                    <td>
                      <div className="row-actions">
                        <button type="button" className="ghost small" onClick={() => open(q)}>Open</button>
                        {canEdit && <button type="button" className="ghost small" disabled={busy.busy} onClick={() => remove(q)}>Remove</button>}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          )}
          </>
        )}
      </div>
    </div>
  );
}

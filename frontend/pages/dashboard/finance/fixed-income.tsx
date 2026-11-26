import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card, FinancePage, Meter, Signed, Stat, Tabs } from '@/components/FinanceKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { ShareBar } from '@/components/ui/DataViz';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import {
  Analysed, BondBook, BondEtf, DAY_COUNT_LABEL, DayCount, FREQ_LABEL, Frequency, Holding, ISSUER_LABEL, IssuerType, SpotCurve,
  analyseHolding, approxChange, bootstrap, days, priceOffCurve, shockTable, weighted
} from '@/lib/bonds';
import type { Quote } from '@/lib/portfolio';
import { money, shortDay } from '@/lib/treasury';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/finance.module.css';
import f from '@/styles/finance-fixed-income.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function FixedIncome() {
  return <AppShell><FixedIncomeApp /></AppShell>;
}

type View = 'holdings' | 'cash' | 'shock' | 'curve' | 'spreads';
type CurveDay = { date: string; points: { tenor: string; yld: number }[] };
type Spread = { id: string; label: string; date: string; oas: number; change: number; min: number; max: number; history: [string, number][] };
type Live = { curves: { latest: CurveDay; previous: CurveDay | null; month: CurveDay | null; year: CurveDay | null } | null; spreads: Spread[]; errors: string[] };

const LINE = 'The bonds, T-bills and CDs you own, priced off the live Treasury curve, with the cash they will pay you and how they move with rates.';
const SHIFTS = [-100, -50, -25, 25, 50, 100, 200];
const SHOWN = ['1M', '3M', '6M', '1Y', '2Y', '3Y', '5Y', '7Y', '10Y', '20Y', '30Y'];

// Bond funds report their own duration, which we don't receive. These are rounded figures for
// common funds, used only for the rate risk of the fund line and labelled on screen as assumed.
const FUND_DURATION: Record<string, number> = { AGG: 6, BND: 6, SCHZ: 6, IEF: 7, TLT: 16, SHY: 1.9, VGSH: 1.9, LQD: 8, VCIT: 6, HYG: 3, JNK: 3, TIP: 6.5, MUB: 6, BSV: 2.6 };
const fundDuration = (symbol: string) => FUND_DURATION[symbol] ?? 6;

const pct = (v: number, digits = 2) => `${v.toFixed(digits)}%`;
const bp = (v: number) => `${v > 0 ? '+' : ''}${Math.round(v)}bp`;
const yearOf = (d: string) => d.slice(0, 4);
const fullDay = (d: string) => `${shortDay(d)} ${yearOf(d)}`;

type EtfRow = BondEtf & { price: number | null; value: number; dayChange: number; duration: number; dv01Value: number };

function FixedIncomeApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [view, setView] = useState<View>('holdings');
  const [book, setBook] = useState<BondBook | null>(null);
  const [live, setLive] = useState<Live | null>(null);
  const [liveFailed, setLiveFailed] = useState(false);
  const [quotes, setQuotes] = useState<Record<string, Quote>>({});
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Holding | 'new' | null>(null);

  const load = useCallback(async () => {
    try {
      const data = await rpc<BondBook>('treasury', 'bond_overview');
      setBook(data);
      setError('');
      if (data.etfs.length) {
        fetch(`/api/finance/quotes?symbols=${data.etfs.map((e) => encodeURIComponent(e.symbol)).join(',')}&range=1mo`)
          .then((r) => r.json()).then((r) => setQuotes(r.quotes || {})).catch(() => setQuotes({}));
      }
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    fetch('/api/finance/bonds').then((r) => r.json()).then((r) => { setLive(r); setLiveFailed(false); }).catch(() => setLiveFailed(true));
  }, []);

  const spot = useMemo<SpotCurve | null>(() => (live?.curves?.latest ? bootstrap(live.curves.latest.points) : null), [live]);
  const prevSpot = useMemo<SpotCurve | null>(() => (live?.curves?.previous ? bootstrap(live.curves.previous.points) : null), [live]);
  const settle = book?.as_of || '';
  const rows = useMemo<Analysed[]>(() => (book ? book.holdings.filter((h) => h.maturity > settle).map((h) => analyseHolding(h, settle, spot)) : []), [book, settle, spot]);
  const matured = book ? book.holdings.filter((h) => h.maturity <= settle) : [];
  const etfs = useMemo<EtfRow[]>(() => (book ? book.etfs.map((e) => {
    const q = quotes[e.symbol];
    const price = q?.price ?? null;
    const value = price !== null ? Number(e.quantity) * price : Number(e.cost);
    const duration = fundDuration(e.symbol);
    return { ...e, price, value, dayChange: price !== null && q?.prev ? Number(e.quantity) * (price - q.prev) : 0, duration, dv01Value: value * duration * 0.0001 };
  }) : []), [book, quotes]);

  if (error) {
    return <FinancePage title="Fixed income" line={LINE}><ErrorNotice title="Fixed income didn’t load" message={error} onRetry={load} /></FinancePage>;
  }
  if (!book || (!live && !liveFailed)) {
    return <FinancePage title="Fixed income" line={LINE}><SkeletonStats count={4} /><SkeletonTable rows={5} columns={7} /></FinancePage>;
  }

  const base = book.base;
  const bondValue = rows.reduce((sum, r) => sum + r.value, 0);
  const etfValue = etfs.reduce((sum, e) => sum + e.value, 0);
  const total = bondValue + etfValue;
  const all = [...rows.map((r) => ({ value: r.value, duration: r.modified })), ...etfs.map((e) => ({ value: e.value, duration: e.duration }))];
  const avgYield = weighted(rows, (r) => r.ytm);
  const avgDuration = weighted(all, (r) => r.duration);
  const dv01 = rows.reduce((sum, r) => sum + r.dv01Value, 0) + etfs.reduce((sum, e) => sum + e.dv01Value, 0);
  // Day change in the bonds' value from the curve move alone (same settlement date, yesterday's curve)
  const bondDay = spot && prevSpot ? rows.reduce((sum, r) => sum + ((priceOffCurve(r, spot, settle).dirty - priceOffCurve(r, prevSpot, settle).dirty) * Number(r.face)) / 100, 0) : null;
  const dayChange = bondDay === null ? null : bondDay + etfs.reduce((sum, e) => sum + e.dayChange, 0);
  const curveDate = live?.curves?.latest.date;
  const spreadDate = live?.spreads?.[0]?.date;
  const problems = liveFailed ? ['Treasury yields', 'credit spreads'] : live?.errors || [];

  const liveNote = (
    <>
      Live from your holdings: {rows.length} {rows.length === 1 ? 'bond' : 'bonds'}{etfs.length ? `, ${etfs.length} bond ${etfs.length === 1 ? 'fund' : 'funds'} from Portfolio` : ''}.
      {curveDate && <> Priced off the US Treasury curve of {shortDay(curveDate)}.</>}
      {spreadDate && <> Credit spreads from FRED, {shortDay(spreadDate)}.</>}
      {problems.length > 0 && <> {problems.join(' and ')} not available right now.</>}
    </>
  );
  const actions = canEdit ? <button className="primary" onClick={() => setEditing('new')}><Icon name="plus" size={16} /> Add holding</button> : undefined;

  return (
    <FinancePage title="Fixed income" line={LINE} live={liveNote} actions={actions}>
      <p className="sr-only" role="status" aria-live="polite">{rows.length} {rows.length === 1 ? 'bond' : 'bonds'} held, market value {money(total, base)}</p>
      <div className="stats">
        <Stat label="Market value" value={money(total, base)}
          note={dayChange !== null && total ? <Signed value={dayChange}>{dayChange >= 0 ? '+' : '-'}{money(Math.abs(dayChange), base)} today</Signed> : spot ? 'Including accrued interest' : 'At purchase price until the curve loads'} />
        <Stat label="Average yield" value={rows.length ? pct(avgYield) : '-'} note={rows.length ? 'Yield to maturity, by market value' : 'No individual bonds yet'} />
        <Stat label="Average duration" value={all.length ? `${avgDuration.toFixed(2)} years` : '-'} note={all.length ? `About ${avgDuration.toFixed(1)}% price move per 1% change in rates` : undefined} />
        <Stat label="DV01" value={money(dv01, base)} note="Value lost if rates rise 0.01%" />
      </div>

      {(() => {
        const soon = new Date(Date.now() + 90 * 86400000).toISOString().slice(0, 10);
        const maturing = rows.filter((r) => r.maturity <= soon);
        const unpriced = etfs.filter((e) => e.price === null);
        const losers = rows.filter((r) => r.value > 0 && r.unrealised < -0.05 * r.value);
        if (!maturing.length && !unpriced.length && !losers.length && !matured.length) return null;
        return (
          <div className={`card ${s.attention}`} role="note" aria-label="Needs attention">
            <strong>Needs attention</strong>
            <ul>
              {maturing.length > 0 && <li><b>{maturing.length}</b> {maturing.length === 1 ? 'holding matures' : 'holdings mature'} in the next 90 days ({money(maturing.reduce((n, r) => n + r.value, 0), base)}). Plan where the cash goes. <button type="button" className="link" onClick={() => setView('cash')}>See the ladder</button></li>}
              {losers.length > 0 && <li><b>{losers.length}</b> {losers.length === 1 ? 'bond is' : 'bonds are'} more than 5% below the price paid: {losers.map((r) => r.name).join(', ')}.</li>}
              {matured.length > 0 && <li><b>{matured.length}</b> matured {matured.length === 1 ? 'holding is' : 'holdings are'} still on the list. Remove {matured.length === 1 ? 'it' : 'them'} once the principal has arrived.</li>}
              {unpriced.length > 0 && <li><b>{unpriced.length}</b> bond {unpriced.length === 1 ? 'fund has' : 'funds have'} no price right now, so {unpriced.length === 1 ? 'it counts' : 'they count'} as zero: {unpriced.map((e) => e.symbol).join(', ')}.</li>}
            </ul>
          </div>
        );
      })()}

      {total > 0 && (() => {
        const byType: Record<string, number> = {};
        rows.forEach((r) => { const key = ISSUER_LABEL[r.issuer_type] || r.issuer_type; byType[key] = (byType[key] || 0) + r.value; });
        if (etfValue > 0) byType['Bond funds'] = etfValue;
        const tones = ['accent', 'good', 'warn', 'neutral', 'danger'] as const;
        const parts = Object.entries(byType).filter(([, v]) => v > 0).map(([label, amount], i) => ({ label, amount, tone: tones[i % tones.length] }));
        return parts.length > 1 ? <ShareBar title="Market value by issuer" total={total} parts={parts} fmt={(v) => money(v, base)} /> : null;
      })()}

      <Tabs<View> value={view} onChange={setView} options={[
        { id: 'holdings', label: 'Holdings' },
        { id: 'cash', label: 'Cash flows and maturities' },
        { id: 'shock', label: 'Rate shock' },
        { id: 'curve', label: 'Yield curve' },
        { id: 'spreads', label: 'Credit spreads' }
      ]} />

      {view === 'holdings' && <HoldingsView rows={rows} etfs={etfs} matured={matured} base={base} marked={!!spot} canEdit={canEdit} onEdit={setEditing} reload={load} onAdd={() => setEditing('new')} />}
      {view === 'cash' && <CashView rows={rows} settle={settle} base={base} />}
      {view === 'shock' && <ShockView rows={rows} etfs={etfs} spot={spot} settle={settle} base={base} />}
      {view === 'curve' && <CurveView live={live} />}
      {view === 'spreads' && <SpreadsView spreads={live?.spreads || []} rows={rows} failed={liveFailed} />}

      {editing && <HoldingForm holding={editing === 'new' ? null : editing} base={base} settle={settle} spot={spot}
        onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
    </FinancePage>
  );
}

// =====================================================================================
// Holdings
// =====================================================================================
function HoldingsView({ rows, etfs, matured, base, marked, canEdit, onEdit, reload, onAdd }: {
  rows: Analysed[]; etfs: EtfRow[]; matured: Holding[]; base: string; marked: boolean; canEdit: boolean;
  onEdit: (h: Holding) => void; reload: () => void; onAdd: () => void;
}) {
  const [chosenId, setChosenId] = useState<string | null>(null);
  const { busy, run } = useSubmit();
  const chosen = rows.find((r) => r.id === chosenId) || rows[0];

  const remove = async (h: Holding) => {
    if (!(await confirmDialog(`Delete ${h.name}?`))) return;
    run(async () => {
      try {
        await rpc('treasury', 'bond_delete', { p_id: h.id });
        toast.success('Holding deleted');
        reload();
      } catch (err: any) { toast.error('It wasn’t deleted', { detail: err.message }); }
    });
  };

  if (!rows.length && !etfs.length && !matured.length) {
    return <div className="card"><EmptyState icon="finance" title="No bonds yet" line="Add the Treasuries, T-bills, corporate bonds or CDs the company owns to see their market value, yield, the cash they will pay and their rate risk." action={canEdit ? { label: 'Add holding', onClick: onAdd } : undefined} /></div>;
  }

  return (
    <>
      {rows.length > 0 && (
        <div className="card table-wrap">
          <table className={s.collapse}>
            <thead><tr><th>Holding</th><th className={`num ${s.lo}`}>Face</th><th className={`num ${s.lo}`}>Coupon</th><th>Matures</th><th className={`num ${s.lo}`}>Price</th><th className="num">Yield</th><th className={`num ${s.lo}`}>Duration</th><th className="num">Market value</th><th className="num">Gain since bought</th></tr></thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.id} className={`${s.clickRow} ${chosen?.id === r.id ? s.selectedRow : ''}`} onClick={() => setChosenId(r.id)} tabIndex={0} onKeyDown={(e) => e.key === 'Enter' && setChosenId(r.id)} aria-label={`Show details for ${r.name}`} aria-selected={chosen?.id === r.id}>
                  <td><strong>{r.name}</strong><span className={f.sub}>{ISSUER_LABEL[r.issuer_type]}{r.rating ? ` · ${r.rating}` : ''}{r.identifier ? ` · ${r.identifier}` : ''}</span></td>
                  <td className={`num ${s.lo}`}>{money(Number(r.face), base)}</td>
                  <td className={`num ${s.lo}`}>{Number(r.coupon) ? pct(Number(r.coupon), 3) : 'Discount'}</td>
                  <td>{fullDay(r.maturity)}</td>
                  <td className={`num ${s.lo}`}>{r.clean.toFixed(3)}</td>
                  <td className="num">{pct(r.ytm)}</td>
                  <td className={`num ${s.lo}`}>{r.modified.toFixed(2)}</td>
                  <td className="num">{money(r.value, base)}</td>
                  <td className="num"><Signed value={r.unrealised}>{r.unrealised >= 0 ? '+' : '-'}{money(Math.abs(r.unrealised), base)}</Signed></td>
                </tr>
              ))}
            </tbody>
          </table>
          <p className={s.source}>
            {marked
              ? 'Price is the clean price per 100 of face, from discounting each payment at the Treasury spot rate for its date plus the holding’s spread. Market value adds accrued interest. Gain since bought compares today’s clean price with the price paid, so it includes the pull towards 100 as a bond nears maturity.'
              : 'The Treasury curve isn’t available right now, so holdings are shown at the price paid and yields are the yields you bought at.'}
          </p>
        </div>
      )}

      {chosen && (
        <div className={s.grid2}>
          <Card title={chosen.name} aside={canEdit ? (
            <span className={s.rowActions}>
              <button className="small" disabled={busy} onClick={() => onEdit(chosen)}>Edit</button>
              <button className="small" disabled={busy} onClick={() => remove(chosen)} aria-label={`Delete ${chosen.name}`}>Delete</button>
            </span>
          ) : 'Click a row to switch'}>
            <dl className={s.kv}>
              <div><dt>Clean price</dt><dd>{chosen.clean.toFixed(4)}</dd></div>
              <div><dt>Accrued interest</dt><dd>{chosen.accrued.toFixed(4)} · {money(chosen.accruedValue, base, 2)}</dd></div>
              <div><dt>Dirty price</dt><dd>{chosen.dirty.toFixed(4)}</dd></div>
              <div><dt>Yield to maturity</dt><dd>{pct(chosen.ytm, 3)}</dd></div>
              <div><dt>Yield when bought</dt><dd>{pct(chosen.ytmAtCost, 3)} at {Number(chosen.purchase_price).toFixed(3)} on {fullDay(chosen.purchase_date)}</dd></div>
              {chosen.issuer_type !== 'treasury' && <div><dt>Spread over Treasuries</dt><dd>{Math.round(Number(chosen.spread_bp))}bp</dd></div>}
            </dl>
          </Card>
          <Card title="Risk and terms">
            <dl className={s.kv}>
              <div><dt>Macaulay duration</dt><dd>{chosen.macaulay.toFixed(3)} years</dd></div>
              <div><dt>Modified duration</dt><dd>{chosen.modified.toFixed(3)}</dd></div>
              <div><dt>Convexity</dt><dd>{chosen.convexity.toFixed(2)}</dd></div>
              <div><dt>DV01</dt><dd>{money(chosen.dv01Value, base, 2)}</dd></div>
              <div><dt>Pays</dt><dd>{FREQ_LABEL[Number(chosen.frequency) as Frequency]}{chosen.next && Number(chosen.frequency) ? `, next ${fullDay(chosen.next)}` : ''}</dd></div>
              <div><dt>Day count</dt><dd>{DAY_COUNT_LABEL[chosen.day_count].split(' (')[0]}</dd></div>
            </dl>
          </Card>
        </div>
      )}

      {etfs.length > 0 && (
        <Card title="Bond funds" aside="From Portfolio">
          <div className="table-wrap">
            <table>
              <thead><tr><th>Fund</th><th className="num">Units</th><th className="num">Price</th><th className="num">Market value</th><th className="num">Today</th><th className="num">Duration, assumed</th><th className="num">DV01</th></tr></thead>
              <tbody>
                {etfs.map((e) => (
                  <tr key={e.symbol}>
                    <td><strong>{e.symbol}</strong><span className={f.sub}>{e.name}</span></td>
                    <td className="num">{Number(e.quantity).toLocaleString('en-US')}</td>
                    <td className="num">{e.price !== null ? money(e.price, base, 2) : 'No price'}</td>
                    <td className="num">{money(e.value, base)}</td>
                    <td className="num">{e.price !== null ? <Signed value={e.dayChange}>{e.dayChange >= 0 ? '+' : '-'}{money(Math.abs(e.dayChange), base)}</Signed> : '-'}</td>
                    <td className="num">{e.duration.toFixed(1)} years</td>
                    <td className="num">{money(e.dv01Value, base)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <p className={s.source}>Fund prices from Yahoo Finance. We don’t see a fund’s bonds one by one, so its duration is an assumed round figure for that type of fund ({etfs.map((e) => `${e.symbol} ${e.duration} years`).join(', ')}). Funds count in the totals, duration and DV01, but not in the average yield. Record fund trades on the Portfolio screen.</p>
        </Card>
      )}

      {matured.length > 0 && (
        <Card title="Matured" aside={`${matured.length}`}>
          <ul className={s.flowList}>
            {matured.map((h) => (
              <li key={h.id}>
                <span>{h.name} · matured {fullDay(h.maturity)}</span>
                {canEdit && <button className="small" disabled={busy} onClick={() => remove(h)}>Remove</button>}
              </li>
            ))}
          </ul>
        </Card>
      )}
    </>
  );
}

// =====================================================================================
// Cash flows and maturity ladder
// =====================================================================================
function CashView({ rows, settle, base }: { rows: Analysed[]; settle: string; base: string }) {
  if (!rows.length) return <div className="card"><EmptyState compact icon="money" title="No bond payments to show" line="Add a holding to see the coupons and principal it will pay you." /></div>;

  const flows = rows.flatMap((r) => r.flows.map((fl) => ({ ...fl, name: r.name }))).sort((a, b) => (a.date < b.date ? -1 : 1));
  const next = flows.filter((fl) => days(settle, fl.date) <= 365);
  const months = Array.from({ length: 12 }, (_, i) => {
    const d = new Date(`${settle.slice(0, 7)}-01T00:00:00Z`);
    d.setUTCMonth(d.getUTCMonth() + i);
    return d.toISOString().slice(0, 7);
  });
  const byMonth = months.map((m) => {
    const inMonth = next.filter((fl) => fl.date.startsWith(m));
    return { month: m, coupon: inMonth.reduce((sum, fl) => sum + fl.coupon, 0), principal: inMonth.reduce((sum, fl) => sum + fl.principal, 0) };
  });
  const income = next.reduce((sum, fl) => sum + fl.coupon, 0);
  const principal = next.reduce((sum, fl) => sum + fl.principal, 0);
  const monthMax = Math.max(1, ...byMonth.map((m) => m.coupon + m.principal));

  const years = Array.from(new Set(rows.map((r) => yearOf(r.maturity)))).sort();
  const ladder = years.map((y) => {
    const inYear = rows.filter((r) => yearOf(r.maturity) === y);
    return { year: y, face: inYear.reduce((sum, r) => sum + Number(r.face), 0), names: inYear.map((r) => r.name) };
  });
  const faceMax = Math.max(1, ...ladder.map((l) => l.face));
  const monthLabel = (m: string) => new Date(`${m}-01T00:00:00Z`).toLocaleDateString('en-US', { month: 'short', year: 'numeric', timeZone: 'UTC' });

  return (
    <>
      <div className="stats">
        <Stat label="Interest, next 12 months" value={money(income, base)} note={`${next.filter((fl) => fl.coupon > 0).length} payments`} />
        <Stat label="Principal back, next 12 months" value={money(principal, base)} note={`${next.filter((fl) => fl.principal > 0).length} ${next.filter((fl) => fl.principal > 0).length === 1 ? 'holding matures' : 'holdings mature'}`} />
        <Stat label="Next payment" value={next[0] ? money(next[0].amount, base) : '-'} note={next[0] ? `${fullDay(next[0].date)}, ${next[0].name}` : 'Nothing in the next 12 months'} />
      </div>

      <div className={s.grid2}>
        <Card title="Cash coming in, by month" aside="Next 12 months">
          <div className={s.rows}>
            {byMonth.map((m) => (
              <Meter key={m.month}
                label={<>{monthLabel(m.month)}{m.principal > 0 && <span className="muted small"> includes {money(m.principal, base)} principal</span>}</>}
                value={m.coupon + m.principal ? money(m.coupon + m.principal, base) : '-'}
                pct={((m.coupon + m.principal) / monthMax) * 100} />
            ))}
          </div>
        </Card>
        <Card title="Maturity ladder" aside="Face amount by year">
          <div className={s.rows}>
            {ladder.map((l) => (
              <Meter key={l.year} label={<>{l.year} <span className="muted small">{l.names.join(', ')}</span></>} value={money(l.face, base)} pct={(l.face / faceMax) * 100} />
            ))}
          </div>
          <p className={s.source}>Bond funds don’t mature, so they aren’t on the ladder.</p>
        </Card>
      </div>

      <div className="card table-wrap">
        <table>
          <thead><tr><th>Date</th><th>Holding</th><th className="num">Interest</th><th className="num">Principal</th><th className="num">Total</th></tr></thead>
          <tbody>
            {next.map((fl, i) => (
              <tr key={`${fl.name}-${fl.date}-${i}`}>
                <td>{fullDay(fl.date)}</td>
                <td>{fl.name}</td>
                <td className="num">{fl.coupon ? money(fl.coupon, base, 2) : '-'}</td>
                <td className="num">{fl.principal ? money(fl.principal, base, 2) : '-'}</td>
                <td className="num"><strong>{money(fl.amount, base, 2)}</strong></td>
              </tr>
            ))}
            {!next.length && <tr><td colSpan={5} className="muted">No payments in the next 12 months.</td></tr>}
          </tbody>
        </table>
        <p className={s.source}>Coupon dates run back from each maturity date. A payment that falls on a weekend or holiday arrives the next business day. T-bills pay their face amount at maturity; CDs that pay at maturity include all their interest then.</p>
      </div>
    </>
  );
}

// =====================================================================================
// Rate shock
// =====================================================================================
function ShockView({ rows, etfs, spot, settle, base }: { rows: Analysed[]; etfs: EtfRow[]; spot: SpotCurve | null; settle: string; base: string }) {
  if (!rows.length && !etfs.length) return <div className="card"><EmptyState compact icon="finance" title="Nothing to shock" line="Add a holding to see how its value moves when rates change." /></div>;
  if (!spot && rows.length) return <div className="card"><EmptyState compact icon="error" title="The Treasury curve isn’t available right now" line="The rate shock reprices every bond off today’s curve, so it waits for the curve to load. Try again later." /></div>;

  const bonds = spot ? shockTable(rows, spot, settle, SHIFTS) : SHIFTS.map((b) => ({ bp: b, value: 0, change: 0, pct: 0 }));
  const bondValue = rows.reduce((sum, r) => sum + r.value, 0);
  const bondDv01 = rows.reduce((sum, r) => sum + r.dv01Value, 0);
  const etfValue = etfs.reduce((sum, e) => sum + e.value, 0);
  const total = bondValue + etfValue;

  return (
    <>
      <div className="card table-wrap">
        <table>
          <thead><tr><th>All rates move</th><th className="num">Bonds, full repricing</th><th className="num">Duration only estimate</th>{etfs.length > 0 && <th className="num">Bond funds</th>}<th className="num">Total change</th><th className="num">Total value</th></tr></thead>
          <tbody>
            <tr className={f.zero}><td>No change</td><td className="num">-</td><td className="num">-</td>{etfs.length > 0 && <td className="num">-</td>}<td className="num">-</td><td className="num">{money(total, base)}</td></tr>
            {bonds.map((row) => {
              const fund = etfs.reduce((sum, e) => sum + (e.value * approxChange(e.duration, 0, row.bp)) / 100, 0);
              const change = row.change + fund;
              return (
                <tr key={row.bp}>
                  <td>{bp(row.bp)}</td>
                  <td className="num"><Signed value={row.change}>{row.change >= 0 ? '+' : '-'}{money(Math.abs(row.change), base)}</Signed> <span className="muted small">{row.pct >= 0 ? '+' : ''}{row.pct.toFixed(2)}%</span></td>
                  <td className="num muted">{money(-bondDv01 * row.bp, base)}</td>
                  {etfs.length > 0 && <td className="num"><Signed value={fund}>{fund >= 0 ? '+' : '-'}{money(Math.abs(fund), base)}</Signed></td>}
                  <td className="num"><strong><Signed value={change}>{change >= 0 ? '+' : '-'}{money(Math.abs(change), base)}</Signed></strong></td>
                  <td className="num">{money(total + change, base)}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
      <p className={s.source}>
        Each bond is repriced in full: every coupon and principal payment is discounted again with the whole Treasury curve moved up or down by the same amount, spreads unchanged. The duration only estimate is DV01 times the move; the gap between the two is convexity, which is why falling rates help a little more than rising rates hurt.
        {etfs.length > 0 && ' Bond funds use their assumed duration only, since we don’t see their bonds one by one, so their figures are an estimate.'}
      </p>
    </>
  );
}

// =====================================================================================
// Yield curve
// =====================================================================================
function CurveView({ live }: { live: Live | null }) {
  const c = live?.curves;
  if (!c) return <div className="card"><EmptyState compact icon="error" title="Treasury yields aren’t available right now" line="The US Treasury publishes the curve once a day. Try again later." /></div>;

  const at = (day: CurveDay | null, tenor: string) => day?.points.find((p) => p.tenor === tenor)?.yld ?? null;
  const tenors = SHOWN.filter((t) => at(c.latest, t) !== null);
  const gap = (day: CurveDay | null, short: string, long: string) => {
    const a = at(day, short), b = at(day, long);
    return a !== null && b !== null ? (b - a) * 100 : null;
  };
  const spreads = [
    { label: '2s10s', short: '2Y', long: '10Y', line: '10-year less 2-year' },
    { label: '3m10y', short: '3M', long: '10Y', line: '10-year less 3-month' }
  ];
  const diff = (now: number | null, then: number | null) => (now !== null && then !== null ? now - then : null);
  const showBp = (v: number | null) => (v === null ? '-' : <Signed value={v}>{bp(v)}</Signed>);

  return (
    <>
      <div className="stats">
        {spreads.map((sp) => {
          const now = gap(c.latest, sp.short, sp.long);
          return (
            <Stat key={sp.label} label={`${sp.label} spread`} value={now === null ? '-' : bp(now)}
              note={<>{sp.line}{now !== null && now < 0 ? ', inverted' : ''}. Day {showBp(diff(now, gap(c.previous, sp.short, sp.long)))}, month {showBp(diff(now, gap(c.month, sp.short, sp.long)))}, year {showBp(diff(now, gap(c.year, sp.short, sp.long)))}</>} />
          );
        })}
        {[{ tenor: '10Y', label: '10-year Treasury' }, { tenor: '3M', label: '3-month bill' }].map(({ tenor, label }) => {
          const now = at(c.latest, tenor);
          const move = (day: CurveDay | null) => { const d = diff(now, at(day, tenor)); return d === null ? null : d * 100; };
          return <Stat key={tenor} label={label} value={now !== null ? pct(now) : '-'} note={<>Day {showBp(move(c.previous))}, month {showBp(move(c.month))}, year {showBp(move(c.year))}</>} />;
        })}
      </div>

      <Card title="US Treasury par yield curve" aside={`US Treasury, ${fullDay(c.latest.date)}`}>
        <CurveChart tenors={tenors} lines={[
          { key: 'year', day: c.year },
          { key: 'month', day: c.month },
          { key: 'today', day: c.latest }
        ]} at={at} />
        <div className={f.legend}>
          <span><i /> {fullDay(c.latest.date)}</span>
          {c.month && <span><i className={f.month} /> A month ago, {fullDay(c.month.date)}</span>}
          {c.year && <span><i className={f.year} /> A year ago, {fullDay(c.year.date)}</span>}
        </div>
        <div className="table-wrap" style={{ marginTop: 12 }}>
          <table>
            <thead><tr><th>Tenor</th>{tenors.map((t) => <th key={t} className="num">{t}</th>)}</tr></thead>
            <tbody>
              <tr><td>Yield</td>{tenors.map((t) => <td key={t} className="num">{at(c.latest, t)!.toFixed(2)}</td>)}</tr>
              {[{ label: 'Day', day: c.previous }, { label: 'Month', day: c.month }, { label: 'Year', day: c.year }].map(({ label, day }) => (
                <tr key={label}><td>{label}</td>{tenors.map((t) => {
                  const d = diff(at(c.latest, t), at(day, t));
                  return <td key={t} className="num">{d === null ? '-' : <Signed value={d}>{d > 0 ? '+' : ''}{Math.round(d * 100)}</Signed>}</td>;
                })}</tr>
              ))}
            </tbody>
          </table>
        </div>
        <p className={s.source}>Yields in percent, changes in basis points. These are par yields; the holdings are priced off spot rates bootstrapped from them.</p>
      </Card>
    </>
  );
}

function CurveChart({ tenors, lines, at }: { tenors: string[]; lines: { key: 'today' | 'month' | 'year'; day: CurveDay | null }[]; at: (d: CurveDay | null, t: string) => number | null }) {
  const W = 720, H = 280, pad = { l: 44, r: 14, t: 14, b: 30 };
  const values = lines.flatMap((l) => tenors.map((t) => at(l.day, t))).filter((v): v is number => v !== null);
  const lo = Math.floor(Math.min(...values) * 4) / 4 - 0.1;
  const hi = Math.ceil(Math.max(...values) * 4) / 4 + 0.1;
  const x = (i: number) => pad.l + (i / Math.max(1, tenors.length - 1)) * (W - pad.l - pad.r);
  const y = (v: number) => pad.t + (1 - (v - lo) / (hi - lo)) * (H - pad.t - pad.b);
  const ticks = Array.from({ length: 5 }, (_, i) => lo + ((hi - lo) * i) / 4);
  const path = (day: CurveDay | null) => tenors.map((t, i) => [i, at(day, t)] as const).filter(([, v]) => v !== null)
    .map(([i, v], k) => `${k ? 'L' : 'M'}${x(i)},${y(v!)}`).join(' ');
  const today = lines.find((l) => l.key === 'today')!.day;

  return (
    <svg className={f.chart} viewBox={`0 0 ${W} ${H}`} role="img" aria-label={`US Treasury yields by maturity today: ${tenors.map((t) => { const v = at(today, t); return v === null ? null : `${t} ${v.toFixed(2)}%`; }).filter(Boolean).join(', ')}. Lines also show a month ago and a year ago.`}>
      {ticks.map((t) => <g key={t}><line className={f.grid} x1={pad.l} x2={W - pad.r} y1={y(t)} y2={y(t)} /><text x={pad.l - 6} y={y(t) + 4} textAnchor="end">{t.toFixed(2)}%</text></g>)}
      {lines.filter((l) => l.day).map((l) => <path key={l.key} className={f[l.key]} d={path(l.day)} />)}
      {tenors.map((t, i) => {
        const v = at(today, t);
        return (
          <g key={t}>
            {v !== null && <circle className={f.dot} cx={x(i)} cy={y(v)} r={3.5}><title>{`${t}: ${v.toFixed(2)}%`}</title></circle>}
            <text x={x(i)} y={H - 8} textAnchor="middle">{t}</text>
          </g>
        );
      })}
    </svg>
  );
}

// =====================================================================================
// Credit spreads
// =====================================================================================
function SpreadsView({ spreads, rows, failed }: { spreads: Spread[]; rows: Analysed[]; failed: boolean }) {
  if (!spreads.length) {
    return <div className="card"><EmptyState compact icon="error" title="Credit spreads aren’t available right now" line={failed ? 'The market data service didn’t answer. Try again later.' : 'FRED, the St. Louis Fed’s data service, didn’t answer. Spreads are shown only when they can be read live.'} /></div>;
  }
  const ig = spreads.find((sp) => sp.id === 'BAMLC0A0CM');
  const credit = rows.filter((r) => r.issuer_type !== 'treasury');

  return (
    <>
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Index</th><th className="num">Spread</th><th className="num">Day</th><th>Within its 1-year range</th><th>Past year</th></tr></thead>
          <tbody>
            {spreads.map((sp) => (
              <tr key={sp.id}>
                <td><strong>{sp.label}</strong><span className={f.sub}>ICE BofA US {sp.label === 'High yield' ? 'High Yield' : 'Corporate'} OAS · {fullDay(sp.date)}</span></td>
                <td className="num"><strong>{Math.round(sp.oas)}bp</strong></td>
                {/* Wider spreads are worse for bond holders */}
                <td className="num"><Signed value={-sp.change}>{bp(sp.change)}</Signed></td>
                <td>
                  <div className={f.range}><i style={{ left: `${sp.max > sp.min ? ((sp.oas - sp.min) / (sp.max - sp.min)) * 100 : 50}%` }} /></div>
                  <div className={f.rangeEnds}><span>{Math.round(sp.min)}</span><span>{Math.round(sp.max)}</span></div>
                </td>
                <td><Spark values={sp.history.map(([, v]) => v)} /></td>
              </tr>
            ))}
          </tbody>
        </table>
        <p className={s.source}>Option-adjusted spreads over Treasuries, in basis points, from the ICE BofA indices published by FRED (St. Louis Fed). They update once a business day, a day or so behind.</p>
      </div>

      {credit.length > 0 && (
        <Card title="Your credit holdings against the market" aside="Spread used to price each one">
          <dl className={s.kv}>
            {credit.map((r) => (
              <div key={r.id}>
                <dt>{r.name}{r.rating ? ` · ${r.rating}` : ''}</dt>
                <dd>{Math.round(Number(r.spread_bp))}bp{ig && r.issuer_type === 'corporate' ? <span className="muted small"> · investment grade index {Math.round(ig.oas)}bp</span> : null}</dd>
              </div>
            ))}
          </dl>
          <p className={s.source}>Update a holding’s spread when its market changes; its price and yield follow.</p>
        </Card>
      )}
    </>
  );
}

function Spark({ values }: { values: number[] }) {
  if (values.length < 2) return null;
  const W = 120, H = 28;
  const max = Math.max(...values), min = Math.min(...values);
  const points = values.map((v, i) => `${(i / (values.length - 1)) * W},${H - 2 - ((v - min) / (max - min || 1)) * (H - 4)}`).join(' ');
  return <svg className={f.spark} width={W} height={H} aria-hidden><polyline points={points} /></svg>;
}

// =====================================================================================
// Add or edit a holding
// =====================================================================================
const DEFAULT_DAY_COUNT: Record<IssuerType, DayCount> = { treasury: 'act/act', agency: '30/360', corporate: '30/360', municipal: '30/360', cd: 'act/365' };

function HoldingForm({ holding, base, settle, spot, onClose, onSaved }: {
  holding: Holding | null; base: string; settle: string; spot: SpotCurve | null; onClose: () => void; onSaved: () => void;
}) {
  const [form, setForm] = useState({
    name: holding?.name || '', identifier: holding?.identifier || '', issuer_type: (holding?.issuer_type || 'treasury') as IssuerType,
    rating: holding?.rating || '', coupon: holding ? String(Number(holding.coupon)) : '', frequency: String(holding?.frequency ?? 2),
    issue_date: holding?.issue_date || '', maturity: holding?.maturity || '', face: holding ? String(Number(holding.face)) : '',
    purchase_date: holding?.purchase_date || settle, purchase_price: holding ? String(Number(holding.purchase_price)) : '',
    day_count: (holding?.day_count || 'act/act') as DayCount, spread_bp: holding ? String(Number(holding.spread_bp)) : '0', notes: holding?.notes || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: keyof typeof form, value: string) => setForm((now) => {
    const next = { ...now, [key]: value };
    // Pick the usual conventions when the type changes
    if (key === 'issuer_type') {
      next.day_count = DEFAULT_DAY_COUNT[value as IssuerType];
      if (value === 'cd') next.frequency = '0';
      if (value === 'treasury') next.spread_bp = '0';
    }
    return next;
  });

  // What today's curve says this holding is worth, to help set the spread or check a price
  const preview = useMemo(() => {
    if (!spot || !form.maturity || form.maturity <= settle || !form.purchase_date) return null;
    const h: Holding = {
      id: '', name: '', identifier: null, issuer_type: form.issuer_type, rating: null, coupon: Number(form.coupon || 0),
      frequency: Number(form.frequency) as Frequency, issue_date: form.issue_date || null, maturity: form.maturity, face: 100,
      purchase_date: form.purchase_date, purchase_price: Number(form.purchase_price || 100), day_count: form.day_count,
      spread_bp: form.issuer_type === 'treasury' ? 0 : Number(form.spread_bp || 0), notes: null
    };
    const a = analyseHolding(h, settle, spot);
    return Number.isFinite(a.clean) && Number.isFinite(a.ytm) ? a : null;
  }, [form, settle, spot]);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('treasury', 'bond_save', { p_id: holding?.id ?? null, p_data: form });
        toast.success(holding ? 'Holding saved' : 'Holding added', { detail: 'Its price, yield and payments are worked out from today’s curve.' });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={holding ? 'Edit holding' : 'Add holding'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Name<input required autoFocus maxLength={120} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="e.g. US Treasury note 4.25% Nov 2029" /></label>
          <label>Type
            <select value={form.issuer_type} onChange={(e) => set('issuer_type', e.target.value)}>
              {Object.entries(ISSUER_LABEL).map(([id, label]) => <option key={id} value={id}>{label}</option>)}
            </select>
          </label>
          <label>CUSIP or ISIN<input maxLength={14} value={form.identifier} onChange={(e) => set('identifier', e.target.value)} placeholder="Optional" /></label>
          <label>Face amount ({base})<input type="number" min="0.01" step="0.01" required value={form.face} onChange={(e) => set('face', e.target.value)} /></label>
          <label>Rating<input maxLength={10} value={form.rating} onChange={(e) => set('rating', e.target.value)} placeholder="Optional, for example A-" /></label>
          <label>Coupon (% a year)<input type="number" min="0" max="30" step="0.001" value={form.coupon} onChange={(e) => set('coupon', e.target.value)} placeholder="0 for a T-bill" /></label>
          <label>Pays interest
            <select value={form.frequency} onChange={(e) => set('frequency', e.target.value)}>
              {Object.entries(FREQ_LABEL).map(([id, label]) => <option key={id} value={id}>{label}</option>)}
            </select>
          </label>
          <label>Maturity date<input type="date" required min={form.purchase_date || undefined} value={form.maturity} onChange={(e) => set('maturity', e.target.value)} /></label>
          <label>Issue date<input type="date" max={form.purchase_date || undefined} value={form.issue_date} onChange={(e) => set('issue_date', e.target.value)} /></label>
          <label>Date bought<input type="date" required max={settle} value={form.purchase_date} onChange={(e) => set('purchase_date', e.target.value)} /></label>
          <label>Price paid (per 100, clean)<input type="number" min="0.001" max="299" step="0.001" required value={form.purchase_price} onChange={(e) => set('purchase_price', e.target.value)} placeholder="For example 99.25" /></label>
          <label>Day count
            <select value={form.day_count} onChange={(e) => set('day_count', e.target.value)}>
              {Object.entries(DAY_COUNT_LABEL).map(([id, label]) => <option key={id} value={id}>{label}</option>)}
            </select>
          </label>
          {form.issuer_type !== 'treasury' && <label>Spread over Treasuries (bp)<input type="number" min="-500" max="5000" step="1" value={form.spread_bp} onChange={(e) => set('spread_bp', e.target.value)} /></label>}
          <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={2} maxLength={500} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        </div>
        <p className="muted small">The issue date matters for CDs and for bonds bought before their first coupon, since interest builds up from then. Leave the spread at 0 for Treasuries.</p>
        {preview && (
          <p className={f.hint}>
            At today’s Treasury curve{form.issuer_type !== 'treasury' ? ` plus ${Math.round(Number(form.spread_bp || 0))}bp` : ''} this is worth {preview.clean.toFixed(3)} clean, a yield of {pct(preview.ytm, 3)}
            {form.purchase_price ? <>, against {pct(preview.ytmAtCost, 3)} at the price paid</> : null}.
          </p>
        )}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>{holding ? 'Save' : 'Add'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

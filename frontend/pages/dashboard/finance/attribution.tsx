import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card, FinancePage, Signed, Stat, Tabs } from '@/components/FinanceKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { AssetClass, CLASS_LABEL, PortfolioData } from '@/lib/portfolio';
import { money, shortDay } from '@/lib/treasury';
import { Analysis, DEFAULT_PROXIES, Holding, ORDER, PERIODS, PeriodId, PriceSeries, Proxies, analyse, buckets, periodStart, rebuild } from '@/lib/attribution';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/finance.module.css';
import a from '@/styles/finance-attribution.module.css';

export default function Attribution() {
  return <AppShell><AttributionApp /></AppShell>;
}

type View = 'classes' | 'holdings' | 'time';

const LINE = 'Where the return came from: your real trades at real prices, measured against your target mix.';
// Fractions shown as percentages
const pc = (v: number | null, digits = 2, sign = true) => (v === null || !Number.isFinite(v) ? '-' : `${sign && v > 0 ? '+' : ''}${(v * 100).toFixed(digits)}%`);
const signedMoney = (v: number, base: string) => `${v >= 0 ? '+' : '-'}${money(Math.abs(v), base)}`;
const lower = (label: string) => label.charAt(0).toLowerCase() + label.slice(1);

type Prices = { series: Record<string, PriceSeries>; missing: string[] };

function AttributionApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [view, setView] = useState<View>('classes');
  const [period, setPeriod] = useState<PeriodId>('YTD');
  const [data, setData] = useState<PortfolioData | null>(null);
  const [proxies, setProxies] = useState<Proxies>(DEFAULT_PROXIES);
  const [stored, setStored] = useState(true);
  const [prices, setPrices] = useState<Prices | null>(null);
  const [priceError, setPriceError] = useState('');
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(false);

  const load = useCallback(async () => {
    try {
      setPrices(null);
      setPriceError('');
      const [portfolio, saved] = await Promise.all([
        rpc<PortfolioData>('treasury', 'portfolio'),
        rpc<Proxies>('treasury', 'attribution_proxies').then((p) => ({ p, ok: true })).catch(() => ({ p: DEFAULT_PROXIES, ok: false }))
      ]);
      const px = { ...DEFAULT_PROXIES, ...(saved.p || {}) };
      setData(portfolio);
      setProxies(px);
      setStored(saved.ok);
      setError('');
      if (!portfolio.trades.length) return;
      const first = portfolio.trades.reduce((m, t) => (t.trade_date < m ? t.trade_date : m), portfolio.trades[0].trade_date);
      const symbols = Array.from(new Set([...portfolio.trades.map((t) => t.symbol), ...ORDER.map((c) => px[c]), portfolio.benchmark]));
      try {
        const response = await fetch(`/api/finance/attribution-prices?symbols=${symbols.map(encodeURIComponent).join(',')}&from=${first}`);
        if (!response.ok) throw new Error('Prices aren’t available right now');
        setPrices(await response.json());
      } catch (err: any) {
        setPriceError(err.message || 'Prices aren’t available right now');
      }
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const classOf = useMemo(() => Object.fromEntries((data?.positions || []).map((p) => [p.symbol, p.asset_class])) as Record<string, AssetClass>, [data]);
  const book = useMemo(() => (data && prices ? rebuild(data.trades, classOf, prices.series, [...ORDER.map((c) => proxies[c]), data.benchmark]) : null), [data, prices, classOf, proxies]);
  const result = useMemo(() => (data && book ? analyse(book, periodStart(period, data.as_of), data.targets, proxies, data.benchmark) : null), [data, book, period, proxies]);

  if (error) {
    return <FinancePage title="Attribution" line={LINE}><ErrorNotice title="Attribution didn’t load" message={error} onRetry={load} /></FinancePage>;
  }
  if (data && !data.trades.length) {
    return (
      <FinancePage title="Attribution" line={LINE} live="Live from your trades: none recorded yet.">
        <div className="card">
          <EmptyState icon="money" title="No trades yet"
            line="Attribution is worked out from what the company has bought and sold. Record trades on the Portfolio screen and this page fills in."
            action={{ label: 'Go to Portfolio', href: '/dashboard/finance/portfolio' }} />
        </div>
      </FinancePage>
    );
  }
  if (priceError) {
    return (
      <FinancePage title="Attribution" line={LINE}>
        <div className="card"><EmptyState icon="error" title="Prices aren’t available right now" line="Returns need daily closing prices from Yahoo Finance. Your trades are safe; try again in a minute." action={{ label: 'Try again', onClick: load }} /></div>
      </FinancePage>
    );
  }
  if (!data || !book) {
    return <FinancePage title="Attribution" line={LINE}><SkeletonStats count={4} /><SkeletonTable rows={5} columns={8} /></FinancePage>;
  }

  const base = data.base;
  const benchmark = data.benchmark;
  const targetMix = ORDER.filter((c) => Number(data.targets[c] || 0) > 0).map((c) => `${CLASS_LABEL[c]} ${Number(data.targets[c])}% (${proxies[c]})`).join(', ');
  const missingTraded = book.unpriced;
  const live = (
    <>
      Live from your trades: {data.trades.length} trades since {book.inception ? `${shortDay(book.inception)} ${book.inception.slice(0, 4)}` : 'the first one'}, valued at daily closes from Yahoo Finance
      {book.days.length ? `, last close ${shortDay(book.days[book.days.length - 1].date)}` : ''}.
      {missingTraded.length > 0 && <> No prices for {missingTraded.join(', ')}, so {missingTraded.length === 1 ? 'it is' : 'they are'} left out.</>}
    </>
  );
  const actions = canEdit && stored ? <button onClick={() => setEditing(true)}>Benchmark funds</button> : undefined;

  if (!result) {
    return (
      <FinancePage title="Attribution" line={LINE} live={live} actions={actions}>
        <PeriodBar period={period} setPeriod={setPeriod} view={view} setView={setView} />
        <div className="card"><EmptyState icon="info" title="Nothing held in this period" line="Pick a longer period, or record trades on the Portfolio screen." action={{ label: 'Since first trade', onClick: () => setPeriod('ALL') }} /></div>
      </FinancePage>
    );
  }

  const r = result;
  const e = r.effects;
  const periodLabel = PERIODS.find((p) => p.id === period)!.label.toLowerCase();
  const range = `${shortDay(r.from)} to ${shortDay(r.to)}`;

  return (
    <FinancePage title="Attribution" line={LINE} live={live} actions={actions}>
      <p className="sr-only" role="status" aria-live="polite">{`${PERIODS.find((p) => p.id === period)!.label}: time-weighted return ${pc(r.twr)}, ${r.holdings.length} ${r.holdings.length === 1 ? 'holding' : 'holdings'}, ${range}`}</p>
      {(missingTraded.length > 0 || (r.active !== null && r.active < -0.01) || r.missingProxies.length > 0) && (
        <div className={`card ${s.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {r.active !== null && r.active < -0.01 && <li>The portfolio trails its target mix by {pc(-r.active)} {periodLabel}. {e ? `Allocation ${pc(e.allocation)}, selection ${pc(e.selection)}.` : ''}</li>}
            {missingTraded.length > 0 && <li>No prices for {missingTraded.join(', ')}, so {missingTraded.length === 1 ? 'it is' : 'they are'} left out of every return</li>}
            {r.missingProxies.length > 0 && <li>Benchmark prices missing for {r.missingProxies.join(', ')}{canEdit && stored && <> <button type="button" className="small ghost" onClick={() => setEditing(true)}>Change benchmark funds</button></>}</li>}
          </ul>
        </div>
      )}
      <div className="stats">
        <Stat label="Time-weighted return" value={pc(r.twr)} valueTone={r.twr} note={r.annualised !== null ? `${pc(r.annualised)} a year` : range} />
        <Stat label="Money-weighted return" value={pc(r.mwr)} valueTone={r.mwr ?? 0} note={r.mwrAnnual !== null ? `${pc(r.mwrAnnual, 1)} a year (XIRR)` : 'Not enough cash flows'} />
        <Stat label="Active return" value={pc(r.active)} valueTone={r.active ?? 0}
          note={r.bench !== null ? `Target mix ${pc(r.bench)}${r.spy !== null ? ` · ${benchmark} ${pc(r.spy)}` : ''}` : 'Needs targets and fund prices'} />
        <Stat label="Allocation / selection" value={e ? `${pc(e.allocation)} / ${pc(e.selection)}` : '-'}
          note={e ? `Interaction ${pc(e.interaction)}` : 'Set targets to split the active return'} />
      </div>

      <PeriodBar period={period} setPeriod={setPeriod} view={view} setView={setView} />

      {view === 'classes' && <ClassView r={r} data={data} proxies={proxies} targetMix={targetMix} canEdit={canEdit && stored} onEdit={() => setEditing(true)} periodLabel={periodLabel} />}
      {view === 'holdings' && <HoldingsView r={r} all={book.holdings} base={base} periodLabel={periodLabel} />}
      {view === 'time' && <TimeView r={r} benchmark={benchmark} />}

      <Card title="Two ways to measure the return" aside={range}>
        <div className={a.compare}>
          <div>
            <h4>Time-weighted</h4>
            <span className={`${a.big} ${s[r.twr > 0 ? 'up' : r.twr < 0 ? 'down' : 'flat']}`}>{pc(r.twr)}</span>
            <p>How well the investments did, whatever the timing of money going in or out. Each day’s return is chained, so a big buy doesn’t change it. Use it to judge the choices, and to compare with the benchmark.</p>
          </div>
          <div>
            <h4>Money-weighted</h4>
            <span className={`${a.big} ${s[(r.mwr ?? 0) > 0 ? 'up' : (r.mwr ?? 0) < 0 ? 'down' : 'flat']}`}>{pc(r.mwr)}</span>
            <p>What the company actually earned on its money: the rate that turns every buy, sale and dividend, plus today’s value, into the result. It counts more when more money was invested.</p>
          </div>
          <div>
            <h4>The difference</h4>
            <span className={a.big}>{r.mwr !== null ? pc(r.mwr - r.twr) : '-'}</span>
            <p>
              {r.mwr === null ? 'There aren’t enough cash flows in this period to work out a money-weighted return.'
                : Math.abs(r.mwr - r.twr) < 0.0005 ? 'About the same, so the timing of buys and sales made little difference.'
                : r.mwr > r.twr ? 'Positive: money was added before the better stretches, so timing helped.'
                : 'Negative: more money was in during the weaker stretches, so timing cost a little.'}
              {' '}Gain in money over the period: <strong>{signedMoney(r.gain, base)}</strong>.
            </p>
          </div>
        </div>
      </Card>

      {editing && <ProxyForm proxies={proxies} onClose={() => setEditing(false)} onSaved={() => { setEditing(false); load(); }} />}
    </FinancePage>
  );
}

function PeriodBar({ period, setPeriod, view, setView }: { period: PeriodId; setPeriod: (p: PeriodId) => void; view: View; setView: (v: View) => void }) {
  return (
    <div className={a.toolbar}>
      <Tabs<View> value={view} onChange={setView} options={[{ id: 'classes', label: 'By asset class' }, { id: 'holdings', label: 'By holding' }, { id: 'time', label: 'Over time' }]} />
      <div className={a.periods} role="group" aria-label="Period">
        {PERIODS.map((p) => <button key={p.id} type="button" aria-pressed={period === p.id} onClick={() => setPeriod(p.id)}>{p.id === 'ALL' ? 'Since start' : p.id}</button>)}
      </div>
    </div>
  );
}

function ClassView({ r, data, proxies, targetMix, canEdit, onEdit, periodLabel }: {
  r: Analysis; data: PortfolioData; proxies: Proxies; targetMix: string; canEdit: boolean; onEdit: () => void; periodLabel: string;
}) {
  if (!Object.keys(data.targets).length) {
    return <div className="card"><EmptyState icon="info" title="Set target weights first" line="Attribution compares the portfolio with the mix you are aiming for. Set a target for each asset class on the Portfolio screen." action={{ label: 'Go to Portfolio', href: '/dashboard/finance/portfolio' }} /></div>;
  }
  if (!r.classes || !r.effects) {
    return <div className="card"><EmptyState icon="error" title="Benchmark prices are missing" line={`We couldn’t get prices for ${r.missingProxies.join(', ')}, so the benchmark can’t be worked out. Try again later, or pick other benchmark funds.`} action={canEdit ? { label: 'Change benchmark funds', onClick: onEdit } : undefined} /></div>;
  }
  const e = r.effects;
  const sources = [{ label: 'Allocation', value: e.allocation }, { label: 'Selection', value: e.selection }, { label: 'Interaction', value: e.interaction }];
  const scale = Math.max(1e-9, ...sources.map((x) => Math.abs(x.value)));
  return (
    <>
      <div className="card table-wrap">
        <table className={s.collapse}>
          <thead>
            <tr>
              <th>Asset class</th><th className={s.lo}>Benchmark fund</th><th className="num">Weight</th><th className={`num ${s.lo}`}>Target</th><th className="num">Return</th><th className={`num ${s.lo}`}>Benchmark return</th>
              <th className={`num ${s.lo}`}>Allocation</th><th className={`num ${s.lo}`}>Selection</th><th className={`num ${s.lo}`}>Interaction</th><th className="num">Total</th>
            </tr>
          </thead>
          <tbody>
            {r.classes.map((c) => (
              <tr key={c.asset_class}>
                <td><strong>{CLASS_LABEL[c.asset_class]}</strong></td>
                <td className={s.lo}>{c.proxy}</td>
                <td className="num">{(c.weight * 100).toFixed(1)}%</td>
                <td className={`num ${s.lo}`}>{(c.target * 100).toFixed(1)}%</td>
                <td className="num">{c.ret === null ? <span className="muted">not held</span> : <Signed value={c.ret}>{pc(c.ret)}</Signed>}</td>
                <td className={`num ${s.lo}`}><Signed value={c.benchRet}>{pc(c.benchRet)}</Signed></td>
                <td className={`num ${s.lo}`}><Signed value={c.allocation}>{pc(c.allocation)}</Signed></td>
                <td className={`num ${s.lo}`}><Signed value={c.selection}>{pc(c.selection)}</Signed></td>
                <td className={`num ${s.lo}`}><Signed value={c.interaction}>{pc(c.interaction)}</Signed></td>
                <td className="num"><strong><Signed value={c.total}>{pc(c.total)}</Signed></strong></td>
              </tr>
            ))}
            <tr className={a.totals}>
              <td>Total</td><td className={s.lo} />
              <td className="num">100%</td><td className={`num ${s.lo}`}>100%</td>
              <td className="num"><Signed value={r.twr}>{pc(r.twr)}</Signed></td>
              <td className={`num ${s.lo}`}><Signed value={r.bench ?? 0}>{pc(r.bench)}</Signed></td>
              <td className={`num ${s.lo}`}><Signed value={e.allocation}>{pc(e.allocation)}</Signed></td>
              <td className={`num ${s.lo}`}><Signed value={e.selection}>{pc(e.selection)}</Signed></td>
              <td className={`num ${s.lo}`}><Signed value={e.interaction}>{pc(e.interaction)}</Signed></td>
              <td className="num"><Signed value={r.active ?? 0}>{pc(r.active)}</Signed></td>
            </tr>
          </tbody>
        </table>
      </div>

      <div className={s.grid2}>
        <Card title="Sources of active return" aside={periodLabel}>
          <div className={a.split}>
            {sources.map((x) => (
              <div key={x.label} className={a.splitRow}>
                <span>{x.label}</span>
                <div className={a.splitTrack} role="img" aria-label={`${x.label} ${pc(x.value)}`}>
                  <div className={`${a.splitFill} ${x.value >= 0 ? a.pos : a.neg}`} style={{ width: `${(Math.abs(x.value) / scale) * 50}%` }} />
                </div>
                <strong><Signed value={x.value}>{pc(x.value)}</Signed></strong>
              </div>
            ))}
          </div>
          <dl className={s.kv} style={{ marginTop: 'var(--s-3)' }}>
            <div><dt>Portfolio, time-weighted</dt><dd>{pc(r.twr)}</dd></div>
            <div><dt>Target mix benchmark</dt><dd>{pc(r.bench)}</dd></div>
            <div><dt>Active return</dt><dd><Signed value={r.active ?? 0}>{pc(r.active)}</Signed></dd></div>
            <div><dt>Left unexplained</dt><dd>{Math.abs(e.residual) < 5e-7 ? '0.00%' : pc(e.residual, 4)}</dd></div>
          </dl>
        </Card>
        <Card title="What the effects mean">
          <dl className={s.kv}>
            <div><dt>Allocation</dt><dd className="muted small" style={{ fontWeight: 400, textAlign: 'right' }}>Holding more or less of a class than its target, and that class beating or trailing the whole benchmark</dd></div>
            <div><dt>Selection</dt><dd className="muted small" style={{ fontWeight: 400, textAlign: 'right' }}>The holdings in a class beating or trailing its benchmark fund, at target weight</dd></div>
            <div><dt>Interaction</dt><dd className="muted small" style={{ fontWeight: 400, textAlign: 'right' }}>The overlap: being overweight where selection was good, or underweight where it was poor</dd></div>
          </dl>
          <p className={a.note}>
            Benchmark: your targets, {targetMix}, rebalanced daily, with dividends included. Weights are the average share of money at work each day.
            Effects are worked out each day (Brinson-Fachler) and linked over the period with Carino’s method so they add up to the active return.
            A class return covers only the days it was held.
            {canEdit && <> <button type="button" className="link" onClick={onEdit}>Change benchmark funds</button></>}
          </p>
        </Card>
      </div>
    </>
  );
}

function HoldingsView({ r, all, base, periodLabel }: { r: Analysis; all: Holding[]; base: string; periodLabel: string }) {
  const best = r.holdings.filter((h) => h.contribution > 0).slice(0, 3);
  const worst = r.holdings.filter((h) => h.contribution < 0).slice(-3).reverse();
  const row = (h: Analysis['holdings'][number]) => (
    <div key={h.symbol}><dt>{h.symbol} <span className="muted small">{(h.weight * 100).toFixed(1)}% weight, {pc(h.ret, 1)}</span></dt><dd><Signed value={h.contribution}>{pc(h.contribution)}</Signed></dd></div>
  );
  const sum = (key: 'realised' | 'unrealised' | 'income' | 'value') => r.holdings.reduce((t, h) => t + h[key], 0);
  const ever = (key: 'realised' | 'unrealised' | 'income' | 'value') => all.reduce((t, h) => t + h[key], 0);
  return (
    <>
      <div className={s.grid2}>
        <Card title="Top and bottom contributors" aside={periodLabel}>
          <div className={a.movers}>
            <div>
              <h4>Added most</h4>
              {best.length ? <dl className={s.kv}>{best.map(row)}</dl> : <p className="muted small">Nothing added to the return.</p>}
            </div>
            <div>
              <h4>Held back</h4>
              {worst.length ? <dl className={s.kv}>{worst.map(row)}</dl> : <p className="muted small">Nothing held the return back.</p>}
            </div>
          </div>
        </Card>
        <Card title="Gains since bought" aside="Your trade prices, average cost">
          <dl className={s.kv}>
            <div><dt>Realised on sales</dt><dd><Signed value={ever('realised')}>{signedMoney(ever('realised'), base)}</Signed></dd></div>
            <div><dt>Unrealised on what is held</dt><dd><Signed value={ever('unrealised')}>{signedMoney(ever('unrealised'), base)}</Signed></dd></div>
            <div><dt>Dividends received</dt><dd><Signed value={ever('income')}>{signedMoney(ever('income'), base)}</Signed></dd></div>
            <div><dt>Total gain</dt><dd><Signed value={ever('realised') + ever('unrealised') + ever('income')}>{signedMoney(ever('realised') + ever('unrealised') + ever('income'), base)}</Signed></dd></div>
            <div><dt>Value at the last close</dt><dd>{money(ever('value'), base)}</dd></div>
          </dl>
        </Card>
      </div>

      <div className="card table-wrap">
        <table className={s.collapse}>
          <thead>
            <tr>
              <th>Holding</th><th className={`num ${s.lo}`}>Weight</th><th className="num">Return</th><th className="num">Contribution</th><th className={`num ${s.lo}`}>Gain in period</th>
              <th className={`num ${s.lo}`}>Realised</th><th className={`num ${s.lo}`}>Unrealised</th><th className={`num ${s.lo}`}>Dividends</th><th className="num">Value now</th>
            </tr>
          </thead>
          <tbody>
            {r.holdings.map((h) => (
              <tr key={h.symbol}>
                <td><strong>{h.symbol}</strong> <span className="muted small">{CLASS_LABEL[h.asset_class]}</span>{h.quantity === 0 && <div className="muted small">Sold</div>}</td>
                <td className={`num ${s.lo}`}>{(h.weight * 100).toFixed(1)}%</td>
                <td className="num"><Signed value={h.ret ?? 0}>{pc(h.ret)}</Signed></td>
                <td className="num"><strong><Signed value={h.contribution}>{pc(h.contribution)}</Signed></strong></td>
                <td className={`num ${s.lo}`}><Signed value={h.gain}>{signedMoney(h.gain, base)}</Signed></td>
                <td className={`num ${s.lo}`}><Signed value={h.realised}>{signedMoney(h.realised, base)}</Signed></td>
                <td className={`num ${s.lo}`}><Signed value={h.unrealised}>{signedMoney(h.unrealised, base)}</Signed></td>
                <td className={`num ${s.lo}`}>{money(h.income, base)}</td>
                <td className="num">{money(h.value, base)}</td>
              </tr>
            ))}
            <tr className={a.totals}>
              <td>Total</td><td className={`num ${s.lo}`}>100%</td>
              <td className="num"><Signed value={r.twr}>{pc(r.twr)}</Signed></td>
              <td className="num"><Signed value={r.twr}>{pc(r.twr)}</Signed></td>
              <td className={`num ${s.lo}`}><Signed value={r.gain}>{signedMoney(r.gain, base)}</Signed></td>
              <td className={`num ${s.lo}`}>{signedMoney(sum('realised'), base)}</td>
              <td className={`num ${s.lo}`}>{signedMoney(sum('unrealised'), base)}</td>
              <td className={`num ${s.lo}`}>{money(sum('income'), base)}</td>
              <td className="num">{money(sum('value'), base)}</td>
            </tr>
          </tbody>
        </table>
      </div>
      <p className={a.note}>
        Contribution is each holding’s share of the portfolio’s time-weighted return: its daily gain over all the money at work, linked over the period so the holdings add up to the total.
        Gain in period includes price moves and dividends. Realised, unrealised and dividends count from each holding’s first trade, at the prices you actually paid and received.
      </p>
    </>
  );
}

function TimeView({ r, benchmark }: { r: Analysis; benchmark: string }) {
  const points = buckets(r.line);
  if (points.length < 2) return <div className="card"><EmptyState compact icon="info" title="Not enough history yet" line="Pick a longer period to see the return build up." /></div>;
  const hasBench = points.every((p) => p.point.bench !== null);
  const hasSpy = points.every((p) => p.point.spy !== null);
  const W = 760, H = 300, pad = { l: 46, r: 16, t: 16, b: 96 };
  const leadTop = H - 78, leadH = 44;
  const values = points.flatMap((p) => [p.point.port, p.point.bench ?? 0, p.point.spy ?? 0, 0]);
  const lo = Math.min(...values), hi = Math.max(...values);
  const span = hi - lo || 1;
  const x = (i: number) => pad.l + (i / (points.length - 1)) * (W - pad.l - pad.r);
  const y = (v: number) => pad.t + (1 - (v - lo + span * 0.05) / (span * 1.1)) * (H - pad.t - pad.b);
  const path = (get: (p: typeof points[number]) => number) => points.map((p, i) => `${i ? 'L' : 'M'}${x(i).toFixed(1)},${y(get(p)).toFixed(1)}`).join(' ');
  const leads = points.map((p) => (p.point.bench !== null ? p.point.port - p.point.bench : 0));
  const leadMax = Math.max(0.01, ...leads.map(Math.abs));
  const step = (W - pad.l - pad.r) / Math.max(1, points.length - 1);
  const ticks = Array.from({ length: 5 }, (_, i) => lo + (span * i) / 4);
  const last = points[points.length - 1].point;
  return (
    <Card title="Cumulative return" aside={hasBench ? `Bars show the lead over the target mix` : 'Benchmark prices missing'}>
      <svg className={a.chart} viewBox={`0 0 ${W} ${H}`} role="img" aria-label={`Cumulative return from ${points[0].label} to ${points[points.length - 1].label}: portfolio ${last.port.toFixed(1)}%${last.bench !== null ? `, target mix ${last.bench.toFixed(1)}%` : ''}${last.spy !== null ? `, ${benchmark} ${last.spy.toFixed(1)}%` : ''}`}>
        {ticks.map((t) => <g key={t}><line className={a.grid} x1={pad.l} x2={W - pad.r} y1={y(t)} y2={y(t)} /><text x={pad.l - 6} y={y(t) + 4} textAnchor="end">{t.toFixed(1)}%</text></g>)}
        <line className={a.zero} x1={pad.l} x2={W - pad.r} y1={y(0)} y2={y(0)} />
        {hasSpy && <path className={a.spy} d={path((p) => p.point.spy!)} />}
        {hasBench && <path className={a.bench} d={path((p) => p.point.bench!)} />}
        <path className={a.port} d={path((p) => p.point.port)} />
        {points.map((p, i) => <circle key={p.point.date} className={a.dot} cx={x(i)} cy={y(p.point.port)} r={3}><title>{`${p.label}: portfolio ${p.point.port.toFixed(2)}%${p.point.bench !== null ? `, target mix ${p.point.bench.toFixed(2)}%` : ''}${p.point.spy !== null ? `, ${benchmark} ${p.point.spy.toFixed(2)}%` : ''}`}</title></circle>)}
        <text x={W - pad.r} y={y(last.port) - 8} textAnchor="end" style={{ fill: 'var(--series-1)', fontWeight: 600 }}>{last.port.toFixed(1)}%</text>
        {hasBench && <line className={a.zero} x1={pad.l} x2={W - pad.r} y1={leadTop + leadH / 2} y2={leadTop + leadH / 2} />}
        {hasBench && points.map((p, i) => {
          const v = leads[i];
          const h = (Math.abs(v) / leadMax) * (leadH / 2);
          const w = Math.min(28, step * 0.6);
          return (
            <g key={`lead-${p.point.date}`}>
              <rect className={v >= 0 ? a.leadUp : a.leadDown} x={x(i) - w / 2} y={v >= 0 ? leadTop + leadH / 2 - h : leadTop + leadH / 2} width={w} height={Math.max(1, h)} rx={2} />
              <text className={a.leadLabel} x={x(i)} y={leadTop - 4} textAnchor="middle" style={{ fill: v >= 0 ? 'var(--good)' : 'var(--danger)' }}>{`${v >= 0 ? '+' : ''}${v.toFixed(1)}`}</text>
            </g>
          );
        })}
        {points.map((p, i) => <text key={`m-${p.point.date}`} x={x(i)} y={H - 10} textAnchor="middle">{p.label}</text>)}
      </svg>
      <div className={a.legend}>
        <span><i /> Portfolio (time-weighted)</span>
        {hasBench && <span><i className={a.bench} /> Target mix</span>}
        {hasSpy && <span><i className={a.spy} /> {benchmark}</span>}
        {hasBench && <span><i className={a.lead} /> Lead over the target mix, in % points</span>}
      </div>
    </Card>
  );
}

function ProxyForm({ proxies, onClose, onSaved }: { proxies: Proxies; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState<Proxies>(proxies);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (ev: FormEvent) => {
    ev.preventDefault();
    run(async () => {
      try {
        await rpc('treasury', 'set_attr_proxies', { p_proxies: form });
        toast.success('Benchmark funds saved', { detail: 'Attribution is worked out again.' });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Benchmark funds" onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">The benchmark is your target mix. Each asset class in it is priced by one fund, with dividends included. Pick a broad, low-cost fund for each.</p>
        <div className={a.proxyGrid}>
          {ORDER.map((c) => (
            <label key={c}>{CLASS_LABEL[c]}
              <input required maxLength={15} value={form[c]} onChange={(ev) => setForm((now) => ({ ...now, [c]: ev.target.value.toUpperCase() }))} placeholder={DEFAULT_PROXIES[c]} aria-label={`Benchmark fund for ${lower(CLASS_LABEL[c])}`} />
            </label>
          ))}
        </div>
        <p className="muted small">Suggested: VTI or SPY for equities, AGG for bonds, BIL or SGOV for cash, GLD for alternatives.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

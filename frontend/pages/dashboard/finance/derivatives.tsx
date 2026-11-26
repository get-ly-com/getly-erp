import { FormEvent, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card, FinancePage, Signed, Stat, Tabs } from '@/components/FinanceKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import {
  ConeRow, CurvePoint, DerivBook, DerivPosition, OptionQuote, OptionType, OptionsData, Valued,
  addDaysIso, atmVol, binomialTree, contractLabel, daysTo, intrinsic, mid, priceOption, rateAt,
  realisedVol, smile, valuePosition, volCone, yearsTo
} from '@/lib/derivatives';
import { usd } from '@/lib/finance';
import type { Quote } from '@/lib/portfolio';
import { money, shortDay } from '@/lib/treasury';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/finance.module.css';
import d from '@/styles/finance-derivatives.module.css';

export default function Derivatives() {
  return <AppShell><DerivativesApp /></AppShell>;
}

type View = 'pricer' | 'volatility' | 'positions' | 'hedging';
type Window = 30 | 90 | 252;
type Market = { curve: { date: string; points: CurvePoint[] } | null; fx: { date: string; rates: Record<string, number> } | null; errors: string[] };

const LINE = 'Price options on live market data, read real volatility, and value and hedge the company’s positions.';
const WINDOWS: { id: Window; label: string }[] = [{ id: 30, label: '30 days' }, { id: 90, label: '90 days' }, { id: 252, label: '1 year' }];
const pct = (v: number, digits = 1) => `${(v * 100).toFixed(digits)}%`;
const signedMoney = (v: number, base: string, digits = 0) => `${v > 0 ? '+' : v < 0 ? '-' : ''}${money(Math.abs(v), base, digits)}`;
const closesOf = (q?: Quote) => (q ? q.history.map(([, c]) => c) : []);
const stepFor = (spot: number) => (spot >= 200 ? 5 : spot >= 50 ? 1 : 0.5);
const roundTo = (v: number, step: number) => Math.round(v / step) * step;

async function fetchQuotes(symbols: string[]) {
  if (!symbols.length) return { quotes: {} as Record<string, Quote>, missing: [] as string[] };
  const response = await fetch(`/api/finance/quotes?range=2y&symbols=${symbols.map(encodeURIComponent).join(',')}`);
  if (!response.ok) throw new Error('Prices aren’t available right now');
  return response.json() as Promise<{ quotes: Record<string, Quote>; missing: string[] }>;
}

async function fetchOptions(symbol: string, target?: string): Promise<OptionsData | null> {
  try {
    const response = await fetch(`/api/finance/options?symbol=${encodeURIComponent(symbol)}${target ? `&target=${target}` : ''}`);
    if (!response.ok) return null;
    return await response.json();
  } catch {
    return null;
  }
}

function DerivativesApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [view, setView] = useState<View>('pricer');
  const [book, setBook] = useState<DerivBook | null>(null);
  const [error, setError] = useState('');
  const [market, setMarket] = useState<Market | null>(null);
  const [quotes, setQuotes] = useState<Record<string, Quote>>({});
  const [missing, setMissing] = useState<string[]>([]);
  const [chains, setChains] = useState<Record<string, OptionsData | null>>({});
  const [targeted, setTargeted] = useState<Record<string, OptionsData | null>>({});
  const [ticker, setTicker] = useState('');
  const [window, setWindow] = useState<Window>(30);
  const [editing, setEditing] = useState<Partial<DerivPosition> | null>(null);
  const asked = useRef(new Set<string>());

  const needQuotes = useCallback((symbols: string[]) => {
    const todo = symbols.filter((x) => x && !asked.current.has(`q:${x}`));
    if (!todo.length) return;
    todo.forEach((x) => asked.current.add(`q:${x}`));
    fetchQuotes(todo)
      .then((r) => { setQuotes((now) => ({ ...now, ...r.quotes })); setMissing((now) => Array.from(new Set([...now.filter((m) => !r.quotes[m]), ...r.missing]))); })
      .catch(() => setMissing((now) => Array.from(new Set([...now, ...todo]))));
  }, []);

  const needChain = useCallback((symbol: string) => {
    if (!symbol || asked.current.has(`c:${symbol}`)) return;
    asked.current.add(`c:${symbol}`);
    fetchOptions(symbol).then((c) => setChains((now) => ({ ...now, [symbol]: c })));
  }, []);

  const needTarget = useCallback((symbol: string, expiry: string) => {
    const key = `${symbol}|${expiry}`;
    if (asked.current.has(`t:${key}`)) return;
    asked.current.add(`t:${key}`);
    fetchOptions(symbol, expiry).then((c) => setTargeted((now) => ({ ...now, [key]: c })));
  }, []);

  const load = useCallback(async () => {
    try {
      const b = await rpc<DerivBook>('treasury', 'deriv_book');
      setBook(b);
      setError('');
      const equities = b.holdings.filter((h) => h.asset_class === 'equity').map((h) => h.symbol);
      setTicker((now) => now || (equities.includes('AAPL') ? 'AAPL' : equities[0] || 'SPY'));
      needQuotes([...b.positions.map((p) => p.symbol), ...b.holdings.map((h) => h.symbol)]);
      b.positions.filter((p) => yearsTo(p.expiry) > 0).forEach((p) => needTarget(p.symbol, p.expiry));
    } catch (err: any) {
      setError(err.message);
    }
  }, [needQuotes, needTarget]);

  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    fetch('/api/finance/market?base=USD').then((r) => r.json())
      .then((m) => setMarket({ curve: m.curve, fx: m.fx, errors: m.errors || [] }))
      .catch(() => setMarket({ curve: null, fx: null, errors: ['Treasury yields', 'FX rates'] }));
  }, []);
  useEffect(() => { if (ticker) { needQuotes([ticker]); needChain(ticker); } }, [ticker, needQuotes, needChain]);

  // Dividend yield per ticker, from whichever option quotes we already have
  const divs = useMemo(() => {
    const out: Record<string, number> = {};
    [...Object.values(chains), ...Object.values(targeted)].forEach((c) => { if (c && c.dividendYield !== null) out[c.symbol] = c.dividendYield; });
    return out;
  }, [chains, targeted]);

  if (error) {
    return <FinancePage title="Derivatives" line={LINE}><ErrorNotice title="Derivatives didn’t load" message={error} onRetry={load} /></FinancePage>;
  }
  if (!book || !market) {
    return <FinancePage title="Derivatives" line={LINE}><SkeletonStats count={4} /><SkeletonTable rows={5} columns={6} /></FinancePage>;
  }

  const curve = market.curve?.points || null;
  const tq = quotes[ticker];
  const live = (
    <>
      Live market data: prices and history from Yahoo Finance{tq?.time ? ` (${new Date(tq.time).toLocaleString('en-US', { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' })})` : ''}, US Treasury curve{market.curve ? ` of ${shortDay(market.curve.date)}` : ''}, ECB FX rates. {book.positions.length} option {book.positions.length === 1 ? 'position' : 'positions'} recorded.
      {market.errors.length > 0 && <> Not available right now: {market.errors.join(', ')}.</>}
    </>
  );
  const expiringSoon = book.positions.filter((p) => { const d = yearsTo(p.expiry) * 365; return d > 0 && d <= 14; });
  const expired = book.positions.filter((p) => yearsTo(p.expiry) <= 0);
  const noQuote = Array.from(new Set(book.positions.map((p) => p.symbol))).filter((sym) => missing.includes(sym));
  const actions = canEdit ? <button className="primary" onClick={() => setEditing({})}><Icon name="plus" size={16} /> Record option</button> : undefined;

  return (
    <FinancePage title="Derivatives" line={LINE} actions={actions} live={live}>
      <p className="sr-only" role="status" aria-live="polite">{book.positions.length} option {book.positions.length === 1 ? 'position' : 'positions'} recorded{ticker ? `, pricing ${ticker}` : ''}</p>
      {(expiringSoon.length > 0 || expired.length > 0 || noQuote.length > 0) && (
        <div className={`card ${s.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {expiringSoon.length > 0 && <li><b>{expiringSoon.length}</b> {expiringSoon.length === 1 ? 'option expires' : 'options expire'} within 14 days: {expiringSoon.slice(0, 3).map((p) => contractLabel(p)).join(', ')}. Decide whether to roll, exercise or let {expiringSoon.length === 1 ? 'it' : 'them'} lapse. <button type="button" className="link" onClick={() => setView('positions')}>Show positions</button></li>}
            {expired.length > 0 && <li><b>{expired.length}</b> expired {expired.length === 1 ? 'position is' : 'positions are'} still recorded. Settle and remove {expired.length === 1 ? 'it' : 'them'} so the book shows only live risk.</li>}
            {noQuote.length > 0 && <li>No live price for <b>{noQuote.join(', ')}</b>, so {noQuote.length === 1 ? 'its options are' : 'their options are'} not valued right now.</li>}
          </ul>
        </div>
      )}
      <Tabs<View> value={view} onChange={setView} options={[
        { id: 'pricer', label: 'Option pricer' }, { id: 'volatility', label: 'Volatility' },
        { id: 'positions', label: 'Positions' }, { id: 'hedging', label: 'Hedging' }
      ]} />

      {(view === 'pricer' || view === 'volatility') && (
        <TickerPicker ticker={ticker} onChange={setTicker} quote={tq} missing={missing.includes(ticker)}
          suggestions={Array.from(new Set([...book.holdings.filter((h) => h.asset_class === 'equity').map((h) => h.symbol), ...book.positions.map((p) => p.symbol), 'SPY']))} />
      )}

      {view === 'pricer' && <Pricer key={ticker} ticker={ticker} quote={tq} missing={missing.includes(ticker)} chain={chains[ticker]} curve={curve} window={window} setWindow={setWindow} dividend={divs[ticker]} />}
      {view === 'volatility' && <Volatility ticker={ticker} quote={tq} missing={missing.includes(ticker)} chain={chains[ticker]} loadingChain={!(ticker in chains)} curve={curve} window={window} setWindow={setWindow} dividend={divs[ticker] ?? 0} />}
      {view === 'positions' && (
        <Positions book={book} quotes={quotes} missing={missing} targeted={targeted} curve={curve} market={market} window={window} setWindow={setWindow} divs={divs}
          canEdit={canEdit} onEdit={setEditing} reload={load} />
      )}
      {view === 'hedging' && <Hedging book={book} quotes={quotes} curve={curve} window={window} setWindow={setWindow} targeted={targeted} needTarget={needTarget} />}

      {editing && <PositionForm preset={editing} base={book.base} quotes={quotes} curve={curve} onClose={() => setEditing(null)}
        onSaved={() => { setEditing(null); asked.current.forEach((k) => k.startsWith('t:') && asked.current.delete(k)); load(); }} />}
    </FinancePage>
  );
}

function TickerPicker({ ticker, onChange, quote, missing, suggestions }: { ticker: string; onChange: (t: string) => void; quote?: Quote; missing: boolean; suggestions: string[] }) {
  const [text, setText] = useState(ticker);
  useEffect(() => setText(ticker), [ticker]);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    const t = text.trim().toUpperCase();
    if (/^[A-Z0-9][A-Z0-9.\-^=]{0,14}$/.test(t)) onChange(t);
  };
  return (
    <form className={d.picker} onSubmit={submit}>
      <input aria-label="Ticker" value={text} maxLength={15} onChange={(e) => setText(e.target.value.toUpperCase())} placeholder="Ticker" />
      <button type="submit">Price it</button>
      <div className={d.chips}>
        {suggestions.map((x) => <button type="button" key={x} className={`small ${x === ticker ? d.on : ''}`} onClick={() => onChange(x)}>{x}</button>)}
      </div>
      <span className="muted small">
        {missing ? `No price found for ${ticker}. Check the ticker.` : quote ? <>{quote.name || ticker} · {usd(quote.price, 2)}</> : 'Loading the price…'}
      </span>
    </form>
  );
}

function WindowPicker({ value, onChange }: { value: Window; onChange: (w: Window) => void }) {
  return (
    <label>Realised volatility over
      <select value={value} onChange={(e) => onChange(Number(e.target.value) as Window)}>
        {WINDOWS.map((w) => <option key={w.id} value={w.id}>{w.label}</option>)}
      </select>
    </label>
  );
}

// ---------- Pricer ----------

type Overrides = Partial<{ S: number; K: number; sigma: number; r: number; q: number }>;

function Pricer({ ticker, quote, missing, chain, curve, window, setWindow, dividend }: {
  ticker: string; quote?: Quote; missing: boolean; chain?: OptionsData | null; curve: CurvePoint[] | null; window: Window; setWindow: (w: Window) => void; dividend?: number;
}) {
  const [type, setType] = useState<OptionType>('call');
  const [side, setSide] = useState<'long' | 'short'>('long');
  const [days, setDays] = useState(91);
  const [over, setOver] = useState<Overrides>({});

  if (missing) return <div className="card"><EmptyState icon="error" title={`No price for ${ticker}`} line="Check the ticker, or try another one." /></div>;
  if (!quote) return <SkeletonTable rows={4} columns={4} />;

  const spot = quote.price;
  const liveSigma = realisedVol(closesOf(quote), window);
  const T = days / 365;
  const liveR = rateAt(curve, T);
  const S = over.S ?? spot;
  const K = over.K ?? roundTo(spot, stepFor(spot));
  const sigma = over.sigma ?? liveSigma ?? 0.25;
  const r = over.r ?? liveR ?? 0;
  const q = over.q ?? dividend ?? 0;
  const input = { S, K, T, r, sigma, type };
  const bs = priceOption(input, q);
  const tree = binomialTree(input, q, 150, true);
  const european = binomialTree(input, q, 150, false);
  const intr = intrinsic(type, S, K);
  const expiry = addDaysIso(days);

  // Nearest listed contract, to compare with the model
  const listed = chain?.chains.reduce<{ expiry: string; quote: OptionQuote } | null>((best, c) => {
    const o = (type === 'call' ? c.calls : c.puts).find((x) => x.strike === K);
    if (!o || mid(o) === null) return best;
    return !best || Math.abs(daysTo(c.expiry) - days) < Math.abs(daysTo(best.expiry) - days) ? { expiry: c.expiry, quote: o } : best;
  }, null);

  const set = (key: keyof Overrides) => (e: React.ChangeEvent<HTMLInputElement>) => setOver((now) => ({ ...now, [key]: Number(e.target.value) }));
  const changed = Object.keys(over).length > 0;
  const mark = (key: keyof Overrides) => (over[key] !== undefined ? <span className={d.changed}>changed by you</span> : null);

  return (
    <>
      <Card title="Inputs" aside={changed ? <button className="small" onClick={() => setOver({})}>Back to live inputs</button> : 'Live inputs, drag to try other values'}>
        <div className={d.controls} style={{ marginBottom: 16 }}>
          <div className="tabs">
            {(['call', 'put'] as const).map((t) => <button key={t} className={type === t ? 'active' : ''} onClick={() => setType(t)}>{t === 'call' ? 'Call' : 'Put'}</button>)}
          </div>
          <div className="tabs">
            {(['long', 'short'] as const).map((x) => <button key={x} className={side === x ? 'active' : ''} onClick={() => setSide(x)}>{x === 'long' ? 'Buy it' : 'Write it'}</button>)}
          </div>
          <WindowPicker value={window} onChange={(w) => { setWindow(w); setOver(({ sigma, ...rest }) => rest); }} />
        </div>
        <div className={s.inputs}>
          <label>Share price <span className={s.inputValue}>{usd(S, 2)}</span><input type="range" min={spot * 0.5} max={spot * 1.5} step={spot / 200} value={S} onChange={set('S')} /></label>
          <label>Strike <span className={s.inputValue}>{usd(K, 2)} <span className="muted small">{((K / S) * 100).toFixed(0)}% of price</span></span><input type="range" min={roundTo(spot * 0.5, stepFor(spot))} max={roundTo(spot * 1.5, stepFor(spot))} step={stepFor(spot)} value={K} onChange={set('K')} /></label>
          <label>Time to expiry <span className={s.inputValue}>{days} days <span className="muted small">{shortDay(expiry)} {expiry.slice(0, 4)}</span></span><input type="range" min={1} max={730} step={1} value={days} onChange={(e) => setDays(Number(e.target.value))} /></label>
          <label>Risk-free rate <span className={s.inputValue}>{pct(r, 2)}</span><input type="range" min={0} max={0.1} step={0.0005} value={r} onChange={set('r')} /></label>
          <label>Volatility <span className={s.inputValue}>{pct(sigma, 1)}</span><input type="range" min={0.03} max={1.5} step={0.005} value={sigma} onChange={set('sigma')} /></label>
          <label>Dividend yield (%)<input type="number" min={0} max={20} step={0.01} value={Number((q * 100).toFixed(3))} onChange={(e) => setOver((now) => ({ ...now, q: Math.max(0, Number(e.target.value) || 0) / 100 }))} /></label>
        </div>
        <ul className={d.sources}>
          <li>Share price: {ticker} last {usd(spot, 2)} from Yahoo Finance {mark('S')}</li>
          <li>Volatility: {liveSigma !== null ? `${pct(liveSigma)} realised over the past ${WINDOWS.find((w) => w.id === window)!.label}, from daily closes` : 'not enough price history, so 25% is used'} {mark('sigma')}</li>
          <li>Risk-free rate: {liveR !== null ? `${pct(liveR, 2)} from the US Treasury curve at ${days} days` : 'Treasury curve not available right now, so 0% is used'} {mark('r')}</li>
          <li>Dividend yield: {dividend !== undefined ? `${pct(dividend, 2)} from Yahoo Finance` : chain === null ? 'not available, so 0% is used unless you enter one' : 'loading…'} {mark('q')}</li>
        </ul>
      </Card>

      <div className={s.grid2}>
        <Card title="Black-Scholes price" aside={`European ${type}, per share`}>
          <div className={s.price}>{usd(bs.price, 2)}</div>
          <dl className={s.kv} style={{ marginTop: 12 }}>
            <div><dt>One contract (100 shares)</dt><dd>{usd(bs.price * 100, 2)}</dd></div>
            <div><dt>Intrinsic value</dt><dd>{usd(intr, 2)}</dd></div>
            <div><dt>Time value</dt><dd>{usd(bs.price - intr, 2)}</dd></div>
            <div><dt>d1 / d2</dt><dd>{bs.d1.toFixed(4)} / {bs.d2.toFixed(4)}</dd></div>
            <div><dt>Listed price</dt><dd>{listed
              ? <>{usd(mid(listed.quote)!, 2)} <span className="muted small">mid, {shortDay(listed.expiry)} {listed.expiry.slice(0, 4)} expiry</span></>
              : <span className="muted small">{chain === undefined ? 'Loading…' : chain === null ? 'No listed quotes' : 'No listed contract at this strike'}</span>}</dd></div>
          </dl>
        </Card>
        <Card title="Binomial tree" aside="150 steps, Cox-Ross-Rubinstein">
          <dl className={s.kv}>
            <div><dt>American price</dt><dd>{usd(tree.price, 2)}</dd></div>
            <div><dt>European price</dt><dd>{usd(european.price, 2)}</dd></div>
            <div><dt>Early exercise premium</dt><dd>{usd(tree.price - european.price, 4)}</dd></div>
            <div><dt>Up / down factor</dt><dd>{tree.u.toFixed(4)} / {tree.d.toFixed(4)}</dd></div>
            <div><dt>Risk-neutral probability</dt><dd>{(tree.p * 100).toFixed(2)}%</dd></div>
          </dl>
        </Card>
      </div>

      <div className={s.grid3}>
        {[
          { name: 'Delta', value: bs.delta.toFixed(4), line: 'Price change for a $1 move in the share' },
          { name: 'Gamma', value: bs.gamma.toFixed(4), line: 'Delta change for a $1 move' },
          { name: 'Vega', value: bs.vega.toFixed(4), line: 'Price change per volatility point' },
          { name: 'Theta', value: bs.theta.toFixed(4), line: 'Price change per day' },
          { name: 'Rho', value: bs.rho.toFixed(4), line: 'Price change for rates 1% higher' }
        ].map((g) => (
          <div key={g.name} className={`card ${s.greek}`}>
            <span className={s.greekName}>{g.name}</span>
            <span className={s.greekValue}>{g.value}</span>
            <span className="muted small">{g.line}</span>
          </div>
        ))}
      </div>

      <PayoffCharts type={type} side={side} S={S} K={K} T={T} r={r} sigma={sigma} q={q} premium={bs.price} />
    </>
  );
}

function PayoffCharts({ type, side, S, K, T, r, sigma, q, premium }: { type: OptionType; side: 'long' | 'short'; S: number; K: number; T: number; r: number; sigma: number; q: number; premium: number }) {
  const sign = side === 'long' ? 1 : -1;
  const lo = Math.min(S, K) * 0.7, hi = Math.max(S, K) * 1.3;
  const xs = Array.from({ length: 121 }, (_, i) => lo + ((hi - lo) * i) / 120);
  const today = xs.map((x) => priceOption({ S: x, K, T, r, sigma, type }, q).price);
  const atExpiry = xs.map((x) => intrinsic(type, x, K));
  const breakeven = type === 'call' ? K + premium : K - premium;
  const markers = [{ x: S, label: 'Price now' }, { x: K, label: 'Strike' }, ...(breakeven > lo && breakeven < hi ? [{ x: breakeven, label: 'Break-even' }] : [])];
  const perContract = (v: number) => v * 100;

  return (
    <div className={s.grid2}>
      <Card title="Profit or loss at expiry" aside={`One contract, ${side === 'long' ? 'bought' : 'written'} at ${usd(premium, 2)}`}>
        <LineChart xs={xs} zero markers={markers} xFormat={(v) => usd(v, 0)} yFormat={(v) => usd(v, 0)}
          series={[
            { values: atExpiry.map((v) => perContract(sign * (v - premium))), cls: d.c1, label: 'At expiry' },
            { values: today.map((v) => perContract(sign * (v - premium))), cls: `${d.c2} ${d.dashed}`, label: 'If it moved today' }
          ]} />
        <p className={s.source}>
          Break-even {usd(breakeven, 2)}. {side === 'long'
            ? `Most you can lose is the premium, ${usd(premium * 100, 0)} a contract.`
            : type === 'call' ? 'Writing a call without owning the shares has no limit on the loss.' : `Most you can lose is ${usd((K - premium) * 100, 0)} a contract, if the share falls to zero.`}
        </p>
      </Card>
      <Card title="Option price against the share price" aside="Per share">
        <LineChart xs={xs} markers={markers.slice(0, 2)} xFormat={(v) => usd(v, 0)} yFormat={(v) => usd(v, v < 10 ? 2 : 0)}
          series={[
            { values: today, cls: d.c1, label: `Today, ${Math.round(T * 365)} days left` },
            { values: atExpiry, cls: `${d.c2} ${d.dashed}`, label: 'At expiry' }
          ]} />
        <p className={s.source}>The gap between the lines is time value. It shrinks to nothing by expiry.</p>
      </Card>
    </div>
  );
}

// ---------- Charts ----------

type Series = { values: (number | null)[]; cls: string; label: string; dots?: boolean; noLine?: boolean };

function LineChart({ xs, series, markers = [], zero, xFormat, yFormat, height = 240, band, legend = true }: {
  xs: number[]; series: Series[]; markers?: { x: number; label: string }[]; zero?: boolean;
  xFormat: (v: number) => string; yFormat: (v: number) => string; height?: number; band?: { lo: number[]; hi: number[] }; legend?: boolean;
}) {
  const W = 640, H = height, pad = { l: 58, r: 14, t: 18, b: 28 };
  const all = series.flatMap((x) => x.values).concat(band ? [...band.lo, ...band.hi] : []).filter((v): v is number => v !== null && Number.isFinite(v));
  if (!all.length || xs.length < 2) return <p className="muted">Not enough data to draw this yet.</p>;
  let lo = Math.min(...all, zero ? 0 : Infinity), hi = Math.max(...all, zero ? 0 : -Infinity);
  if (hi - lo < 1e-9) { hi += 1; lo -= 1; }
  const padY = (hi - lo) * 0.08;
  lo -= padY; hi += padY;
  const x0 = Math.min(...xs), x1 = Math.max(...xs);
  const x = (v: number) => pad.l + ((v - x0) / (x1 - x0 || 1)) * (W - pad.l - pad.r);
  const y = (v: number) => pad.t + (1 - (v - lo) / (hi - lo)) * (H - pad.t - pad.b);
  const path = (values: (number | null)[]) => {
    let out = '', pen = false;
    values.forEach((v, i) => {
      if (v === null || !Number.isFinite(v)) { pen = false; return; }
      out += `${pen ? 'L' : 'M'}${x(xs[i]).toFixed(1)},${y(v).toFixed(1)} `;
      pen = true;
    });
    return out;
  };
  const yTicks = Array.from({ length: 5 }, (_, i) => lo + ((hi - lo) * i) / 4);
  const xTicks = Array.from({ length: 5 }, (_, i) => x0 + ((x1 - x0) * i) / 4);
  return (
    <>
      <svg className={d.chart} viewBox={`0 0 ${W} ${H}`} role="img" aria-label={`${series.map((sr) => { const v = sr.values.filter((n): n is number => n !== null && Number.isFinite(n)); return v.length ? `${sr.label} from ${yFormat(v[0])} to ${yFormat(v[v.length - 1])}, range ${yFormat(Math.min(...v))} to ${yFormat(Math.max(...v))}` : sr.label; }).join('; ')}, across ${xFormat(x0)} to ${xFormat(x1)}`}>
        {yTicks.map((t, i) => <g key={i}><line className={d.grid} x1={pad.l} x2={W - pad.r} y1={y(t)} y2={y(t)} /><text x={pad.l - 6} y={y(t) + 4} textAnchor="end">{yFormat(t)}</text></g>)}
        {xTicks.map((t, i) => <text key={i} x={x(t)} y={H - 8} textAnchor={i === 0 ? 'start' : i === 4 ? 'end' : 'middle'}>{xFormat(t)}</text>)}
        {zero && lo < 0 && hi > 0 && <line className={d.zero} x1={pad.l} x2={W - pad.r} y1={y(0)} y2={y(0)} />}
        {band && <path className={d.band} d={`${band.hi.map((v, i) => `${i ? 'L' : 'M'}${x(xs[i])},${y(v)}`).join(' ')} ${[...band.lo].reverse().map((v, i) => `L${x(xs[xs.length - 1 - i])},${y(v)}`).join(' ')} Z`} />}
        {markers.filter((m) => m.x >= x0 && m.x <= x1).map((m, i) => (
          <g key={m.label}>
            <line className={d.marker} x1={x(m.x)} x2={x(m.x)} y1={pad.t} y2={H - pad.b} />
            <text className={d.markerLabel} x={x(m.x) + 4} y={pad.t + 10 + i * 13}>{m.label}</text>
          </g>
        ))}
        {series.map((sr) => (
          <g key={sr.label}>
            {!sr.noLine && <path className={sr.cls} d={path(sr.values)} />}
            {sr.dots && sr.values.map((v, i) => v !== null && Number.isFinite(v) ? <circle key={i} className={`${sr.cls} ${d.dot}`} cx={x(xs[i])} cy={y(v)} r={3.5} /> : null)}
          </g>
        ))}
      </svg>
      {legend && (
        <div className={d.legend}>
          {series.map((sr) => <span key={sr.label} className={sr.cls.split(' ').map((c) => (c === d.c1 ? d.k1 : c === d.c2 ? d.k2 : c === d.c3 ? d.k3 : c === d.c4 ? d.k4 : '')).join(' ')}><i className={sr.cls.includes(d.dashed) ? d.dashed : ''} /> <span className="muted">{sr.label}</span></span>)}
        </div>
      )}
    </>
  );
}

// ---------- Volatility ----------

function Volatility({ ticker, quote, missing, chain, loadingChain, curve, window, setWindow, dividend }: {
  ticker: string; quote?: Quote; missing: boolean; chain?: OptionsData | null; loadingChain: boolean; curve: CurvePoint[] | null; window: Window; setWindow: (w: Window) => void; dividend: number;
}) {
  const [expiry, setExpiry] = useState('');
  const closes = closesOf(quote);
  const cone = useMemo(() => volCone(closes), [quote]); // eslint-disable-line react-hooks/exhaustive-deps
  const realised = realisedVol(closes, window);

  const smiles = useMemo(() => {
    if (!chain) return [];
    return chain.chains.map((c) => {
      const T = yearsTo(c.expiry);
      const points = smile(c, chain.spot, rateAt(curve, T) ?? 0, dividend);
      return { expiry: c.expiry, days: daysTo(c.expiry), points, atm: atmVol(points, chain.spot) };
    }).filter((x) => x.points.length >= 3 && x.days > 0);
  }, [chain, curve, dividend]);

  if (missing) return <div className="card"><EmptyState icon="error" title={`No price for ${ticker}`} line="Check the ticker, or try another one." /></div>;
  if (!quote) return <SkeletonTable rows={4} columns={4} />;

  const chosen = smiles.find((x) => x.expiry === expiry) || smiles.find((x) => x.days >= 25) || smiles[0];

  return (
    <>
      {loadingChain
        ? <SkeletonTable rows={3} columns={4} />
        : smiles.length === 0
          ? <div className={d.notice}><Icon name="info" size={16} /> Listed option quotes for {ticker} aren’t available right now, so there is no implied volatility to show. Realised volatility from the share’s own price history is below.</div>
          : (
            <div className={s.grid2}>
              <Card title="Volatility smile" aside={
                <select aria-label="Expiry" value={chosen!.expiry} onChange={(e) => setExpiry(e.target.value)}>
                  {smiles.map((x) => <option key={x.expiry} value={x.expiry}>{shortDay(x.expiry)} {x.expiry.slice(0, 4)} ({x.days} days)</option>)}
                </select>
              }>
                <LineChart xs={chosen!.points.map((p) => p.strike)} xFormat={(v) => usd(v, 0)} yFormat={(v) => pct(v, 0)}
                  markers={[{ x: chain!.spot, label: 'Price now' }]}
                  series={[
                    { values: chosen!.points.map((p) => p.iv), cls: d.c1, label: 'Implied volatility by strike', dots: true },
                    ...(realised !== null ? [{ values: chosen!.points.map(() => realised), cls: `${d.c2} ${d.dashed}`, label: `Realised, past ${WINDOWS.find((w) => w.id === window)!.label}` }] : [])
                  ]} />
                <p className={s.source}>Worked out from the middle of the bid and ask of out-of-the-money puts (below the price) and calls (above), {chain!.time ? `quoted ${new Date(chain!.time).toLocaleString('en-US', { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' })}` : 'latest quotes'}, with the Treasury rate at that expiry and a {pct(dividend, 2)} dividend yield.</p>
              </Card>
              <Card title="Term structure" aside="At-the-money implied volatility by expiry">
                <LineChart xs={smiles.map((x) => x.days)} xFormat={(v) => `${Math.round(v)}d`} yFormat={(v) => pct(v, 0)}
                  series={[
                    { values: smiles.map((x) => x.atm), cls: d.c1, label: 'At-the-money implied', dots: true },
                    ...(realised !== null ? [{ values: smiles.map(() => realised), cls: `${d.c2} ${d.dashed}`, label: `Realised, past ${WINDOWS.find((w) => w.id === window)!.label}` }] : [])
                  ]} />
                <dl className={s.kv} style={{ marginTop: 8 }}>
                  {smiles.map((x) => <div key={x.expiry}><dt>{shortDay(x.expiry)} {x.expiry.slice(0, 4)} <span className="muted small">{x.days} days</span></dt><dd>{x.atm !== null ? pct(x.atm) : '-'}</dd></div>)}
                </dl>
              </Card>
            </div>
          )}

      <Card title="Realised volatility cone" aside={<WindowPicker value={window} onChange={setWindow} />}>
        {cone.length === 0 ? <p className="muted">Not enough price history for {ticker} yet.</p> : (
          <>
            <LineChart xs={cone.map((c) => c.window)} xFormat={(v) => `${Math.round(v)} days`} yFormat={(v) => pct(v, 0)}
              band={{ lo: cone.map((c) => c.q25), hi: cone.map((c) => c.q75) }}
              series={[
                { values: cone.map((c) => c.max), cls: `${d.c4} ${d.dashed}`, label: 'Highest' },
                { values: cone.map((c) => c.median), cls: d.c4, label: 'Middle (shaded: middle half)' },
                { values: cone.map((c) => c.min), cls: `${d.c4} ${d.dashed}`, label: 'Lowest' },
                { values: cone.map((c) => c.current), cls: d.c1, label: 'Now', dots: true }
              ]} />
            <ConeTable rows={cone} />
            <p className={s.source}>Annualised volatility of {ticker}’s daily returns over every rolling window in the past two years of Yahoo Finance prices. Where “now” sits against the range shows whether the share is calm or jumpy by its own standards.</p>
          </>
        )}
      </Card>
    </>
  );
}

function ConeTable({ rows }: { rows: ConeRow[] }) {
  return (
    <div className="table-wrap" style={{ marginTop: 12 }}>
      <table>
        <thead><tr><th>Window</th><th className="num">Now</th><th className="num">Lowest</th><th className="num">Middle</th><th className="num">Highest</th><th className="num">Now against the range</th></tr></thead>
        <tbody>
          {rows.map((c) => (
            <tr key={c.window}>
              <td>{c.window} trading days</td>
              <td className="num"><strong>{pct(c.current)}</strong></td>
              <td className="num">{pct(c.min)}</td>
              <td className="num">{pct(c.median)}</td>
              <td className="num">{pct(c.max)}</td>
              <td className="num">{c.max > c.min ? `${Math.round(((c.current - c.min) / (c.max - c.min)) * 100)}%` : '-'}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

// ---------- Positions ----------

function Positions({ book, quotes, missing, targeted, curve, market, window, setWindow, divs, canEdit, onEdit, reload }: {
  book: DerivBook; quotes: Record<string, Quote>; missing: string[]; targeted: Record<string, OptionsData | null>; curve: CurvePoint[] | null; market: Market;
  window: Window; setWindow: (w: Window) => void; divs: Record<string, number>; canEdit: boolean; onEdit: (p: Partial<DerivPosition>) => void; reload: () => void;
}) {
  const { busy, run } = useSubmit();
  const base = book.base;
  const priced = book.positions.every((p) => quotes[p.symbol] || missing.includes(p.symbol));

  const rows: Valued[] = useMemo(() => book.positions.map((p) => {
    const q = quotes[p.symbol];
    const T = yearsTo(p.expiry);
    const chainData = targeted[`${p.symbol}|${p.expiry}`];
    const c = chainData?.chains.find((x) => x.expiry === p.expiry);
    const chainQuote = c ? (p.option_type === 'call' ? c.calls : c.puts).find((o) => o.strike === Number(p.strike)) : null;
    return valuePosition(p, {
      spot: q?.price ?? null, closes: q?.history || [], sigma: q ? realisedVol(closesOf(q), window) : null,
      r: rateAt(curve, T) ?? 0, q: divs[p.symbol] ?? 0, chainQuote
    });
  }), [book.positions, quotes, targeted, curve, window, divs]);

  const remove = (p: DerivPosition) => {
    if (!globalThis.confirm(`Delete ${contractLabel(p)}?`)) return;
    run(async () => {
      try {
        await rpc('treasury', 'deriv_delete_position', { p_id: p.id });
        toast.success('Position deleted');
        reload();
      } catch (err: any) { toast.error('It wasn’t deleted', { detail: err.message }); }
    });
  };

  const open = rows.filter((r) => !r.expired);
  const sum = (key: 'marketValue' | 'pnl' | 'delta$' | 'gamma' | 'vega' | 'theta', list = rows) => list.reduce((a, r) => a + (Number(r[key]) || 0), 0);

  return (
    <>
      {book.positions.length === 0 ? (
        <div className="card">
          <EmptyState icon="finance" title="No option positions yet"
            line="Record the options the company has bought or written, such as a protective put on shares it holds. Each is then valued live with the Greeks."
            action={canEdit ? { label: 'Record option', onClick: () => onEdit({}) } : undefined} />
        </div>
      ) : !priced ? <><SkeletonStats count={4} /><SkeletonTable rows={book.positions.length} columns={8} /></> : (
        <>
          <div className="stats">
            <Stat label="Value of options" value={signedMoney(sum('marketValue'), base)} note="Bought less written, at model prices" />
            <Stat label="Gain against premium" value={signedMoney(sum('pnl'), base)} valueTone={sum('pnl')} note={`${open.length} open, ${rows.length - open.length} expired`} />
            <Stat label="Dollar delta" value={signedMoney(sum('delta$', open), base)} note="Like holding this much of the shares" />
            <Stat label="Theta" value={signedMoney(sum('theta', open), base)} valueTone={sum('theta', open)} note={`A day · vega ${signedMoney(sum('vega', open), base)} a vol point`} />
          </div>

          <div className="card table-wrap">
            <div className={s.toolbar} style={{ marginBottom: 8 }}>
              <span className="muted small">Valued with Black-Scholes on the live share price, realised volatility and the Treasury rate at each expiry. Listed price is the mid of the quoted bid and ask.</span>
              <div className={d.controls}><WindowPicker value={window} onChange={setWindow} /></div>
            </div>
            <table>
              <thead>
                <tr>
                  <th>Contract</th><th className="num">Contracts</th><th className="num">Premium</th><th className="num">Share price</th><th className="num">Days left</th>
                  <th className="num">Model price</th><th className="num">Listed price</th><th className="num">Value</th><th className="num">Gain</th>
                  <th className="num">Dollar delta</th><th className="num">Gamma</th><th className="num">Vega</th><th className="num">Theta</th>{canEdit && <th />}
                </tr>
              </thead>
              <tbody>
                {rows.map((r) => (
                  <tr key={r.id}>
                    <td>
                      <span className={`badge ${r.side === 'long' ? 'active' : 'due'}`}>{r.side === 'long' ? 'Bought' : 'Written'}</span> <strong>{contractLabel(r)}</strong>
                      {r.note && <span className={d.sub}>{r.note}</span>}
                    </td>
                    <td className="num">{r.contracts} <span className={d.sub}>{r.shares} shares</span></td>
                    <td className="num">{usd(r.premium, 2)} <span className={d.sub}>{shortDay(r.trade_date)}</span></td>
                    <td className="num">{r.spot !== null ? usd(r.spot, 2) : '-'}{r.expired && <span className={d.sub}>close at expiry</span>}</td>
                    <td className="num">{r.expired ? <span className="badge">Expired</span> : daysTo(r.expiry)}</td>
                    <td className="num">{r.value !== null ? usd(r.value, 2) : '-'}{!r.expired && r.sigma !== null && <span className={d.sub}>at {pct(r.sigma)} vol</span>}</td>
                    <td className="num">{r.marketMid !== null ? usd(r.marketMid, 2) : <span className="muted">-</span>}{r.marketIv !== null && <span className={d.sub}>{pct(r.marketIv)} implied</span>}</td>
                    <td className="num">{r.marketValue !== null ? signedMoney(r.marketValue, base) : '-'}</td>
                    <td className="num">{r.pnl !== null ? <Signed value={r.pnl}>{signedMoney(r.pnl, base)}</Signed> : '-'}</td>
                    <td className="num">{r.expired ? '-' : signedMoney(r.delta$, base)}</td>
                    <td className="num">{r.expired ? '-' : r.gamma.toFixed(2)}</td>
                    <td className="num">{r.expired ? '-' : signedMoney(r.vega, base)}</td>
                    <td className="num">{r.expired ? '-' : <Signed value={r.theta}>{signedMoney(r.theta, base)}</Signed>}</td>
                    {canEdit && <td><div className={s.rowActions}><button className="small" aria-label={`Edit ${contractLabel(r)}`} onClick={() => onEdit(r)}>Edit</button><button className="small danger" aria-label={`Delete ${contractLabel(r)}`} disabled={busy} onClick={() => remove(r)}>Delete</button></div></td>}
                  </tr>
                ))}
                <tr className={d.totalRow}>
                  <td colSpan={7}>Total</td>
                  <td className="num">{signedMoney(sum('marketValue'), base)}</td>
                  <td className="num"><Signed value={sum('pnl')}>{signedMoney(sum('pnl'), base)}</Signed></td>
                  <td className="num">{signedMoney(sum('delta$', open), base)}</td>
                  <td className="num">{sum('gamma', open).toFixed(2)}</td>
                  <td className="num">{signedMoney(sum('vega', open), base)}</td>
                  <td className="num"><Signed value={sum('theta', open)}>{signedMoney(sum('theta', open), base)}</Signed></td>
                  {canEdit && <td />}
                </tr>
              </tbody>
            </table>
            <p className={s.source}>Gamma is the change in share-equivalent delta for a $1 move. Vega is the change in value for volatility one point higher. Theta is a day of time decay. Written options count as negative.</p>
          </div>
        </>
      )}

      <Forwards book={book} market={market} />
    </>
  );
}

function Forwards({ book, market }: { book: DerivBook; market: Market }) {
  const base = book.base;
  const rates = market.fx?.rates || null;
  return (
    <Card title="FX forwards" aside={market.fx ? `Valued at ECB spot of ${shortDay(market.fx.date)}` : 'FX rates not available right now'}>
      {book.forwards.length === 0 ? (
        <EmptyState compact icon="bank" title="No FX forwards"
          line="Forwards that lock in an exchange rate for money owed to or by the company are recorded on Treasury, and are valued here too."
          action={{ label: 'Open Treasury', href: '/dashboard/finance/treasury' }} />
      ) : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Forward</th><th className="num">Amount</th><th className="num">Contract rate</th><th className="num">Spot today</th><th className="num">Value date</th><th className="num">Days left</th><th className="num">Value at spot</th></tr></thead>
            <tbody>
              {book.forwards.map((f) => {
                const spot = rates?.[f.currency] ? 1 / rates[f.currency] : null;
                const value = spot === null ? null : Number(f.notional) * (f.side === 'sell' ? Number(f.contract_rate) - spot : spot - Number(f.contract_rate));
                const left = daysTo(f.value_date);
                return (
                  <tr key={f.id}>
                    <td><span className={`badge ${f.side === 'sell' ? 'active' : 'due'}`}>{f.side === 'sell' ? 'Sell' : 'Buy'}</span> <strong>{f.currency}</strong>{f.counterparty && <span className={d.sub}>{f.counterparty}</span>}</td>
                    <td className="num">{money(Number(f.notional), f.currency)}</td>
                    <td className="num">{Number(f.contract_rate).toFixed(4)} <span className={d.sub}>{base} per {f.currency}</span></td>
                    <td className="num">{spot !== null ? spot.toFixed(4) : '-'}</td>
                    <td className="num">{shortDay(f.value_date)} {f.value_date.slice(0, 4)}</td>
                    <td className="num">{left > 0 ? left : <span className="badge">Settled</span>}</td>
                    <td className="num">{value !== null ? <Signed value={value}>{signedMoney(value, base)}</Signed> : '-'}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
          <p className={s.source}>Value at spot is the gain or loss if the contract settled at today’s rate. It is not discounted and leaves out forward points.</p>
        </div>
      )}
    </Card>
  );
}

// ---------- Hedging ----------

const TENORS = [{ days: 30, label: '1 month' }, { days: 91, label: '3 months' }, { days: 182, label: '6 months' }, { days: 365, label: '1 year' }];

function Hedging({ book, quotes, curve, window, setWindow, targeted, needTarget }: {
  book: DerivBook; quotes: Record<string, Quote>; curve: CurvePoint[] | null; window: Window; setWindow: (w: Window) => void;
  targeted: Record<string, OptionsData | null>; needTarget: (symbol: string, expiry: string) => void;
}) {
  const [strikePct, setStrikePct] = useState(90);
  const [days, setDays] = useState(91);
  const [all, setAll] = useState(false);
  const base = book.base;
  const expiry = addDaysIso(days);
  const holdings = book.holdings.filter((h) => all || h.asset_class === 'equity');

  useEffect(() => { holdings.forEach((h) => needTarget(h.symbol, expiry)); }, [holdings.map((h) => h.symbol).join(','), expiry]); // eslint-disable-line react-hooks/exhaustive-deps

  const T = days / 365;
  const r = rateAt(curve, T) ?? 0;
  const rows = holdings.map((h) => {
    const q = quotes[h.symbol];
    const shares = Number(h.quantity);
    if (!q) return { h, shares, q: null as Quote | null };
    const spot = q.price;
    const K = spot * (strikePct / 100);
    const chainData = targeted[`${h.symbol}|${expiry}`];
    const dy = chainData?.dividendYield ?? 0;
    const sigma = realisedVol(closesOf(q), window);
    const model = sigma !== null ? priceOption({ S: spot, K, T, r, sigma, type: 'put' }, dy) : null;
    // Nearest listed put to the strike we want, at the nearest listed expiry
    const c = chainData?.chains[0];
    const listed = c?.puts.filter((o) => mid(o) !== null).reduce<OptionQuote | null>((best, o) => (!best || Math.abs(o.strike - K) < Math.abs(best.strike - K) ? o : best), null) || null;
    return {
      h, shares, q, spot, K, sigma, dy, model,
      modelCost: model ? model.price * shares : null,
      listed, listedExpiry: c?.expiry || null, listedCost: listed ? mid(listed)! * shares : null,
      value: spot * shares, floor: K * shares, contracts: Math.ceil(shares / 100),
      chainState: chainData === undefined ? 'loading' : chainData === null ? 'none' : 'ok'
    };
  });
  const priced = rows.filter((x) => x.q);
  const total = (key: 'value' | 'modelCost' | 'listedCost') => priced.reduce((a, x: any) => a + (x[key] || 0), 0);

  if (book.holdings.length === 0) {
    return <div className="card"><EmptyState icon="money" title="No holdings to protect" line="Record the company’s investments on Portfolio, then see what it would cost to insure them against a fall." action={{ label: 'Open Portfolio', href: '/dashboard/finance/portfolio' }} /></div>;
  }

  return (
    <>
      <Card title="Protective puts" aside="What insuring the holdings against a fall would cost">
        <div className={d.controls}>
          <label>Protect below
            <select value={strikePct} onChange={(e) => setStrikePct(Number(e.target.value))}>
              {[80, 85, 90, 95, 100].map((p) => <option key={p} value={p}>{p}% of today’s price</option>)}
            </select>
          </label>
          <label>For
            <select value={days} onChange={(e) => setDays(Number(e.target.value))}>
              {TENORS.map((t) => <option key={t.days} value={t.days}>{t.label}</option>)}
            </select>
          </label>
          <WindowPicker value={window} onChange={setWindow} />
          <label className={s.toggle}><input type="checkbox" checked={all} onChange={(e) => setAll(e.target.checked)} /> Include bond, gold and cash funds</label>
        </div>
        <ul className={d.sources}>
          <li>Model price: Black-Scholes on the live price, realised volatility over the past {WINDOWS.find((w) => w.id === window)!.label}, {pct(r, 2)} Treasury rate at {days} days and each fund’s dividend yield.</li>
          <li>Listed price: the middle of the bid and ask for the nearest listed put, which is what buying it today would roughly cost.</li>
        </ul>
      </Card>

      <div className="stats">
        <Stat label="Value protected" value={money(total('value'), base)} note={`${priced.length} ${priced.length === 1 ? 'holding' : 'holdings'}`} />
        <Stat label="Cost at model prices" value={money(total('modelCost'), base)} note={total('value') ? `${((total('modelCost') / total('value')) * 100).toFixed(2)}% of the value` : undefined} />
        <Stat label="Cost at listed prices" value={total('listedCost') ? money(total('listedCost'), base) : '-'} note={total('listedCost') && total('value') ? `${((total('listedCost') / total('value')) * 100).toFixed(2)}% of the value` : 'Where listed quotes exist'} />
        <Stat label="Worst case with the puts" value={money(priced.reduce((a, x: any) => a + (x.value - x.floor + (x.modelCost || 0)), 0), base)} note={`Most that could be lost by ${shortDay(expiry)}, including the cost`} />
      </div>

      <div className="card table-wrap">
        <table>
          <thead>
            <tr><th>Holding</th><th className="num">Shares</th><th className="num">Price</th><th className="num">Value</th><th className="num">Strike</th><th className="num">Volatility</th>
              <th className="num">Model price</th><th className="num">Model cost</th><th className="num">Listed put</th><th className="num">Listed cost</th><th className="num">Cost of value</th></tr>
          </thead>
          <tbody>
            {rows.map((x: any) => !x.q ? (
              <tr key={x.h.symbol}><td><strong>{x.h.symbol}</strong></td><td className="num">{x.shares}</td><td colSpan={9} className="muted">No live price, so it can’t be priced</td></tr>
            ) : (
              <tr key={x.h.symbol}>
                <td><strong>{x.h.symbol}</strong> <span className={d.sub}>{x.h.name}</span></td>
                <td className="num">{x.shares.toLocaleString('en-US', { maximumFractionDigits: 4 })}<span className={d.sub}>{x.contracts} listed {x.contracts === 1 ? 'contract' : 'contracts'}</span></td>
                <td className="num">{usd(x.spot, 2)}</td>
                <td className="num">{money(x.value, base)}</td>
                <td className="num">{usd(x.K, 2)}</td>
                <td className="num">{x.sigma !== null ? pct(x.sigma) : '-'}</td>
                <td className="num">{x.model ? usd(x.model.price, 2) : '-'}</td>
                <td className="num">{x.modelCost !== null ? money(x.modelCost, base) : '-'}</td>
                <td className="num">{x.listed
                  ? <>{usd(mid(x.listed)!, 2)}<span className={d.sub}>{shortDay(x.listedExpiry)} {String(x.listedExpiry).slice(0, 4)}, {x.listed.strike} strike</span></>
                  : <span className="muted small">{x.chainState === 'loading' ? 'Loading…' : 'None listed'}</span>}</td>
                <td className="num">{x.listedCost !== null ? money(x.listedCost, base) : '-'}</td>
                <td className="num">{x.modelCost !== null ? `${((x.modelCost / x.value) * 100).toFixed(2)}%` : '-'}</td>
              </tr>
            ))}
          </tbody>
        </table>
        <p className={s.source}>Costs are for the exact number of shares held. Listed contracts cover 100 shares each, so a small holding means buying more cover than you need or none at all.</p>
      </div>
    </>
  );
}

// ---------- Form ----------

function PositionForm({ preset, base, quotes, curve, onClose, onSaved }: {
  preset: Partial<DerivPosition>; base: string; quotes: Record<string, Quote>; curve: CurvePoint[] | null; onClose: () => void; onSaved: () => void;
}) {
  const today = new Date().toISOString().slice(0, 10);
  const [form, setForm] = useState({
    symbol: preset.symbol || '', option_type: (preset.option_type || 'put') as OptionType, side: preset.side || 'long',
    contracts: preset.contracts !== undefined ? String(Number(preset.contracts)) : '1', multiplier: String(preset.multiplier ?? 100),
    strike: preset.strike !== undefined ? String(Number(preset.strike)) : '', expiry: preset.expiry || '',
    premium: preset.premium !== undefined ? String(Number(preset.premium)) : '', trade_date: preset.trade_date || today, note: preset.note || ''
  });
  const [lookup, setLookup] = useState<Quote | null>(preset.symbol ? quotes[preset.symbol] || null : null);
  const [hint, setHint] = useState('');
  const [error, setError] = useState('');
  const [looking, setLooking] = useState(false);
  const { busy, run } = useSubmit();
  const set = (key: keyof typeof form, value: string) => setForm((now) => ({ ...now, [key]: value }));

  const find = async () => {
    const symbol = form.symbol.trim().toUpperCase();
    if (!symbol || lookup?.symbol === symbol) return;
    setLooking(true);
    try {
      const r = await fetchQuotes([symbol]);
      const q = r.quotes[symbol] || null;
      setLookup(q);
      if (q && !form.strike) set('strike', String(roundTo(q.price, stepFor(q.price))));
    } catch { setLookup(null); } finally { setLooking(false); }
  };

  const fillMarket = async () => {
    const symbol = form.symbol.trim().toUpperCase();
    if (!symbol || !form.expiry || !form.strike) { setHint('Enter the ticker, strike and expiry first.'); return; }
    setHint('Looking up listed quotes…');
    const c = await fetchOptions(symbol, form.expiry);
    const chain = c?.chains[0];
    if (!chain) { setHint(`No listed option quotes for ${symbol} right now.`); return; }
    if (chain.expiry !== form.expiry) { setHint(`Nothing listed on that date. The nearest listed expiry is ${shortDay(chain.expiry)} ${chain.expiry.slice(0, 4)}.`); return; }
    const o = (form.option_type === 'call' ? chain.calls : chain.puts).find((x) => x.strike === Number(form.strike));
    const m = mid(o);
    if (m === null) { setHint('No two-sided quote at that strike. Enter the premium you paid or received.'); return; }
    set('premium', m.toFixed(2));
    setHint(`Filled with the listed mid, ${usd(m, 2)} (bid ${usd(o!.bid!, 2)}, ask ${usd(o!.ask!, 2)}).`);
  };

  const fillModel = () => {
    if (!lookup || !form.expiry || !form.strike) { setHint('Enter the ticker, strike and expiry first.'); return; }
    const sigma = realisedVol(closesOf(lookup), 30);
    const T = yearsTo(form.expiry);
    if (sigma === null || T <= 0) { setHint('Can’t work out a model price for that.'); return; }
    const p = priceOption({ S: lookup.price, K: Number(form.strike), T, r: rateAt(curve, T) ?? 0, sigma, type: form.option_type }, 0).price;
    set('premium', p.toFixed(2));
    setHint(`Filled with the model price at ${pct(sigma)} realised volatility.`);
  };

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('treasury', 'deriv_save_position', { p_id: preset.id || null, p_data: { ...form, symbol: form.symbol.trim().toUpperCase() } });
        toast.success(preset.id ? 'Position updated' : 'Position recorded', { detail: 'It is valued live on the Positions tab.' });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  const total = Number(form.contracts || 0) * Number(form.multiplier || 0) * Number(form.premium || 0);

  return (
    <Modal title={preset.id ? 'Edit option' : 'Record option'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Ticker
            <input required autoFocus={!preset.symbol} maxLength={15} value={form.symbol} onChange={(e) => { set('symbol', e.target.value.toUpperCase()); setLookup(null); }} onBlur={find} placeholder="e.g. VTI" />
          </label>
          <label>Call or put
            <select value={form.option_type} onChange={(e) => set('option_type', e.target.value)}>
              <option value="put">Put (right to sell)</option>
              <option value="call">Call (right to buy)</option>
            </select>
          </label>
          <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>
            {looking ? 'Looking up the price…' : lookup ? <>{lookup.name} · last {usd(lookup.price, 2)}</> : 'The share price fills in from the ticker.'}
          </p>
          <label>Bought or written
            <select value={form.side} onChange={(e) => set('side', e.target.value)}>
              <option value="long">Bought (premium paid)</option>
              <option value="short">Written (premium received)</option>
            </select>
          </label>
          <label>Contracts<input type="number" min="0.0001" step="any" required value={form.contracts} onChange={(e) => set('contracts', e.target.value)} /></label>
          <label>Shares per contract<input type="number" min="1" max="10000" step="1" required value={form.multiplier} onChange={(e) => set('multiplier', e.target.value)} /></label>
          <label>Strike ({base})<input type="number" min="0.000001" step="any" required value={form.strike} onChange={(e) => set('strike', e.target.value)} /></label>
          <label>Expiry<input type="date" required min={form.trade_date} value={form.expiry} onChange={(e) => set('expiry', e.target.value)} /></label>
          <label>Trade date<input type="date" required max={today} value={form.trade_date} onChange={(e) => set('trade_date', e.target.value)} /></label>
          <label>Premium per share ({base})<input type="number" min="0" step="any" required value={form.premium} onChange={(e) => set('premium', e.target.value)} /></label>
          <div style={{ gridColumn: '1 / -1', display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
            <button type="button" className="small" onClick={fillMarket}>Use listed price</button>
            <button type="button" className="small" onClick={fillModel}>Use model price</button>
            {hint && <span className="muted small">{hint}</span>}
          </div>
          <label style={{ gridColumn: '1 / -1' }}>Note<input maxLength={300} value={form.note} onChange={(e) => set('note', e.target.value)} placeholder="Optional, for example what it protects" /></label>
        </div>
        {total > 0 && <p className="muted">Premium {form.side === 'long' ? 'paid' : 'received'}: <strong>{money(total, base, 2)}</strong></p>}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>{preset.id ? 'Save' : 'Record option'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}


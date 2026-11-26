import { FormEvent, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card, FinancePage, Signed, Stat, Tabs } from '@/components/FinanceKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import Segmented from '@/components/ui/Segmented';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { AssetClass, CLASSES, CLASS_LABEL, PortfolioData, Quote, Trade, analyse } from '@/lib/portfolio';
import { money, shortDay } from '@/lib/treasury';
import useSubmit from '@/lib/useSubmit';
import type { LiveQuote } from '@/pages/api/finance/live';
import s from '@/styles/finance.module.css';
import d from '@/styles/finance-desk.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Trading desk: the company's holdings at live prices with today's P&L, a watchlist, and orders.
// Orders are recorded in Get-ly only (treasury.desk_orders). A market order fills at once through
// treasury.record_trade; a limit order fills when a refreshed price reaches the limit, checked
// again by the database (treasury.desk_fill_order). Nothing is sent to a broker.

export default function TradingDesk() {
  return <AppShell><DeskApp /></AppShell>;
}

type View = 'overview' | 'blotter' | 'watchlist' | 'orders';
type Side = 'buy' | 'sell';
type DeskOrder = {
  id: string; symbol: string; name: string | null; side: Side; order_type: 'market' | 'limit'; quantity: number;
  limit_price: number | null; status: 'open' | 'filled' | 'cancelled'; fill_price: number | null; filled_at: string | null;
  trade_id: string | null; cancelled_at: string | null; cancel_reason: string | null; note: string | null; created_at: string;
};
type DeskData = { portfolio: PortfolioData; market_open: boolean; watchlist: { symbol: string; added_at: string }[]; orders: DeskOrder[] };
type Preset = { symbol?: string; side?: Side };

const TITLE = 'Trading desk';
const LINE = 'Today’s moves on the company’s holdings, a watchlist, and orders that update Portfolio when they fill.';
const BROKER = 'Orders are recorded in Get-ly. Place them with your broker too.';
const REFRESH_MS = 60_000;

const pct = (v: number, digits = 2, sign = true) => `${sign && v > 0 ? '+' : ''}${v.toFixed(digits)}%`;
const signedMoney = (v: number, base: string, digits = 0) => `${v > 0 ? '+' : v < 0 ? '-' : ''}${money(Math.abs(v), base, digits)}`;
const shares = (v: number) => Number(v).toLocaleString('en-US', { maximumFractionDigits: 4 });
const etTime = (iso: string | null, withDay = false) => (iso
  ? `${new Date(iso).toLocaleString('en-US', { timeZone: 'America/New_York', ...(withDay ? { weekday: 'short', month: 'short', day: 'numeric' } : {}), hour: 'numeric', minute: '2-digit' })} ET`
  : '');
const etDay = (iso: string | number) => new Date(iso).toLocaleDateString('en-CA', { timeZone: 'America/New_York' });

// Quotes come from the app's own routes, 30 tickers per call
async function fetchQuotes<T>(path: string, symbols: string[], extra = '') {
  const quotes: Record<string, T> = {};
  const missing: string[] = [];
  const parts: string[][] = [];
  for (let i = 0; i < symbols.length; i += 30) parts.push(symbols.slice(i, i + 30));
  await Promise.all(parts.map(async (part) => {
    const response = await fetch(`${path}?symbols=${part.map(encodeURIComponent).join(',')}${extra}`);
    if (!response.ok) throw new Error('Prices aren’t available right now');
    const body = await response.json();
    Object.assign(quotes, body.quotes);
    missing.push(...body.missing);
  }));
  return { quotes, missing };
}
const fetchLive = (symbols: string[]) => fetchQuotes<LiveQuote>('/api/finance/live', symbols);

// A best guess at the asset class of a ticker the company doesn't hold yet
const guessClass = (q: { type: string | null; name: string | null } | null): AssetClass => {
  const name = q?.name || '';
  if (q?.type === 'ETF' && /treasury|t-bill|money market|0-3 month|ultra.?short/i.test(name)) return 'cash';
  if (q?.type === 'ETF' && /bond|aggregate|income|credit/i.test(name)) return 'bond';
  if (/gold|silver|commodit|reit|real estate|bitcoin/i.test(name)) return 'alternative';
  return 'equity';
};

// Today's P&L on one ticker: value now, less value at the last close of what was held at the
// start of the day, less what today's buys cost, plus what today's sales brought in.
function dayPnl(symbol: string, quantity: number, q: Quote | undefined, trades: Trade[], asOf: string) {
  if (!q) return 0;
  const today = trades.filter((t) => t.symbol === symbol && t.trade_date === asOf);
  const bought = today.filter((t) => t.side === 'buy');
  const sold = today.filter((t) => t.side === 'sell');
  const startQty = quantity - bought.reduce((a, t) => a + Number(t.quantity), 0) + sold.reduce((a, t) => a + Number(t.quantity), 0);
  const prev = q.prev ?? q.price;
  return quantity * q.price - startQty * prev
    - bought.reduce((a, t) => a + Number(t.quantity) * Number(t.price), 0)
    + sold.reduce((a, t) => a + Number(t.quantity) * Number(t.price), 0);
}

function DeskApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [view, setView] = useState<View>('overview');
  const [data, setData] = useState<DeskData | null>(null);
  const [error, setError] = useState('');
  const [hist, setHist] = useState<Record<string, Quote>>({});
  const [live, setLive] = useState<Record<string, LiveQuote>>({});
  const [missing, setMissing] = useState<string[]>([]);
  const [priced, setPriced] = useState(false);
  const [priceError, setPriceError] = useState(false);
  const [fetchedAt, setFetchedAt] = useState<number>(0);
  const [paused, setPaused] = useState(false);
  const [ordering, setOrdering] = useState<Preset | null>(null);

  const load = useCallback(async () => {
    try {
      setData(await rpc<DeskData>('treasury', 'desk'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  // Every ticker the screen prices: holdings, anything traded today, the watchlist, open orders, the benchmark
  const symbols = useMemo(() => {
    if (!data) return [] as string[];
    const p = data.portfolio;
    return Array.from(new Set([
      ...p.positions.filter((x) => Number(x.quantity) > 0).map((x) => x.symbol),
      ...p.trades.filter((t) => t.trade_date === p.as_of).map((t) => t.symbol),
      ...data.watchlist.map((w) => w.symbol),
      ...data.orders.filter((o) => o.status === 'open').map((o) => o.symbol),
      p.benchmark
    ]));
  }, [data]);
  const key = symbols.join(',');
  const symbolsRef = useRef(symbols);
  symbolsRef.current = symbols;

  const refresh = useCallback(async () => {
    const list = symbolsRef.current;
    if (!list.length) return;
    try {
      const r = await fetchLive(list);
      setLive((now) => ({ ...now, ...r.quotes }));
      setMissing(r.missing);
      setPriceError(false);
      setFetchedAt(Date.now());
    } catch {
      setPriceError(true);
    } finally {
      setPriced(true);
    }
  }, []);

  // One month of daily closes for the sparklines, and live prices, whenever the tickers change
  useEffect(() => {
    if (!symbols.length) return;
    fetchQuotes<Quote>('/api/finance/quotes', symbols, '&range=1mo').then((r) => setHist((now) => ({ ...now, ...r.quotes }))).catch(() => undefined);
    refresh();
  }, [key, refresh]); // eslint-disable-line react-hooks/exhaustive-deps

  // Every minute while the tab is visible and prices aren't paused; at once when the tab comes back
  useEffect(() => {
    if (paused) return;
    const timer = setInterval(() => { if (!document.hidden) refresh(); }, REFRESH_MS);
    const onVisible = () => { if (!document.hidden && Date.now() - fetchedAt > REFRESH_MS) refresh(); };
    document.addEventListener('visibilitychange', onVisible);
    return () => { clearInterval(timer); document.removeEventListener('visibilitychange', onVisible); };
  }, [paused, refresh, fetchedAt]);

  // Live price where there is one, otherwise the latest daily close
  const quotes = useMemo(() => {
    const out: Record<string, Quote> = {};
    for (const sym of symbols) {
      const h = hist[sym];
      const l = live[sym];
      if (!h && !l) continue;
      out[sym] = {
        symbol: sym, name: l?.name ?? h?.name ?? null, type: l?.type ?? h?.type ?? null, currency: l?.currency ?? h?.currency ?? null,
        price: l ? l.price : h!.price, prev: l ? l.prev : h!.prev, time: l?.time ?? h?.time ?? null, history: h?.history ?? []
      };
    }
    return out;
  }, [symbols, hist, live]);

  // Limit orders: when a refreshed price reaches the limit during market hours, ask the database to fill
  const filling = useRef(new Set<string>());
  const gaveUp = useRef(new Set<string>());
  useEffect(() => {
    if (!data || !canEdit || paused) return;
    const due = data.orders.filter((o) => {
      const q = live[o.symbol];
      if (o.status !== 'open' || o.order_type !== 'limit' || !q?.open || filling.current.has(o.id) || gaveUp.current.has(o.id)) return false;
      return o.side === 'buy' ? q.price <= Number(o.limit_price) : q.price >= Number(o.limit_price);
    });
    if (!due.length) return;
    (async () => {
      let changed = false;
      for (const o of due) {
        filling.current.add(o.id);
        const price = live[o.symbol].price;
        try {
          const r = await rpc<{ status: string; reason?: string; fill_price?: number }>('treasury', 'desk_fill_order', { p_id: o.id, p_price: price });
          if (r.status === 'filled') {
            changed = true;
            toast.success(`Limit order filled: ${o.side === 'buy' ? 'bought' : 'sold'} ${shares(o.quantity)} ${o.symbol}`,
              { detail: `At ${money(Number(r.fill_price ?? price), data.portfolio.base, 2)}. Portfolio is updated. Place it with your broker too.` });
          } else if (r.status === 'cancelled') {
            changed = true;
            toast.error(`Limit order on ${o.symbol} cancelled`, { detail: r.reason });
          }
        } catch (err: any) {
          gaveUp.current.add(o.id);
          toast.error(`The ${o.symbol} limit order didn’t fill`, { detail: err.message });
        } finally {
          filling.current.delete(o.id);
        }
      }
      if (changed) load();
    })();
  }, [live]); // eslint-disable-line react-hooks/exhaustive-deps

  const a = useMemo(() => (data && priced ? analyse(data.portfolio, quotes, null) : null), [data, quotes, priced]);

  if (error) {
    return <FinancePage title={TITLE} line={LINE}><ErrorNotice title="Trading desk didn’t load" message={error} onRetry={load} /></FinancePage>;
  }
  if (!data || !a) {
    return <FinancePage title={TITLE} line={LINE}><SkeletonStats count={4} /><SkeletonTable rows={6} columns={7} /></FinancePage>;
  }

  const p = data.portfolio;
  const base = p.base;
  const bench = quotes[p.benchmark];
  const benchLive = live[p.benchmark];
  const benchPct = bench?.prev ? (bench.price / bench.prev - 1) * 100 : null;
  const marketOpen = benchLive ? benchLive.open : data.market_open;
  const sessionDay = bench?.time ? etDay(bench.time) : null;
  const sameDay = sessionDay === etDay(Date.now());

  // The blotter: holdings at live prices with today's P&L, plus anything sold out today
  const rows = a.rows.map((r) => ({ ...r, today: dayPnl(r.symbol, r.quantity, quotes[r.symbol], p.trades, p.as_of), bars: live[r.symbol]?.bars ?? [], prev: quotes[r.symbol]?.prev ?? null }));
  const soldOut = Array.from(new Set(p.trades.filter((t) => t.trade_date === p.as_of).map((t) => t.symbol)))
    .filter((sym) => !rows.some((r) => r.symbol === sym))
    .map((sym) => ({ symbol: sym, today: dayPnl(sym, 0, quotes[sym], p.trades, p.as_of) }));
  const contributions = [...rows.map((r) => ({ symbol: r.symbol, value: r.today })), ...soldOut.map((x) => ({ symbol: x.symbol, value: x.today }))];
  const totalToday = contributions.reduce((sum, c) => sum + c.value, 0);
  const startValue = a.total - totalToday;
  const bookPct = startValue ? (totalToday / startValue) * 100 : 0;
  const openOrders = data.orders.filter((o) => o.status === 'open');
  const held = rows.length;
  const nearLimit = openOrders.filter((o) => {
    const q = live[o.symbol];
    return q && o.limit_price && Math.abs((q.price - Number(o.limit_price)) / Number(o.limit_price)) <= 0.01;
  });
  const bigMovers = rows.filter((r) => r.price !== null && r.prev && Math.abs(r.price / r.prev - 1) >= 0.05);

  const actions = (
    <div className={d.actions}>
      <button onClick={() => { setPaused((on) => !on); if (paused) refresh(); }}>
        {paused ? 'Resume prices' : 'Pause prices'}
      </button>
      {canEdit && <button className="primary" onClick={() => setOrdering({})}><Icon name="plus" size={16} /> New order</button>}
    </div>
  );
  const liveLine = (
    <>
      Live from your portfolio: {held} {held === 1 ? 'holding' : 'holdings'}, {data.watchlist.length} on the watchlist, {openOrders.length} open {openOrders.length === 1 ? 'order' : 'orders'}.
      {' '}Prices from Yahoo Finance, {paused ? 'paused' : 'refreshed every minute'}{fetchedAt ? `, last checked ${new Date(fetchedAt).toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' })}` : ''}.
      {priceError && <> Prices couldn’t be refreshed just now, so the last ones are shown.</>}
      {missing.length > 0 && <> No price for {missing.join(', ')}.</>}
      {' '}{BROKER}
    </>
  );
  const sessionLabel = sameDay ? 'Today' : sessionDay ? `Last session, ${shortDay(sessionDay)}` : 'Today';
  const tabs = [
    { id: 'overview' as View, label: 'Overview' }, { id: 'blotter' as View, label: 'Blotter' },
    { id: 'watchlist' as View, label: 'Watchlist' }, { id: 'orders' as View, label: openOrders.length ? `Orders (${openOrders.length} open)` : 'Orders' }
  ];

  const blotter = held === 0
    ? (
      <div className="card">
        <EmptyState icon="money" title="No holdings yet"
          line="Buy something with a market order here, or record past trades on Portfolio. Today’s P&L then updates every minute."
          action={canEdit ? { label: 'New order', onClick: () => setOrdering({}) } : undefined}
          secondary={{ label: 'Open Portfolio', href: '/dashboard/finance/portfolio' }} />
      </div>
    )
    : <Blotter rows={rows} base={base} full={view === 'blotter'} canEdit={canEdit} onOrder={setOrdering} total={a.total} totalToday={totalToday} bookPct={bookPct} />;

  return (
    <FinancePage title={TITLE} line={LINE} actions={actions} live={liveLine}>
      <p className="sr-only" role="status" aria-live="polite">{held} {held === 1 ? 'holding' : 'holdings'}, {openOrders.length} open {openOrders.length === 1 ? 'order' : 'orders'}{paused ? ', prices paused' : ''}</p>
      <div className="stats">
        <Stat label={sameDay ? 'P&L today' : 'P&L, last session'} value={signedMoney(totalToday, base)} valueTone={totalToday} note={`${pct(bookPct)} on the book`} />
        <Stat label="Book value" value={money(a.total, base)} note={`${held} ${held === 1 ? 'holding' : 'holdings'} at live prices`} />
        <Stat label={`${p.benchmark} ${sameDay ? 'today' : 'last session'}`} value={benchPct !== null ? pct(benchPct) : 'No price'} valueTone={benchPct ?? undefined}
          note={benchPct !== null ? <>The book <Signed value={bookPct - benchPct}>{bookPct - benchPct >= 0 ? 'beat' : 'lagged'}</Signed> it by {Math.abs(bookPct - benchPct).toFixed(2)}%</> : 'Benchmark price isn’t available'} />
        <Stat label="US market" value={<span className={d.status}><span className={`${d.dot} ${marketOpen ? d.open : ''}`} aria-hidden />{marketOpen ? 'Open' : 'Closed'}</span>}
          note={bench?.time ? `Last price ${etTime(bench.time, !sameDay)}` : 'Regular hours 9:30 AM to 4:00 PM ET'} />
      </div>

      {(nearLimit.length > 0 || bigMovers.length > 0 || missing.length > 0) && (
        <div className={`card ${s.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {nearLimit.length > 0 && <li>{nearLimit.map((o) => o.symbol).join(', ')} {nearLimit.length === 1 ? 'is' : 'are'} within 1% of {nearLimit.length === 1 ? 'its' : 'their'} limit price. <button type="button" className="small" onClick={() => setView('orders')}>See orders</button></li>}
            {bigMovers.length > 0 && <li>{bigMovers.map((r) => r.symbol).join(', ')} moved 5% or more {sameDay ? 'today' : 'last session'}.</li>}
            {missing.length > 0 && <li>No live price for {missing.join(', ')}, so {missing.length === 1 ? 'it is' : 'they are'} valued at cost.</li>}
          </ul>
        </div>
      )}

      <Tabs<View> value={view} onChange={setView} options={tabs} />

      {view === 'overview' && (
        <>
          <div className={s.grid2}>
            <Card title="Where today’s P&L came from" aside={sessionLabel}>
              {held === 0 && soldOut.length === 0
                ? <EmptyState compact icon="info" title="Nothing held" line="The breakdown shows once the company holds something." />
                : <Waterfall items={contributions} total={totalToday} base={base} />}
              {benchPct !== null && (
                <div className={d.context}>
                  <span>{p.benchmark} moved <strong><Signed value={benchPct}>{pct(benchPct)}</Signed></strong>. The book moved <strong><Signed value={bookPct}>{pct(bookPct)}</Signed></strong>.</span>
                  <span>Had the whole book moved with {p.benchmark}, the P&L would be <strong><Signed value={benchPct}>{signedMoney((startValue * benchPct) / 100, base)}</Signed></strong>.</span>
                </div>
              )}
            </Card>
            <Watchlist items={data.watchlist} quotes={quotes} live={live} base={base} canEdit={canEdit} reload={load} onOrder={setOrdering} compact onMore={() => setView('watchlist')} />
          </div>
          {blotter}
          <Orders orders={data.orders.slice(0, openOrders.length + 5)}
            live={live} base={base} canEdit={canEdit} reload={load} onOrder={setOrdering} title="Open and recent orders" />
        </>
      )}

      {view === 'blotter' && blotter}
      {view === 'watchlist' && <Watchlist items={data.watchlist} quotes={quotes} live={live} base={base} canEdit={canEdit} reload={load} onOrder={setOrdering} />}
      {view === 'orders' && <Orders orders={data.orders} live={live} base={base} canEdit={canEdit} reload={load} onOrder={setOrdering} title="All orders" />}

      {ordering && (
        <OrderForm data={data} preset={ordering} live={live}
          onClose={() => setOrdering(null)}
          onSaved={() => { setOrdering(null); load(); }} />
      )}
    </FinancePage>
  );
}

type BlotterRow = ReturnType<typeof analyse>['rows'][number] & { today: number; bars: [string, number][]; prev: number | null };

function Blotter({ rows, base, full, canEdit, onOrder, total, totalToday, bookPct }: {
  rows: BlotterRow[]; base: string; full: boolean; canEdit: boolean; onOrder: (p: Preset) => void; total: number; totalToday: number; bookPct: number;
}) {
  return (
    <div className="card table-wrap">
      <table className={s.collapse}>
        <thead>
          <tr>
            <th>Holding</th><th className={`num ${s.lo}`}>Shares</th><th className="num">Last</th><th className={`num ${s.lo}`}>Change</th>
            <th className={s.lo}>Today</th><th className="num">P&L today</th><th className="num">Value</th>
            {full && <><th className="num">Weight</th><th className="num">Average cost</th><th className="num">Gain since bought</th></>}
            {canEdit && <th />}
          </tr>
        </thead>
        <tbody>
          {rows.map((r) => {
            const change = r.price !== null && r.prev ? r.price - r.prev : 0;
            const changePct = r.price !== null && r.prev ? (change / r.prev) * 100 : 0;
            return (
              <tr key={r.symbol}>
                <td><strong>{r.symbol}</strong> <span className="muted small">{r.name}</span></td>
                <td className={`num ${s.lo}`}>{shares(r.quantity)}</td>
                <td className="num">{r.price !== null ? money(r.price, base, 2) : <span className="muted">at cost</span>}</td>
                <td className={`num ${d.nowrap} ${s.lo}`}><Signed value={change}>{signedMoney(change, base, 2)} <span className="small">{pct(changePct)}</span></Signed></td>
                <td className={s.lo}><Spark values={r.bars.map(([, v]) => v)} baseline={r.prev} /></td>
                <td className="num"><Signed value={r.today}>{signedMoney(r.today, base)}</Signed></td>
                <td className="num">{money(r.value, base)}</td>
                {full && (
                  <>
                    <td className="num">{r.weight.toFixed(1)}%</td>
                    <td className="num">{r.avg_cost ? money(Number(r.avg_cost), base, 2) : '-'}</td>
                    <td className="num"><Signed value={r.unrealised}>{signedMoney(r.unrealised, base)}</Signed> <span className="muted small">{pct(r.unrealisedPct, 1)}</span></td>
                  </>
                )}
                {canEdit && <td><div className={s.rowActions}><button className="small" onClick={() => onOrder({ symbol: r.symbol, side: 'buy' })}>Buy</button><button className="small" onClick={() => onOrder({ symbol: r.symbol, side: 'sell' })}>Sell</button></div></td>}
              </tr>
            );
          })}
        </tbody>
        <tfoot>
          <tr>
            <th colSpan={2}>Total</th><th className={s.lo} /><th className={s.lo} /><th className={s.lo} />
            <th className="num"><Signed value={totalToday}>{signedMoney(totalToday, base)}</Signed> <span className="small">{pct(bookPct)}</span></th>
            <th className="num">{money(total, base)}</th>
            {full && <th colSpan={3} />}
            {canEdit && <th />}
          </tr>
        </tfoot>
      </table>
    </div>
  );
}

// Biggest contributors first, the rest grouped, then the total
function Waterfall({ items, total, base }: { items: { symbol: string; value: number }[]; total: number; base: string }) {
  const sorted = [...items].sort((x, y) => Math.abs(y.value) - Math.abs(x.value));
  const top = sorted.slice(0, 5);
  const rest = sorted.slice(5);
  const steps = [...top, ...(rest.length ? [{ symbol: `${rest.length} others`, value: rest.reduce((a, r) => a + r.value, 0) }] : [])];
  let run = 0;
  const bars = steps.map((step) => { const from = run; run += step.value; return { ...step, from, to: run }; });
  bars.push({ symbol: 'Total', value: total, from: 0, to: total });

  const W = 560, H = 230, pad = { l: 8, r: 8, t: 22, b: 30 };
  const lo = Math.min(0, ...bars.map((b) => Math.min(b.from, b.to)));
  const hi = Math.max(0, ...bars.map((b) => Math.max(b.from, b.to)));
  const span = hi - lo || 1;
  const y = (v: number) => pad.t + (1 - (v - lo) / span) * (H - pad.t - pad.b);
  const slot = (W - pad.l - pad.r) / bars.length;
  const bw = Math.min(56, slot * 0.6);

  return (
    <svg className={d.waterfall} viewBox={`0 0 ${W} ${H}`} role="img" aria-label={`Today’s P&L by holding: ${bars.map((b) => `${b.symbol} ${b.value >= 0 ? '+' : '-'}${Math.abs(b.value).toFixed(2)}`).join(', ')}`}>
      <line className={d.axis} x1={pad.l} x2={W - pad.r} y1={y(0)} y2={y(0)} />
      {bars.map((b, i) => {
        const cx = pad.l + slot * i + slot / 2;
        const top = y(Math.max(b.from, b.to));
        const height = Math.max(1.5, Math.abs(y(b.from) - y(b.to)));
        const isTotal = i === bars.length - 1;
        const label = signedMoney(b.value, base);
        return (
          <g key={b.symbol}>
            {i > 0 && <line className={d.link} x1={cx - slot + bw / 2} x2={cx - bw / 2} y1={y(b.from)} y2={y(b.from)} />}
            <rect className={isTotal ? d.total : b.value >= 0 ? d.up : d.down} x={cx - bw / 2} y={top} width={bw} height={height} rx={2}>
              <title>{`${b.symbol}: ${label}`}</title>
            </rect>
            <text className={d.value} x={cx} y={b.value >= 0 ? top - 6 : top + height + 13} textAnchor="middle">{label}</text>
            <text x={cx} y={H - 8} textAnchor="middle">{b.symbol}</text>
          </g>
        );
      })}
    </svg>
  );
}

function Spark({ values, baseline, width = 96, height = 26 }: { values: number[]; baseline?: number | null; width?: number; height?: number }) {
  if (values.length < 2) return <span className="muted small">-</span>;
  const ref = baseline ?? values[0];
  const lo = Math.min(...values, ref), hi = Math.max(...values, ref);
  const y = (v: number) => (height - 2) - ((v - lo) / (hi - lo || 1)) * (height - 4);
  const points = values.map((v, i) => `${((i / (values.length - 1)) * width).toFixed(1)},${y(v).toFixed(1)}`).join(' ');
  const up = values[values.length - 1] >= ref;
  return (
    <svg className={s.spark} width={width} height={height} aria-hidden>
      {baseline != null && <line x1={0} x2={width} y1={y(ref)} y2={y(ref)} stroke="var(--border)" strokeDasharray="2 2" />}
      <polyline points={points} stroke={up ? 'var(--good)' : 'var(--danger)'} />
    </svg>
  );
}

function Watchlist({ items, quotes, live, base, canEdit, reload, onOrder, compact, onMore }: {
  items: DeskData['watchlist']; quotes: Record<string, Quote>; live: Record<string, LiveQuote>; base: string; canEdit: boolean;
  reload: () => void; onOrder: (p: Preset) => void; compact?: boolean; onMore?: () => void;
}) {
  const [ticker, setTicker] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const add = (e: FormEvent) => {
    e.preventDefault();
    const symbol = ticker.trim().toUpperCase();
    if (!symbol) return;
    run(async () => {
      try {
        const r = await fetchLive([symbol]).catch(() => null);
        if (r && !r.quotes[symbol]) { setError(`We couldn’t find a price for ${symbol}. Check the ticker.`); return; }
        await rpc('treasury', 'desk_watch_add', { p_symbol: symbol });
        setTicker('');
        setError('');
        toast.success(`${symbol} added to the watchlist`);
        reload();
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = (symbol: string) => run(async () => {
    try {
      await rpc('treasury', 'desk_watch_remove', { p_symbol: symbol });
      toast.success(`${symbol} taken off the watchlist`);
      reload();
    } catch (err: any) { toast.error('It wasn’t removed', { detail: err.message }); }
  });

  const rows = items.map((w) => {
    const q = quotes[w.symbol];
    const history = q?.history ?? [];
    const dayPct = q?.prev ? (q.price / q.prev - 1) * 100 : null;
    const monthPct = q && history.length > 1 ? (q.price / history[0][1] - 1) * 100 : null;
    return { ...w, q, history, dayPct, monthPct, bars: live[w.symbol]?.bars ?? [] };
  });

  const addForm = canEdit && (
    <form className={d.addRow} onSubmit={add}>
      <input aria-label="Ticker to watch" maxLength={15} value={ticker} onChange={(e) => { setTicker(e.target.value.toUpperCase()); setError(''); }} placeholder="Add a ticker, for example NVDA" />
      <button disabled={busy || !ticker.trim()}>Add</button>
    </form>
  );
  const empty = <EmptyState compact icon="search" title="Nothing on the watchlist" line={canEdit ? 'Add tickers you are thinking of buying to see their price and how they have moved.' : 'Nobody has added a ticker yet.'} />;

  if (compact) {
    return (
      <Card title="Watchlist" aside={onMore && items.length > 6 ? <button className="small" onClick={onMore}>See all {items.length}</button> : '1 month'}>
        {addForm}
        <ErrorNotice message={error} />
        {rows.length === 0 ? empty : (
          <div className={d.watchRows}>
            {rows.slice(0, 6).map((r) => (
              <div key={r.symbol} className={d.watchRow}>
                <div className={d.watchName}><strong>{r.symbol}</strong> <span className="muted small">{r.q?.name ?? ''}</span></div>
                <Spark values={r.history.map(([, v]) => v)} width={80} height={24} />
                <div className={d.watchPrice}>
                  <strong>{r.q ? money(r.q.price, base, 2) : <span className="muted">No price</span>}</strong>
                  {r.dayPct !== null && <Signed value={r.dayPct}><span className="small">{pct(r.dayPct)}</span></Signed>}
                </div>
              </div>
            ))}
          </div>
        )}
      </Card>
    );
  }

  return (
    <section className="card table-wrap">
      {addForm}
      <ErrorNotice message={error} />
      {rows.length === 0 ? empty : (
        <table className={s.collapse}>
          <thead>
            <tr><th>Ticker</th><th className="num">Last</th><th className="num">Today</th><th className={s.lo}>Intraday</th><th className={s.lo}>1 month</th><th className="num">1 month change</th><th className={s.lo}>Added</th>{canEdit && <th />}</tr>
          </thead>
          <tbody>
            {rows.map((r) => (
              <tr key={r.symbol}>
                <td><strong>{r.symbol}</strong> <span className="muted small">{r.q?.name ?? ''}</span></td>
                <td className="num">{r.q ? money(r.q.price, base, 2) : <span className="muted">No price</span>}</td>
                <td className="num">{r.dayPct !== null ? <Signed value={r.dayPct}>{pct(r.dayPct)}</Signed> : '-'}</td>
                <td className={s.lo}><Spark values={r.bars.map(([, v]) => v)} baseline={r.q?.prev} /></td>
                <td className={s.lo}><Spark values={r.history.map(([, v]) => v)} /></td>
                <td className="num">{r.monthPct !== null ? <Signed value={r.monthPct}>{pct(r.monthPct, 1)}</Signed> : '-'}</td>
                <td className={`muted small ${s.lo}`}>{shortDay(r.added_at.slice(0, 10))}</td>
                {canEdit && (
                  <td><div className={s.rowActions}>
                    <button className="small" onClick={() => onOrder({ symbol: r.symbol, side: 'buy' })}>Buy</button>
                    <button className="small" disabled={busy} onClick={async () => { if ((await confirmDialog(`Take ${r.symbol} off the watchlist?`))) remove(r.symbol); }}>Remove</button>
                  </div></td>
                )}
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </section>
  );
}

const STATUS = { open: { label: 'Open', badge: 'open' }, filled: { label: 'Filled', badge: 'paid' }, cancelled: { label: 'Cancelled', badge: 'cancelled' } } as const;

function Orders({ orders, live, base, canEdit, reload, onOrder, title }: {
  orders: DeskOrder[]; live: Record<string, LiveQuote>; base: string; canEdit: boolean; reload: () => void; onOrder: (p: Preset) => void; title: string;
}) {
  const { busy, run } = useSubmit();
  const [status, setStatus] = useState<'all' | 'open' | 'filled' | 'cancelled'>('all');
  const shown = status === 'all' ? orders : orders.filter((o) => o.status === status);
  const cancel = async (o: DeskOrder) => {
    if (!(await confirmDialog(`Cancel the ${o.side} limit order for ${shares(o.quantity)} ${o.symbol}?`))) return;
    run(async () => {
      try {
        await rpc('treasury', 'desk_cancel_order', { p_id: o.id });
        toast.success('Order cancelled', { detail: 'Cancel it with your broker too if you placed it there.' });
        reload();
      } catch (err: any) { toast.error('It wasn’t cancelled', { detail: err.message }); }
    });
  };

  if (orders.length === 0) {
    return (
      <div className="card">
        <EmptyState compact icon="invoice" title="No orders yet"
          line={`A market order fills at the live price. A limit order waits until the price reaches your limit. ${BROKER}`}
          action={canEdit ? { label: 'New order', onClick: () => onOrder({}) } : undefined} />
      </div>
    );
  }

  return (
    <div className="card table-wrap">
      <h3 className={s.cardTitle}>{title}<span>Recorded in Get-ly, not sent to a broker</span></h3>
      {orders.length > 8 && (
        <div className={s.listBar}>
          <Segmented size="sm" label="Order status" value={status} onChange={setStatus} options={[
            { value: 'all', label: `All ${orders.length}` },
            { value: 'open', label: `Open ${orders.filter((o) => o.status === 'open').length}` },
            { value: 'filled', label: `Filled ${orders.filter((o) => o.status === 'filled').length}` },
            { value: 'cancelled', label: `Cancelled ${orders.filter((o) => o.status === 'cancelled').length}` }
          ]} />
        </div>
      )}
      {shown.length === 0 ? (
        <EmptyState compact icon="search" title="No orders with that status" action={{ label: 'Show all orders', onClick: () => setStatus('all') }} />
      ) : (
      <table className={s.collapse}>
        <thead>
          <tr><th className={s.lo}>Placed</th><th>Order</th><th className="num">Shares</th><th className={`num ${s.lo}`}>Limit</th><th className="num">Last</th><th>Status</th><th className="num">Fill</th><th className={s.lo}>Note</th>{canEdit && <th />}</tr>
        </thead>
        <tbody>
          {shown.map((o) => {
            const q = live[o.symbol];
            const away = o.status === 'open' && q && o.limit_price ? ((q.price - Number(o.limit_price)) / Number(o.limit_price)) * 100 : null;
            return (
              <tr key={o.id}>
                <td className={`${d.nowrap} ${s.lo}`}>{shortDay(o.created_at.slice(0, 10))} <span className="muted small">{o.created_at.slice(0, 4)}</span></td>
                <td className={d.nowrap}><span className={`badge ${o.side === 'buy' ? 'active' : 'due'}`}>{o.side === 'buy' ? 'Buy' : 'Sell'}</span> <strong>{o.symbol}</strong> <span className="muted small">{o.order_type === 'market' ? 'market' : 'limit'}</span></td>
                <td className="num">{shares(o.quantity)}</td>
                <td className={`num ${s.lo}`}>{o.limit_price ? money(Number(o.limit_price), base, 2) : '-'}</td>
                <td className="num">
                  {o.status === 'open' && q ? <>{money(q.price, base, 2)}{away !== null && <div className="muted small">{Math.abs(away).toFixed(1)}% {o.side === 'buy' ? (away > 0 ? 'above limit' : 'below limit') : (away < 0 ? 'below limit' : 'above limit')}</div>}</> : '-'}
                </td>
                <td><span className={`badge ${STATUS[o.status].badge}`}>{STATUS[o.status].label}</span></td>
                <td className="num">
                  {o.status === 'filled' && o.fill_price
                    ? <>{money(Number(o.fill_price), base, 2)}<div className="muted small">{o.filled_at ? shortDay(o.filled_at.slice(0, 10)) : ''}{o.trade_id ? '' : ', trade deleted'}</div></>
                    : o.status === 'cancelled' && o.cancelled_at ? <span className="muted small">{shortDay(o.cancelled_at.slice(0, 10))}</span> : '-'}
                </td>
                <td className={`muted small ${s.lo}`}>{o.status === 'cancelled' && o.cancel_reason && o.cancel_reason !== 'Cancelled' ? o.cancel_reason : o.note}</td>
                {canEdit && <td>{o.status === 'open' && <div className={s.rowActions}><button className="small" disabled={busy} onClick={() => cancel(o)}>Cancel</button></div>}</td>}
              </tr>
            );
          })}
        </tbody>
      </table>
      )}
    </div>
  );
}

function OrderForm({ data, preset, live, onClose, onSaved }: {
  data: DeskData; preset: Preset; live: Record<string, LiveQuote>; onClose: () => void; onSaved: () => void;
}) {
  const p = data.portfolio;
  const [form, setForm] = useState({
    symbol: preset.symbol || '', side: (preset.side || 'buy') as Side, order_type: 'market' as 'market' | 'limit',
    quantity: '', limit_price: '', asset_class: 'equity' as AssetClass, note: ''
  });
  const [quote, setQuote] = useState<LiveQuote | null>(preset.symbol ? live[preset.symbol] || null : null);
  const [looking, setLooking] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = <K extends keyof typeof form>(k: K, v: (typeof form)[K]) => setForm((now) => ({ ...now, [k]: v }));

  const symbol = form.symbol.trim().toUpperCase();
  const position = p.positions.find((x) => x.symbol === symbol);
  const heldQty = position ? Number(position.quantity) : 0;
  const isNew = !position;

  const find = async (sym = symbol) => {
    if (!sym) return null;
    setLooking(true);
    try {
      const r = await fetchLive([sym]);
      const q = r.quotes[sym] || null;
      setQuote(q);
      setError(q ? '' : `We couldn’t find a price for ${sym}. Check the ticker.`);
      if (q && !p.positions.some((x) => x.symbol === sym)) setForm((now) => ({ ...now, asset_class: guessClass(q) }));
      return q;
    } catch {
      setError('Prices aren’t available right now. Try again in a minute.');
      return null;
    } finally { setLooking(false); }
  };
  useEffect(() => { if (preset.symbol) find(preset.symbol); }, []); // eslint-disable-line react-hooks/exhaustive-deps

  const qty = Number(form.quantity || 0);
  const limit = Number(form.limit_price || 0);
  const price = form.order_type === 'limit' ? limit : quote?.price ?? 0;
  const crosses = form.order_type === 'limit' && quote && limit > 0 && (form.side === 'buy' ? quote.price <= limit : quote.price >= limit);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        // A market order fills at a fresh price, fetched now
        const q = form.order_type === 'market' ? await find() : quote;
        if (form.order_type === 'market' && !q) return;
        const r = await rpc<{ status: string; fill_price?: number }>('treasury', 'desk_place_order', {
          p_data: { ...form, symbol, price: q?.price ?? null, name: q?.name || position?.name || '', asset_class: isNew ? form.asset_class : null }
        });
        if (r.status === 'filled') {
          toast.success(`${form.side === 'buy' ? 'Bought' : 'Sold'} ${shares(qty)} ${symbol} at ${money(Number(r.fill_price), p.base, 2)}`, { detail: `Portfolio is updated. ${BROKER}` });
        } else {
          toast.success(`Limit order for ${shares(qty)} ${symbol} recorded`, { detail: `It fills here when the price reaches ${money(limit, p.base, 2)} during market hours. ${BROKER}` });
        }
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title="New order" onClose={onClose}>
      <form onSubmit={submit}>
        <p className={d.notice}><Icon name="info" size={16} /> {BROKER} Get-ly never sends orders anywhere.</p>
        <div className="form-grid">
          <label>Ticker
            <input required autoFocus={!preset.symbol} maxLength={15} value={form.symbol}
              onChange={(e) => { set('symbol', e.target.value.toUpperCase()); setQuote(null); }} onBlur={() => find()} placeholder="e.g. NVDA" />
          </label>
          <label>Buy or sell
            <select value={form.side} onChange={(e) => set('side', e.target.value as Side)}>
              <option value="buy">Buy</option>
              <option value="sell">Sell</option>
            </select>
          </label>
          <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>
            {looking ? 'Looking up the price…'
              : quote ? <>{quote.name} · last {money(quote.price, p.base, 2)} at {etTime(quote.time, true)}{quote.open ? '' : ', market closed'}{heldQty > 0 ? ` · you hold ${shares(heldQty)}` : ''}</>
              : 'The name and live price fill in from the ticker.'}
          </p>
          <label>Order type
            <select value={form.order_type} onChange={(e) => set('order_type', e.target.value as 'market' | 'limit')}>
              <option value="market">Market: fill now at the live price</option>
              <option value="limit">Limit: wait for my price</option>
            </select>
          </label>
          <label>Shares
            <input type="number" min="0.000001" step="any" required value={form.quantity} onChange={(e) => set('quantity', e.target.value)} />
          </label>
          {form.order_type === 'limit' && (
            <label>Limit price ({p.base})
              <input type="number" min="0.000001" step="any" required value={form.limit_price} onChange={(e) => set('limit_price', e.target.value)}
                placeholder={quote ? quote.price.toFixed(2) : ''} />
            </label>
          )}
          {isNew && form.side === 'buy' && (
            <label>Asset class
              <select value={form.asset_class} onChange={(e) => set('asset_class', e.target.value as AssetClass)}>
                {CLASSES.map((c) => <option key={c} value={c}>{CLASS_LABEL[c]}</option>)}
              </select>
            </label>
          )}
          <label style={{ gridColumn: '1 / -1' }}>Note<input maxLength={300} value={form.note} onChange={(e) => set('note', e.target.value)} placeholder="Optional" /></label>
        </div>

        {form.side === 'sell' && symbol && heldQty <= 0 && <ErrorNotice message={`The company doesn’t hold ${symbol}, so there is nothing to sell.`} />}
        {form.side === 'sell' && heldQty > 0 && qty > heldQty && <ErrorNotice message={`You hold ${shares(heldQty)} ${symbol}, so you can’t sell ${shares(qty)}.`} />}
        {form.order_type === 'market' && quote && !quote.open && <p className="muted small">The market is closed, so this is recorded at the last price.</p>}
        {crosses && <p className="muted small">The live price is already past this limit, so it fills on the next price check while the market is open.</p>}
        {form.order_type === 'limit' && <p className="muted small">The order stays open until the price reaches the limit during market hours, or until you cancel it.</p>}
        {qty > 0 && price > 0 && (
          <p className={d.estimate}>
            <span>{form.side === 'buy' ? 'Cost' : 'Proceeds'}{form.order_type === 'market' ? ' at the live price' : ' at the limit'}</span>
            <strong>{money(qty * price, p.base, 2)}</strong>
          </p>
        )}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || (form.side === 'sell' && (heldQty <= 0 || qty > heldQty))}>
            {form.order_type === 'market' ? (form.side === 'buy' ? 'Record buy' : 'Record sale') : 'Record limit order'}
          </button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

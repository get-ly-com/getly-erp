import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import { useRouter } from 'next/router';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card, FinancePage, Meter, Signed, Stat, Tabs } from '@/components/FinanceKit';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { AssetClass, CLASSES, CLASS_LABEL, PortfolioData, Quote, analyse } from '@/lib/portfolio';
import { money, shortDay } from '@/lib/treasury';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/finance.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Portfolio() {
  return <AppShell><PortfolioApp /></AppShell>;
}

type View = 'overview' | 'holdings' | 'performance' | 'trades';

const pct = (v: number, digits = 1, sign = false) => `${sign && v > 0 ? '+' : ''}${v.toFixed(digits)}%`;
const lower = (label: string) => label.charAt(0).toLowerCase() + label.slice(1);
const LINE = 'Your investments at live prices, allocation against target, and risk and return against a benchmark.';

const fetchQuotes = async (symbols: string[]) => {
  if (!symbols.length) return { quotes: {} as Record<string, Quote>, missing: [] as string[] };
  const response = await fetch(`/api/finance/quotes?symbols=${symbols.map(encodeURIComponent).join(',')}`);
  if (!response.ok) throw new Error('Prices aren’t available right now');
  return response.json() as Promise<{ quotes: Record<string, Quote>; missing: string[] }>;
};

function PortfolioApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [view, setView] = useState<View>('overview');
  const [data, setData] = useState<PortfolioData | null>(null);
  const [quotes, setQuotes] = useState<Record<string, Quote>>({});
  const [missing, setMissing] = useState<string[]>([]);
  const [rf, setRf] = useState<number | null>(null);
  const [priced, setPriced] = useState(false);
  const [error, setError] = useState('');
  const [trading, setTrading] = useState<{ symbol?: string; side?: 'buy' | 'sell'; amount?: number } | null>(null);
  const [targeting, setTargeting] = useState(false);

  const load = useCallback(async () => {
    try {
      const portfolio = await rpc<PortfolioData>('treasury', 'portfolio');
      setData(portfolio);
      setError('');
      const symbols = [...portfolio.positions.filter((p) => Number(p.quantity) > 0).map((p) => p.symbol), portfolio.benchmark];
      fetchQuotes(Array.from(new Set(symbols)))
        .then((r) => { setQuotes(r.quotes); setMissing(r.missing); })
        .catch(() => setMissing(symbols))
        .finally(() => setPriced(true));
      fetch(`/api/finance/market?base=${portfolio.base}`).then((r) => r.json())
        .then((m) => setRf(m?.curve?.points?.find((p: any) => p.tenor === '3M')?.yld ?? null)).catch(() => setRf(null));
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  // ?buy=SGOV&amount=10000 (from the command centre) opens the trade form ready to go
  const router = useRouter();
  const [opened, setOpened] = useState(false);
  useEffect(() => {
    if (opened || !router.isReady || !data || !priced || !canEdit) return;
    const buy = String(router.query.buy || '').toUpperCase();
    if (/^[A-Z0-9.\-^=]{1,15}$/.test(buy)) {
      setTrading({ symbol: buy, side: 'buy', amount: Number(router.query.amount) || undefined });
      router.replace('/dashboard/finance/portfolio', undefined, { shallow: true });
    }
    setOpened(true);
  }, [router, data, priced, canEdit, opened]);

  const a = useMemo(() => (data && priced ? analyse(data, quotes, rf) : null), [data, quotes, rf, priced]);

  if (error) {
    return <FinancePage title="Portfolio" line={LINE}><ErrorNotice title="Portfolio didn’t load" message={error} onRetry={load} /></FinancePage>;
  }
  if (!data || !a) {
    return <FinancePage title="Portfolio" line={LINE}><SkeletonStats count={4} /><SkeletonTable rows={6} columns={6} /></FinancePage>;
  }

  const base = data.base;
  const benchmark = data.benchmark;
  const benchQuote = quotes[benchmark];
  const held = a.rows.length;
  const actions = canEdit ? <button className="primary" onClick={() => setTrading({})}><Icon name="plus" size={16} /> Record trade</button> : undefined;
  const live = (
    <>
      Live from your trades: {held} {held === 1 ? 'holding' : 'holdings'}, {data.trades.length} trades recorded. Prices from Yahoo Finance{benchQuote?.time ? `, ${new Date(benchQuote.time).toLocaleString('en-US', { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' })}` : ''}.
      {missing.length > 0 && <> No price for {missing.join(', ')}; shown at cost.</>}
    </>
  );

  if (held === 0) {
    return (
      <FinancePage title="Portfolio" line={LINE} actions={actions} live={live}>
        <div className="card">
          <EmptyState icon="money" title="No investments yet"
            line="Record what the company has bought, such as T-bill funds for spare cash, bond funds or shares. Prices, gains and risk then update live."
            action={canEdit ? { label: 'Record first trade', onClick: () => setTrading({}) } : undefined} />
        </div>
        {data.trades.length > 0 && <TradesView data={data} canEdit={canEdit} reload={load} />}
        {trading && <TradeForm data={data} preset={trading} quotes={quotes} onClose={() => setTrading(null)} onSaved={() => { setTrading(null); load(); }} />}
      </FinancePage>
    );
  }

  const r = a.risk;
  const oneYear = a.periods.find((p) => p.period === '1Y')!;

  return (
    <FinancePage title="Portfolio" line={LINE} actions={actions} live={live}>
      <p className="sr-only" role="status" aria-live="polite">{held} {held === 1 ? 'holding' : 'holdings'}, portfolio value {money(a.total, base)}</p>
      <div className="stats">
        <Stat label="Portfolio value" value={money(a.total, base)} note={<Signed value={a.dayChange}>{a.dayChange >= 0 ? '+' : '-'}{money(Math.abs(a.dayChange), base)} today</Signed>} />
        <Stat label="Total gain" value={money(a.unrealised + a.realised, base)} valueTone={a.unrealised + a.realised}
          note={`${pct(a.cost ? (a.unrealised / a.cost) * 100 : 0, 1, true)} on cost · ${money(a.realised, base)} realised`} />
        <Stat label="Return over 1 year" value={pct(oneYear.port, 1, true)} valueTone={oneYear.port} note={`${benchmark} ${pct(oneYear.bench, 1, true)}, at today’s weights`} />
        <Stat label="Volatility" value={pct(r.vol)} note={`Sharpe ${r.sharpe.toFixed(2)} · beta ${r.beta.toFixed(2)}`} />
      </div>

      {(() => {
        const drifting = a.allocation.filter((x) => x.target && Math.abs(x.drift) > 5);
        const worst = a.rows.filter((h) => h.unrealisedPct < -15);
        return (drifting.length > 0 || worst.length > 0) && (
          <div className={`card ${s.attention}`} role="note" aria-label="Needs attention">
            <strong>Needs attention</strong>
            <ul>
              {drifting.length > 0 && <li>{drifting.map((x) => `${CLASS_LABEL[x.asset_class]} ${pct(x.drift, 1, true)}`).join(', ')} off target. See “To get back on target” for the trades.</li>}
              {worst.length > 0 && <li>{worst.map((h) => h.symbol).join(', ')} {worst.length === 1 ? 'is' : 'are'} down more than 15% on cost. Review the reason for holding.</li>}
            </ul>
          </div>
        );
      })()}

      <Tabs<View> value={view} onChange={setView} options={[
        { id: 'overview', label: 'Overview' }, { id: 'holdings', label: 'Holdings' },
        { id: 'performance', label: 'Performance' }, { id: 'trades', label: 'Trades' }
      ]} />

      {view === 'overview' && (
        <>
          <div className={s.grid2}>
            <Card title="Asset allocation" aside={canEdit ? <button className="small" onClick={() => setTargeting(true)}>Set targets</button> : 'Tick shows target'}>
              <div className={s.rows}>
                {a.allocation.map((x) => (
                  <Meter key={x.asset_class}
                    label={`${CLASS_LABEL[x.asset_class]} · ${money(x.value, base)}`}
                    value={<>{x.pct.toFixed(1)}% <span className="muted">{x.target ? `/ ${x.target}%` : 'no target'}</span></>}
                    pct={x.pct} target={x.target || undefined}
                    level={x.target && Math.abs(x.drift) > 5 ? 'warn' : undefined} />
                ))}
              </div>
            </Card>
            <Card title="To get back on target" aside="Trades by asset class">
              {Object.keys(data.targets).length === 0
                ? <EmptyState compact icon="info" title="No targets set" line="Set a target weight for each asset class to see what to buy or sell." action={canEdit ? { label: 'Set targets', onClick: () => setTargeting(true) } : undefined} />
                : a.allocation.every((x) => Math.abs(x.drift) < 1)
                  ? <EmptyState compact tone="done" icon="check" title="On target" line="Every asset class is within 1% of its target." />
                  : (
                    <dl className={s.kv}>
                      {a.allocation.filter((x) => Math.abs(x.drift) >= 1).sort((x, y) => Math.abs(y.trade) - Math.abs(x.trade)).map((x) => (
                        <div key={x.asset_class}>
                          <dt>{x.trade > 0 ? 'Buy' : 'Sell'} {lower(CLASS_LABEL[x.asset_class])} <span className="muted small">{pct(x.drift, 1, true)} off target</span></dt>
                          <dd><Signed value={x.trade}>{money(Math.abs(x.trade), base)}</Signed></dd>
                        </div>
                      ))}
                    </dl>
                  )}
            </Card>
          </div>

          <div className={s.grid2}>
            <Card title="Risk" aside={`Past ${a.days} trading days, today’s holdings`}>
              <dl className={s.kv}>
                <div><dt>Annual return</dt><dd><Signed value={r.annualReturn}>{pct(r.annualReturn, 1, true)}</Signed> <span className="muted small">{benchmark} {pct(r.benchAnnual, 1, true)}</span></dd></div>
                <div><dt>Volatility</dt><dd>{pct(r.vol)}</dd></div>
                <div><dt>Sharpe ratio</dt><dd>{r.sharpe.toFixed(2)} <span className="muted small">over {r.rf.toFixed(2)}% T-bills</span></dd></div>
                <div><dt>Beta to {benchmark}</dt><dd>{r.beta.toFixed(2)}</dd></div>
                <div><dt>Alpha</dt><dd><Signed value={r.alpha}>{pct(r.alpha, 1, true)}</Signed></dd></div>
                <div><dt>Worst drawdown</dt><dd><Signed value={r.maxDrawdown}>{pct(r.maxDrawdown)}</Signed></dd></div>
              </dl>
            </Card>
            <Card title="How much could be lost in a day" aside="Historical, 95% confidence">
              <dl className={s.kv}>
                <div><dt>1-day value at risk</dt><dd><Signed value={-1}>{money(r.var95, base)}</Signed></dd></div>
                <div><dt>Average loss on the worst 5% of days</dt><dd><Signed value={-1}>{money(r.cvar95, base)}</Signed></dd></div>
                <div><dt>As a share of the portfolio</dt><dd>{pct(a.total ? (r.var95 / a.total) * 100 : 0, 2)}</dd></div>
              </dl>
              <p className={s.source}>On 19 days out of 20 in the past year, this portfolio would have lost less than the value at risk.</p>
            </Card>
          </div>
        </>
      )}

      {(view === 'overview' || view === 'holdings') && <HoldingsTable rows={a.rows} base={base} full={view === 'holdings'} canEdit={canEdit} reload={load} onTrade={setTrading} />}

      {view === 'performance' && <PerformanceView a={a} benchmark={benchmark} base={base} />}

      {view === 'trades' && <TradesView data={data} canEdit={canEdit} reload={load} />}

      {trading && <TradeForm data={data} preset={trading} quotes={quotes} onClose={() => setTrading(null)} onSaved={() => { setTrading(null); load(); }} />}
      {targeting && <TargetsForm data={data} onClose={() => setTargeting(false)} onSaved={() => { setTargeting(false); load(); }} />}
    </FinancePage>
  );
}

type Analysis = ReturnType<typeof analyse>;

function HoldingsTable({ rows, base, full, canEdit, reload, onTrade }: {
  rows: Analysis['rows']; base: string; full: boolean; canEdit: boolean; reload: () => void; onTrade: (t: { symbol: string; side: 'buy' | 'sell' }) => void;
}) {
  const { busy, run } = useSubmit();
  const [peek, setPeek] = useState<Analysis['rows'][number] | null>(null);
  const setClass = (symbol: string, cls: AssetClass) => run(async () => {
    try {
      await rpc('treasury', 'set_asset_class', { p_symbol: symbol, p_class: cls });
      toast.success(`${symbol} moved to ${lower(CLASS_LABEL[cls])}`);
      reload();
    } catch (err: any) { toast.error('It wasn’t changed', { detail: err.message }); }
  });

  return (
    <div className="card table-wrap">
      <table>
        <thead>
          <tr>
            <th>Holding</th>{full && <th>Asset class</th>}<th className="num">Shares</th>{full && <th className="num">Average cost</th>}
            <th className="num">Price</th><th className="num">Value</th><th className="num">Weight</th><th className="num">Today</th><th className="num">Gain</th>
            {full && <><th className="num">1 year</th><th className="num">Volatility</th><th className="num">Beta</th>{canEdit && <th />}</>}
          </tr>
        </thead>
        <tbody>
          {rows.map((h) => (
            <tr key={h.symbol} className={s.clickRow} onClick={(ev) => { if (!(ev.target as HTMLElement).closest('a,button,input,select')) setPeek(h); }}
              onKeyDown={(ev) => { if (ev.target === ev.currentTarget && (ev.key === 'Enter' || ev.key === ' ')) { ev.preventDefault(); setPeek(h); } }}
              tabIndex={0} aria-label={`Open ${h.symbol} details`}>
              <td><strong>{h.symbol}</strong> <span className="muted small">{h.name}</span>{!full && <div className="muted small">{CLASS_LABEL[h.asset_class]}</div>}</td>
              {full && (
                <td>
                  {canEdit
                    ? <select value={h.asset_class} disabled={busy} onChange={(e) => setClass(h.symbol, e.target.value as AssetClass)} aria-label={`Asset class for ${h.symbol}`}>
                        {CLASSES.map((c) => <option key={c} value={c}>{CLASS_LABEL[c]}</option>)}
                      </select>
                    : CLASS_LABEL[h.asset_class]}
                </td>
              )}
              <td className="num">{h.quantity.toLocaleString('en-US', { maximumFractionDigits: 4 })}</td>
              {full && <td className="num">{h.avg_cost ? money(Number(h.avg_cost), base, 2) : '-'}</td>}
              <td className="num">{h.price !== null ? money(h.price, base, 2) : <span className="muted">at cost</span>}</td>
              <td className="num">{money(h.value, base)}</td>
              <td className="num">{h.weight.toFixed(1)}%</td>
              <td className="num"><Signed value={h.dayPct}>{pct(h.dayPct, 2, true)}</Signed></td>
              <td className="num"><Signed value={h.unrealised}>{h.unrealised >= 0 ? '+' : '-'}{money(Math.abs(h.unrealised), base)}</Signed> <span className="muted small">{pct(h.unrealisedPct, 1, true)}</span></td>
              {full && (
                <>
                  <td className="num">{h.ret1y !== null ? <Signed value={h.ret1y}>{pct(h.ret1y, 1, true)}</Signed> : '-'}</td>
                  <td className="num">{h.vol !== null ? pct(h.vol) : '-'}</td>
                  <td className="num">{h.beta !== null ? h.beta.toFixed(2) : '-'}</td>
                  {canEdit && <td><div className={s.rowActions}><button className="small" onClick={() => onTrade({ symbol: h.symbol, side: 'buy' })}>Buy</button><button className="small" onClick={() => onTrade({ symbol: h.symbol, side: 'sell' })}>Sell</button></div></td>}
                </>
              )}
            </tr>
          ))}
        </tbody>
      </table>
      <Drawer open={!!peek} title={peek?.symbol || ''} subtitle={peek?.name} onClose={() => setPeek(null)}
        footer={peek && canEdit ? <><button className="primary" onClick={() => { onTrade({ symbol: peek.symbol, side: 'buy' }); setPeek(null); }}>Buy</button><button onClick={() => { onTrade({ symbol: peek.symbol, side: 'sell' }); setPeek(null); }}>Sell</button></> : undefined}>
        {peek && (
          <dl className={s.kv}>
            <div><dt>Asset class</dt><dd>{CLASS_LABEL[peek.asset_class]}</dd></div>
            <div><dt>Shares</dt><dd>{peek.quantity.toLocaleString('en-US', { maximumFractionDigits: 4 })}</dd></div>
            <div><dt>Average cost</dt><dd>{peek.avg_cost ? money(Number(peek.avg_cost), base, 2) : '-'}</dd></div>
            <div><dt>Price</dt><dd>{peek.price !== null ? money(peek.price, base, 2) : 'At cost'}</dd></div>
            <div><dt>Value</dt><dd>{money(peek.value, base)} ({peek.weight.toFixed(1)}% of the portfolio)</dd></div>
            <div><dt>Today</dt><dd><Signed value={peek.dayPct}>{pct(peek.dayPct, 2, true)}</Signed></dd></div>
            <div><dt>Gain</dt><dd><Signed value={peek.unrealised}>{peek.unrealised >= 0 ? '+' : '-'}{money(Math.abs(peek.unrealised), base)}</Signed> ({pct(peek.unrealisedPct, 1, true)})</dd></div>
            <div><dt>1 year</dt><dd>{peek.ret1y !== null ? pct(peek.ret1y, 1, true) : '-'}</dd></div>
            <div><dt>Volatility</dt><dd>{peek.vol !== null ? pct(peek.vol) : '-'}</dd></div>
            <div><dt>Beta</dt><dd>{peek.beta !== null ? peek.beta.toFixed(2) : '-'}</dd></div>
          </dl>
        )}
      </Drawer>
    </div>
  );
}

function PerformanceView({ a, benchmark, base }: { a: Analysis; benchmark: string; base: string }) {
  const top = Math.max(1, ...a.periods.flatMap((p) => [Math.abs(p.port), Math.abs(p.bench)]));
  return (
    <>
      <Card title={`Growth of 100 against ${benchmark}`} aside="Today’s holdings over the past year">
        <GrowthChart points={a.growthLine} benchmark={benchmark} />
        <div className={s.legend}><span><i /> Portfolio</span><span><i className={s.s2} /> {benchmark}</span></div>
      </Card>
      <div className={s.grid2}>
        <Card title="Return by period" aside={`Against ${benchmark}`}>
          <div className={s.bars} style={{ height: 220 }}>
            {a.periods.map((p) => (
              <div key={p.period} className={s.barCol}>
                <span className={`${s.barValue} ${p.port - p.bench >= 0 ? s.up : s.down}`}>{pct(p.port - p.bench, 1, true)}</span>
                <div className={s.barPair}>
                  <div className={s.bar} style={{ height: `${(Math.max(0, p.port) / top) * 85}%` }} title={`Portfolio ${pct(p.port, 1, true)}`} />
                  <div className={`${s.bar} ${s.s2}`} style={{ height: `${(Math.max(0, p.bench) / top) * 85}%` }} title={`${benchmark} ${pct(p.bench, 1, true)}`} />
                </div>
                <span className={s.barLabel}>{p.period}</span>
              </div>
            ))}
          </div>
          <div className={s.legend}><span>Figure above each pair is the lead over {benchmark}</span></div>
        </Card>
        <Card title="Returns" aside="Portfolio / benchmark">
          <dl className={s.kv}>
            {a.periods.map((p) => (
              <div key={p.period}><dt>{p.period}</dt><dd><Signed value={p.port}>{pct(p.port, 2, true)}</Signed> <span className="muted small">/ {pct(p.bench, 2, true)}</span></dd></div>
            ))}
            <div><dt>Gains since bought</dt><dd><Signed value={a.unrealised}>{money(a.unrealised, base)}</Signed> <span className="muted small">unrealised</span></dd></div>
            <div><dt>Gains taken</dt><dd><Signed value={a.realised}>{money(a.realised, base)}</Signed> <span className="muted small">realised</span></dd></div>
          </dl>
        </Card>
      </div>
    </>
  );
}

function GrowthChart({ points, benchmark }: { points: { date: string; port: number; bench: number }[]; benchmark: string }) {
  if (points.length < 2) return <p className="muted">Not enough price history yet.</p>;
  const W = 760, H = 260, pad = { l: 44, r: 16, t: 14, b: 28 };
  const all = points.flatMap((p) => [p.port, p.bench]).concat(100);
  const lo = Math.min(...all) * 0.98, hi = Math.max(...all) * 1.02;
  const x = (i: number) => pad.l + (i / (points.length - 1)) * (W - pad.l - pad.r);
  const y = (v: number) => pad.t + (1 - (v - lo) / (hi - lo)) * (H - pad.t - pad.b);
  const path = (key: 'port' | 'bench') => points.map((p, i) => `${i ? 'L' : 'M'}${x(i).toFixed(1)},${y(p[key]).toFixed(1)}`).join(' ');
  const ticks = Array.from({ length: 5 }, (_, i) => lo + ((hi - lo) * i) / 4);
  const months = points.map((p, i) => ({ i, m: p.date.slice(0, 7) })).filter((p, i, arr) => i === 0 || p.m !== arr[i - 1].m);
  const last = points[points.length - 1];
  return (
    <svg className={s.curve} viewBox={`0 0 ${W} ${H}`} role="img" aria-label={`Portfolio growth against ${benchmark}: portfolio ${(last.port - 100).toFixed(1)}%, ${benchmark} ${(last.bench - 100).toFixed(1)}% since ${points[0].date}`}>
      {ticks.map((t) => <g key={t}><line className={s.grid} x1={pad.l} x2={W - pad.r} y1={y(t)} y2={y(t)} /><text x={pad.l - 6} y={y(t) + 4} textAnchor="end">{t.toFixed(0)}</text></g>)}
      {months.filter((_, i) => i % 2 === 0).map((m) => <text key={m.m} x={x(m.i)} y={H - 8} textAnchor="middle">{new Date(`${m.m}-01T00:00:00Z`).toLocaleDateString('en-US', { month: 'short', timeZone: 'UTC' })}</text>)}
      <line className={s.grid} x1={pad.l} x2={W - pad.r} y1={y(100)} y2={y(100)} strokeDasharray="4 4" />
      <path d={path('bench')} fill="none" stroke="var(--series-2)" strokeWidth={2} />
      <path className={s.line} d={path('port')} />
      <text x={W - pad.r} y={y(last.port) - 6} textAnchor="end" style={{ fill: 'var(--series-1)', fontWeight: 600 }}>{last.port.toFixed(1)}</text>
    </svg>
  );
}

function TradesView({ data, canEdit, reload }: { data: PortfolioData; canEdit: boolean; reload: () => void }) {
  const { busy, run } = useSubmit();
  const remove = async (id: string, label: string) => {
    if (!(await confirmDialog(`Delete this trade: ${label}?`))) return;
    run(async () => {
      try {
        await rpc('treasury', 'delete_trade', { p_id: id });
        toast.success('Trade deleted', { detail: 'Positions and gains are worked out again.' });
        reload();
      } catch (err: any) { toast.error('It wasn’t deleted', { detail: err.message }); }
    });
  };
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>Date</th><th>Trade</th><th className="num">Shares</th><th className="num">Price</th><th className="num">Fees</th><th className="num">Total</th><th>Note</th>{canEdit && <th />}</tr></thead>
        <tbody>
          {data.trades.map((t) => {
            const amount = Number(t.quantity) * Number(t.price);
            const total = t.side === 'buy' ? amount + Number(t.fees) : amount - Number(t.fees);
            return (
              <tr key={t.id}>
                <td>{shortDay(t.trade_date)} <span className="muted small">{t.trade_date.slice(0, 4)}</span></td>
                <td><span className={`badge ${t.side === 'buy' ? 'active' : 'due'}`}>{t.side === 'buy' ? 'Buy' : 'Sell'}</span> <strong>{t.symbol}</strong></td>
                <td className="num">{Number(t.quantity).toLocaleString('en-US', { maximumFractionDigits: 4 })}</td>
                <td className="num">{money(Number(t.price), data.base, 2)}</td>
                <td className="num">{money(Number(t.fees), data.base, 2)}</td>
                <td className="num"><Signed value={t.side === 'sell' ? 1 : -1}>{money(total, data.base, 2)}</Signed></td>
                <td className="muted small">{t.note}</td>
                {canEdit && <td><div className={s.rowActions}><button className="small" disabled={busy} onClick={() => remove(t.id, `${t.side} ${t.quantity} ${t.symbol}`)}>Delete</button></div></td>}
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );
}

function TradeForm({ data, preset, quotes, onClose, onSaved }: {
  data: PortfolioData; preset: { symbol?: string; side?: 'buy' | 'sell'; amount?: number }; quotes: Record<string, Quote>; onClose: () => void; onSaved: () => void;
}) {
  const known = data.positions.find((p) => p.symbol === preset.symbol);
  const presetQuote = preset.symbol ? quotes[preset.symbol] : undefined;
  const [form, setForm] = useState({
    symbol: preset.symbol || '', side: preset.side || 'buy',
    // An amount of money to invest becomes whole shares at today's price
    quantity: preset.amount && presetQuote ? String(Math.floor(preset.amount / presetQuote.price)) : '',
    price: presetQuote ? presetQuote.price.toFixed(2) : '',
    fees: '0', trade_date: data.as_of, asset_class: (known?.asset_class || 'equity') as AssetClass, note: ''
  });
  const [lookup, setLookup] = useState<Quote | null>(preset.symbol ? quotes[preset.symbol] || null : null);
  const [looking, setLooking] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: keyof typeof form, value: string) => setForm((now) => ({ ...now, [key]: value }));
  const isNew = !data.positions.some((p) => p.symbol === form.symbol.toUpperCase());

  // Closing price on the trade date, from the history already fetched
  const priceOn = (q: Quote | null, date: string) => {
    if (!q) return null;
    if (date >= data.as_of) return q.price;
    const row = q.history.find(([d]) => d >= date);
    return row ? row[1] : null;
  };

  const find = async () => {
    const symbol = form.symbol.trim().toUpperCase();
    if (!symbol) return;
    setLooking(true);
    try {
      const r = await fetchQuotes([symbol]);
      const q = r.quotes[symbol] || null;
      setLookup(q);
      setError(q ? '' : `We couldn’t find a price for ${symbol}. Check the ticker, or enter the price yourself.`);
      if (q) {
        const guess = q.type === 'ETF' && /treasury|t-bill|money market|0-3 month|ultra.?short/i.test(q.name || '') ? 'cash'
          : q.type === 'ETF' && /bond|aggregate|income|credit/i.test(q.name || '') ? 'bond'
          : /gold|silver|commodit|reit|real estate|bitcoin/i.test(q.name || '') ? 'alternative' : 'equity';
        setForm((now) => ({ ...now, symbol, price: now.price || (priceOn(q, now.trade_date) ?? q.price).toFixed(2), asset_class: isNew ? guess : now.asset_class }));
      }
    } finally { setLooking(false); }
  };

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('treasury', 'record_trade', { p_data: { ...form, symbol: form.symbol.trim().toUpperCase(), name: lookup?.name || '' } });
        toast.success(`${form.side === 'buy' ? 'Bought' : 'Sold'} ${form.quantity} ${form.symbol.toUpperCase()}`, { detail: 'Positions and gains are updated.' });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  const total = Number(form.quantity || 0) * Number(form.price || 0);
  const held = data.positions.find((p) => p.symbol === form.symbol.toUpperCase());

  return (
    <Modal title="Record trade" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Ticker
            <input required autoFocus={!preset.symbol} maxLength={15} value={form.symbol} onChange={(e) => { set('symbol', e.target.value.toUpperCase()); setLookup(null); }} onBlur={find} placeholder="e.g. SGOV" />
          </label>
          <label>Buy or sell
            <select value={form.side} onChange={(e) => set('side', e.target.value)}>
              <option value="buy">Buy</option>
              <option value="sell">Sell</option>
            </select>
          </label>
          <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>
            {looking ? 'Looking up the price…' : lookup ? <>{lookup.name} · last {money(lookup.price, data.base, 2)}{held && Number(held.quantity) > 0 ? ` · you hold ${Number(held.quantity)}` : ''}</> : 'The name and price fill in from the ticker.'}
          </p>
          <label>Trade date<input type="date" required max={data.as_of} value={form.trade_date} onChange={(e) => {
            const date = e.target.value;
            const p = priceOn(lookup, date);
            setForm((now) => ({ ...now, trade_date: date, price: p ? p.toFixed(2) : now.price }));
          }} /></label>
          <label>Shares<input type="number" min="0.000001" step="any" required value={form.quantity} onChange={(e) => set('quantity', e.target.value)} /></label>
          <label>Price per share ({data.base})<input type="number" min="0.000001" step="any" required value={form.price} onChange={(e) => set('price', e.target.value)} /></label>
          <label>Fees ({data.base})<input type="number" min="0" step="0.01" value={form.fees} onChange={(e) => set('fees', e.target.value)} /></label>
          {isNew && (
            <label>Asset class
              <select value={form.asset_class} onChange={(e) => set('asset_class', e.target.value)}>
                {CLASSES.map((c) => <option key={c} value={c}>{CLASS_LABEL[c]}</option>)}
              </select>
            </label>
          )}
          <label style={{ gridColumn: '1 / -1' }}>Note<input maxLength={300} value={form.note} onChange={(e) => set('note', e.target.value)} placeholder="Optional" /></label>
        </div>
        {total > 0 && <p className="muted">{form.side === 'buy' ? 'Cost' : 'Proceeds'}: <strong>{money(form.side === 'buy' ? total + Number(form.fees || 0) : total - Number(form.fees || 0), data.base, 2)}</strong></p>}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>{form.side === 'buy' ? 'Record buy' : 'Record sale'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function TargetsForm({ data, onClose, onSaved }: { data: PortfolioData; onClose: () => void; onSaved: () => void }) {
  const [targets, setTargets] = useState<Record<AssetClass, string>>(() =>
    Object.fromEntries(CLASSES.map((c) => [c, data.targets[c] !== undefined ? String(data.targets[c]) : '0'])) as Record<AssetClass, string>);
  const [benchmark, setBenchmark] = useState(data.benchmark);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const total = CLASSES.reduce((sum, c) => sum + Number(targets[c] || 0), 0);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('treasury', 'set_targets', { p_targets: Object.fromEntries(CLASSES.map((c) => [c, Number(targets[c] || 0)])), p_benchmark: benchmark });
        toast.success('Targets saved');
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title="Allocation targets" onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">The share of the portfolio you want in each asset class. They need to add up to 100%.</p>
        <div className="form-grid">
          {CLASSES.map((c) => (
            <label key={c}>{CLASS_LABEL[c]} (%)<input type="number" min="0" max="100" step="0.5" value={targets[c]} onChange={(e) => setTargets((now) => ({ ...now, [c]: e.target.value }))} /></label>
          ))}
          <label>Benchmark ticker<input required maxLength={15} value={benchmark} onChange={(e) => setBenchmark(e.target.value.toUpperCase())} placeholder="SPY" /></label>
        </div>
        <p className={Math.abs(total - 100) < 0.01 ? 'muted' : 'error'}>Total {total}%</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || Math.abs(total - 100) >= 0.01}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

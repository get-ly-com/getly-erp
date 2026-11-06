import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import { Card, FinancePage, Signed, Stat, Tabs } from '@/components/FinanceKit';
import { DESK_RISK, ORDERS, POSITIONS, big, pct, signedBig, usd } from '@/lib/finance';
import s from '@/styles/finance.module.css';

export default function TradingDesk() {
  return <AppShell><TradingApp /></AppShell>;
}

type View = 'overview' | 'positions' | 'orders';

function TradingApp() {
  const [view, setView] = useState<View>('overview');
  const [live, setLive] = useState(true);
  const [prices, setPrices] = useState(() => Object.fromEntries(POSITIONS.map((p) => [p.symbol, p.price])));

  // A small random walk so the blotter feels live. Paused when the tab is hidden or the user stops it.
  useEffect(() => {
    if (!live) return;
    const timer = setInterval(() => {
      if (document.hidden) return;
      setPrices((now) => Object.fromEntries(Object.entries(now).map(([sym, px]) => [sym, +(px * (1 + (Math.random() - 0.5) * 0.0012)).toFixed(2)])));
    }, 1500);
    return () => clearInterval(timer);
  }, [live]);

  const rows = useMemo(() => POSITIONS.map((p) => {
    const price = prices[p.symbol];
    const pnl = (price - p.avgPrice) * p.qty;
    return { ...p, price, pnl, pnlPct: ((price - p.avgPrice) / p.avgPrice) * 100, value: price * p.qty };
  }), [prices]);

  const marketPnl = rows.reduce((sum, r) => sum + r.pnl, 0);
  const exposure = rows.reduce((sum, r) => sum + r.value, 0);
  const netPnl = marketPnl + DESK_RISK.slippage + DESK_RISK.commission;
  const traded = ORDERS.reduce((sum, o) => sum + o.filled * (o.avgFill || 0), 0);
  const waterfall = [
    { label: 'Market P&L', value: marketPnl },
    { label: 'Slippage', value: DESK_RISK.slippage },
    { label: 'Commission', value: DESK_RISK.commission },
    { label: 'Net P&L', value: netPnl, total: true }
  ];
  const peak = Math.max(...waterfall.map((w) => Math.abs(w.value)));

  return (
    <FinancePage
      title="Trading desk"
      line="Live positions, orders in flight and the day's P&L across the book."
      actions={<button onClick={() => setLive((on) => !on)}>{live ? 'Pause prices' : 'Resume prices'}</button>}
    >
      <div className="stats">
        <Stat label="Net P&L today" value={signedBig(netPnl, 1)} valueTone={netPnl} note={`${pct((marketPnl / exposure) * 100)} of exposure`} />
        <Stat label="Gross exposure" value={big(exposure)} note={`${rows.length} open positions`} />
        <Stat label="1-day VaR (95%)" value={big(DESK_RISK.var1d)} note={`${pct((DESK_RISK.var1d / exposure) * 100)} of exposure`} />
        <Stat label="Execution quality" value="98.7%" note="4bp better than arrival price" />
      </div>

      <Tabs<View> value={view} onChange={setView} options={[{ id: 'overview', label: 'Overview' }, { id: 'positions', label: 'Positions' }, { id: 'orders', label: 'Orders' }]} />

      {view === 'overview' && (
        <>
          <div className={s.grid2}>
            <Card title="P&L waterfall" aside="Today">
              <div className={s.bars}>
                {waterfall.map((w) => (
                  <div key={w.label} className={s.barCol}>
                    <span className={`${s.barValue} ${s[w.value >= 0 ? 'up' : 'down']}`}>{signedBig(w.value, 1)}</span>
                    <div className={`${s.bar} ${w.total ? '' : w.value >= 0 ? s.good : s.danger}`} style={{ height: `${(Math.abs(w.value) / peak) * 80}%` }} />
                    <span className={s.barLabel}>{w.label}</span>
                  </div>
                ))}
              </div>
            </Card>
            <Card title="Desk risk" aside="Updated live">
              <dl className={s.kv}>
                <div><dt>1-day VaR</dt><dd>{big(DESK_RISK.var1d)}</dd></div>
                <div><dt>Margin used</dt><dd>{big(DESK_RISK.margin)}</dd></div>
                <div><dt>Leverage</dt><dd>{DESK_RISK.leverage.toFixed(2)}x</dd></div>
                <div><dt>Largest single name</dt><dd>{DESK_RISK.concentration.toFixed(1)}%</dd></div>
                <div><dt>Beta-adjusted exposure</dt><dd>{DESK_RISK.beta.toFixed(2)}</dd></div>
                <div><dt>Volume traded</dt><dd>{big(traded, 1)}</dd></div>
              </dl>
            </Card>
          </div>
          <div className={s.grid2}>
            <PositionsTable rows={rows} compact />
            <OrdersTable compact />
          </div>
        </>
      )}
      {view === 'positions' && <PositionsTable rows={rows} />}
      {view === 'orders' && <OrdersTable />}
    </FinancePage>
  );
}

function PositionsTable({ rows, compact }: { rows: any[]; compact?: boolean }) {
  return (
    <div className="card table-wrap">
      <table>
        <thead>
          <tr>
            <th>Symbol</th>
            {!compact && <th className="num">Quantity</th>}
            {!compact && <th className="num">Avg price</th>}
            <th className="num">Last</th>
            {!compact && <th className="num">Market value</th>}
            <th className="num">P&L</th>
            <th className="num">%</th>
            {!compact && <th className="num">Fill quality</th>}
          </tr>
        </thead>
        <tbody>
          {rows.map((r) => (
            <tr key={r.symbol}>
              <td><strong>{r.symbol}</strong> <span className="muted small">{r.name}</span></td>
              {!compact && <td className="num">{r.qty.toLocaleString()}</td>}
              {!compact && <td className="num">{usd(r.avgPrice, 2)}</td>}
              <td className="num">{usd(r.price, 2)}</td>
              {!compact && <td className="num">{big(r.value)}</td>}
              <td className="num"><Signed value={r.pnl}>{signedBig(r.pnl, 1)}</Signed></td>
              <td className="num"><Signed value={r.pnlPct}>{pct(r.pnlPct, 2, true)}</Signed></td>
              {!compact && <td className="num">{r.execution}%</td>}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

const STATUS_LABEL = { new: 'New', partial: 'Part filled', filled: 'Filled' } as const;
const STATUS_CLASS = { new: 'new', partial: 'partial', filled: 'paid' } as const;

function OrdersTable({ compact }: { compact?: boolean }) {
  return (
    <div className="card table-wrap">
      <table>
        <thead>
          <tr>
            <th>Order</th>
            <th>Side</th>
            <th className="num">Filled</th>
            {!compact && <th className="num">Limit</th>}
            {!compact && <th className="num">Avg fill</th>}
            {!compact && <th>Urgency</th>}
            <th>Status</th>
          </tr>
        </thead>
        <tbody>
          {ORDERS.map((o) => (
            <tr key={o.id}>
              <td><strong>{o.symbol}</strong> <span className="muted small">#{o.id}</span></td>
              <td><Signed value={o.side === 'Buy' ? 1 : -1}>{o.side}</Signed></td>
              <td className="num">{o.filled.toLocaleString()} / {o.qty.toLocaleString()}</td>
              {!compact && <td className="num">{usd(o.limit, 2)}</td>}
              {!compact && <td className="num">{o.avgFill ? usd(o.avgFill, 2) : '—'}</td>}
              {!compact && <td>{o.urgency}</td>}
              <td><span className={`badge ${STATUS_CLASS[o.status]}`}>{STATUS_LABEL[o.status]}</span></td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

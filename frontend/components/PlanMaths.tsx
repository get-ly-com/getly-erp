// The forecast and stock maths for one item, shown with its own numbers so anyone can check them
import { monthName, ops, qty } from '@/components/OpsKit';
import { money } from '@/lib/api';

const MONTHS = ['J', 'F', 'M', 'A', 'M', 'J', 'J', 'A', 'S', 'O', 'N', 'D'];
const n1 = (value: number | string) => Number(value).toLocaleString(undefined, { maximumFractionDigits: 2 });

// Bars for the last 24 months and the next 6, with the reorder point as a dashed line
export function DemandChart({ plan, height = 160 }: { plan: any; height?: number }) {
  const history = plan.history as any[];
  const forecast = plan.forecast as any[];
  const all = [...history.map((h) => Number(h.quantity)), ...forecast.map((f) => Number(f.quantity))];
  const top = Math.max(1, ...all) * 1.1;
  const width = 600;
  const pad = 22;
  const bar = (width - pad) / all.length;
  const y = (v: number) => height - 18 - (v / top) * (height - 30);
  return (
    <svg className={ops.chart} viewBox={`0 0 ${width} ${height}`} role="img"
      aria-label={`Units sold each month for two years, then the forecast for ${forecast.length} months`}>
      {[0.5, 1].map((f) => <line key={f} className={ops.grid} x1={pad} x2={width} y1={y(top * f / 1.1)} y2={y(top * f / 1.1)} />)}
      <text className={ops.axis} x={0} y={y(top / 1.1) + 3}>{Math.round(top / 1.1)}</text>
      {all.map((v, i) => {
        const isForecast = i >= history.length;
        const month = isForecast ? forecast[i - history.length].month : history[i].month;
        return (
          <g key={i}>
            <rect className={isForecast ? ops.fore : ops.hist} x={pad + i * bar + 1} width={Math.max(1, bar - 2)} y={y(v)} height={Math.max(0, height - 18 - y(v))}>
              <title>{`${monthName(month, true)}: ${n1(v)}${isForecast ? ' forecast' : ' sold'}`}</title>
            </rect>
            {new Date(`${month}T00:00:00`).getMonth() === 0 && <text className={ops.axis} x={pad + i * bar} y={height - 4}>{month.slice(0, 4)}</text>}
          </g>
        );
      })}
      {plan.reorder_point > 0 && <line className={ops.rop} x1={pad} x2={width} y1={y(plan.reorder_point)} y2={y(plan.reorder_point)} />}
    </svg>
  );
}

export function Sparkline({ plan }: { plan: any }) {
  const history = (plan.history as any[]).slice(-12).map((h) => Number(h.quantity));
  const forecast = (plan.forecast as any[]).slice(0, 3).map((f) => Number(f.quantity));
  const all = [...history, ...forecast];
  const top = Math.max(1, ...all);
  return (
    <svg className={ops.spark} width={90} height={22} viewBox="0 0 90 22" aria-hidden>
      {all.map((v, i) => <rect key={i} className={i >= history.length ? ops.f : undefined} x={i * 6} width={5} y={22 - (v / top) * 20} height={(v / top) * 20} />)}
    </svg>
  );
}

export function SeasonBars({ plan }: { plan: any }) {
  const idx = (plan.indices as number[]).map(Number);
  const top = Math.max(1.2, ...idx);
  const now = new Date().getMonth();
  return (
    <div>
      <div className={ops.indexBars} role="img" aria-label={`Seasonal index by month: ${idx.map((v, i) => `${MONTHS[i]} ${v.toFixed(2)}`).join(', ')}`}>
        {idx.map((v, i) => <span key={i} title={`${v.toFixed(2)}`} style={{ height: `${(v / top) * 100}%`, opacity: i === now ? 1 : 0.65 }} />)}
      </div>
      <div className={ops.indexLabels}>{MONTHS.map((m, i) => <span key={i} style={i === now ? { fontWeight: 700, color: 'var(--text)' } : undefined}>{m}</span>)}</div>
    </div>
  );
}

export function ForecastMaths({ plan }: { plan: any }) {
  if (plan.status === 'no_history') {
    return <p className="muted">No sales yet in the last two years, so there is nothing to learn from. Import past sales if you have them.</p>;
  }
  const next = plan.forecast[0];
  const history = (plan.history as any[]).filter((h, i, all) => i >= all.length - plan.months_of_history);
  const overall = history.reduce((sum, h) => sum + Number(h.quantity), 0) / history.length;
  const last3 = (plan.history as any[]).slice(-3);
  const nextMonth = new Date(`${next.month}T00:00:00`).getMonth();
  return (
    <div className={ops.maths}>
      {plan.seasonal ? (
        <>
          <div className={ops.mathRow}><span>Average month over two years</span><strong>{n1(overall)}</strong></div>
          <div className={ops.mathRow}>
            <span>Seasonal index for {monthName(next.month, true).split(' ')[0]}: that month's average ÷ the overall average</span>
            <strong>{Number(plan.indices[nextMonth]).toFixed(2)}</strong>
          </div>
          <div className={ops.mathRow}>
            <span>Level: the last three months with the season taken out, averaged<br />
              <code>{last3.map((h) => `${qty(h.quantity)} ÷ ${Number(plan.indices[new Date(`${h.month}T00:00:00`).getMonth()]).toFixed(2)}`).join(', ')}</code></span>
            <strong>{n1(plan.level)}</strong>
          </div>
        </>
      ) : (
        <div className={ops.mathRow}>
          <span>Level: average of the last three months ({last3.map((h) => qty(h.quantity)).join(', ')}). Seasons need two full years of sales; this item has {plan.months_of_history} months.</span>
          <strong>{n1(plan.level)}</strong>
        </div>
      )}
      <div className={ops.mathRow}><span>Forecast for {monthName(next.month, true)}: level × index <code>{n1(plan.level)} × {Number(next.index).toFixed(2)}</code></span><strong>{n1(next.quantity)}</strong></div>
      <div className={ops.mathRow}><span>Variability (σ): how far the last 12 months, season taken out, stray from their average</span><strong>{n1(plan.sigma)}</strong></div>
    </div>
  );
}

export function StockMaths({ plan, orderCost, holdingRate, reviewDays }: { plan: any; orderCost: number; holdingRate: number; reviewDays: number }) {
  if (plan.status === 'no_history') return null;
  const leadMonths = plan.lead_days / 30;
  const source: Record<string, string> = { item: 'set on this item', supplier: "the supplier's lead time", observed: 'what deliveries show', default: 'the company default' };
  return (
    <div className={ops.maths}>
      <div className={ops.mathRow}><span>Lead time ({source[plan.lead_source]})</span><strong>{plan.lead_days} days</strong></div>
      <div className={ops.mathRow}>
        <span>Safety stock = z × σ × √(lead time in months), for a {plan.service_level}% chance of not running out<br />
          <code>{Number(plan.z).toFixed(2)} × {n1(plan.sigma)} × √{leadMonths.toFixed(2)} = {(Number(plan.z) * Number(plan.sigma) * Math.sqrt(leadMonths)).toFixed(2)}</code>, rounded up</span>
        <strong>{qty(plan.safety_stock)}</strong>
      </div>
      <div className={ops.mathRow}>
        <span>Demand during the lead time = next month's forecast ÷ 30 × lead days<br /><code>{n1(plan.next_month)} ÷ 30 × {plan.lead_days} = {n1(plan.lead_time_demand)}</code></span>
        <strong>{n1(plan.lead_time_demand)}</strong>
      </div>
      <div className={ops.mathRow}><span>Reorder point = lead time demand + safety stock, rounded up</span><strong>{qty(plan.reorder_point)}</strong></div>
      <div className={ops.mathRow}>
        <span>Stock position = on hand {qty(plan.on_hand)} + on order {qty(plan.on_order)} + requested {qty(plan.requested)}</span>
        <strong className={Number(plan.position) <= plan.reorder_point ? ops.bad : undefined}>{qty(plan.position)}</strong>
      </div>
      {plan.order_method === 'eoq' ? (
        <div className={ops.mathRow}>
          <span>Economic order quantity = √(2 × yearly demand × cost per order ÷ yearly holding cost per unit)<br />
            <code>√(2 × {n1(plan.annual_demand)} × {money(orderCost)} ÷ ({money(plan.unit_cost)} × {holdingRate}%))</code></span>
          <strong>{plan.eoq ? qty(plan.eoq) : 'Needs a cost'}</strong>
        </div>
      ) : (
        <div className={ops.mathRow}>
          <span>Order up to = reorder point + {reviewDays} days of demand until the next review</span>
          <strong>{qty(plan.order_up_to)}</strong>
        </div>
      )}
      <div className={ops.mathRow}>
        <span>Suggested order {Number(plan.position) <= plan.reorder_point ? '' : '(stock position is above the reorder point, so nothing yet)'}
          {plan.pack_size ? `, in packs of ${plan.pack_size}` : ''}{plan.min_order_qty ? `, at least ${plan.min_order_qty}` : ''}</span>
        <strong>{qty(plan.suggested)}</strong>
      </div>
    </div>
  );
}

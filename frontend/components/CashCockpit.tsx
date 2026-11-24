import { useMemo, useState } from 'react';
import Link from 'next/link';
import { rpc } from '@/lib/db';
import { money } from '@/lib/treasury';
import { toast } from '@/components/Toast';
import c from '@/styles/cash-cockpit.module.css';

// The live cash cockpit: the full 13-week forecast (payroll, bills, receipts, leases, recurring invoices and
// your adjustments) with switches to try fixes before committing. Nothing changes until the plan is sent to
// the Cash shortfall agent and approved there.

type FWeek = { week: number; start: string; end: string; opening: number; closing: number; net: number;
  receipts: number; payables: number; payroll: number; leases: number; recurring: number; manual: number };
export type Cockpit = {
  forecast: { start: string; end: string; currency: string; opening_cash: number; weeks: FWeek[] };
  min_cash: number;
  receipts: { customer_id: string; customer: string; amount: number; invoices: string; oldest_due: string; days_late: number }[];
  bills: { bill_id: string; bill_number: string; vendor: string; amount: number; due_date: string; pays_on: string }[];
  lines: { id: string; lender: string; kind: string; room: number; rate: number; rate_type: string }[];
};

const day = (v: string) => new Date(`${String(v).slice(0, 10)}T00:00:00`);
const short = (v: string) => day(v).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
const weekOf = (weeks: FWeek[], d: string) => {
  const i = weeks.findIndex((w) => d >= w.start && d <= w.end);
  return i < 0 ? (d < weeks[0].start ? 0 : -1) : i;
};

export default function CashCockpit({ data, canEdit }: { data: Cockpit; canEdit: boolean }) {
  const weeks = data.forecast.weeks.map((w) => ({ ...w, closing: Number(w.closing), net: Number(w.net) }));
  const cur = data.forecast.currency;
  const floor = Number(data.min_cash) || 0;
  const firstShort = weeks.findIndex((w) => w.closing < 0);

  // Levers: everything the forecast counts on starts on, fixes start off
  const [missing, setMissing] = useState<Record<string, boolean>>({});
  const [delayed, setDelayed] = useState<Record<string, boolean>>({});
  const [draw, setDraw] = useState(0);
  const [hover, setHover] = useState<number | null>(null);
  const [sending, setSending] = useState(false);
  const line = data.lines[0];

  const plan = useMemo(() => {
    const delta = new Array(weeks.length).fill(0);
    const moveTo = firstShort >= 0 ? firstShort + 1 : -1;
    data.receipts.forEach((r) => { if (missing[r.customer_id]) delta[0] -= Number(r.amount); });
    data.bills.forEach((b) => {
      if (!delayed[b.bill_id]) return;
      const from = weekOf(weeks, b.pays_on);
      if (from < 0) return;
      delta[from] += Number(b.amount);
      if (moveTo >= 0 && moveTo < weeks.length) delta[moveTo] -= Number(b.amount);
    });
    if (draw > 0) delta[Math.max(0, (firstShort >= 0 ? firstShort : 0) - 1)] += draw;
    let run = 0;
    return weeks.map((w, i) => { run += delta[i]; return { ...w, plan: w.closing + run, change: run }; });
  }, [weeks, data, missing, delayed, draw, firstShort]);

  const baseLow = Math.min(...weeks.map((w) => w.closing));
  const planLow = Math.min(...plan.map((w) => w.plan));
  const baseBelow = weeks.filter((w) => w.closing < 0).length;
  const planBelow = plan.filter((w) => w.plan < 0).length;
  const planShort = plan.findIndex((w) => w.plan < 0);
  const touched = Object.values(missing).some(Boolean) || Object.values(delayed).some(Boolean) || draw > 0;
  const fixable = data.bills.length > 0 || !!line;

  // Chart geometry
  const W = 760, H = 260, padL = 8, padR = 8, padT = 18, padB = 28;
  const all = plan.flatMap((w) => [w.closing, w.plan]).concat(floor, 0, Number(data.forecast.opening_cash));
  const hi = Math.max(...all) * 1.08 || 1, lo = Math.min(...all) * 1.08;
  const x = (i: number) => padL + (i / (plan.length - 1)) * (W - padL - padR);
  const y = (v: number) => padT + (1 - (v - lo) / (hi - lo || 1)) * (H - padT - padB);
  const path = (vals: number[]) => vals.map((v, i) => `${i ? 'L' : 'M'}${x(i).toFixed(1)},${y(v).toFixed(1)}`).join(' ');
  const planPath = path(plan.map((w) => w.plan));
  const basePath = path(plan.map((w) => w.closing));
  const zero = y(0);
  const h = hover !== null ? plan[hover] : null;

  const send = async () => {
    setSending(true);
    try {
      const r: any = await rpc('planning', 'run_agent', { p_agent: 'cashwatch' });
      if (r?.found > 0) toast.success('The plan is waiting for approval', { detail: 'Open Cash shortfall in Brain, Agents, tick what you chose here and approve.' });
      else toast.success('Nothing new to approve', { detail: 'This shortfall was already handled in the last 7 days.' });
    } catch (err: any) { toast.error('It wasn’t sent', { detail: err.message }); }
    setSending(false);
  };

  const verdict = baseBelow === 0
    ? { tone: c.good, head: 'Cash stays above zero for all 13 weeks', line: `Lowest point ${money(baseLow, cur)} in the week of ${short(weeks.find((w) => w.closing === baseLow)!.start)}.` }
    : planBelow === 0
      ? { tone: c.good, head: 'This plan keeps you above zero', line: `Lowest point goes from ${money(baseLow, cur)} to ${money(planLow, cur)}.` }
      : { tone: c.danger, head: `Cash goes below zero in the week of ${short(plan[planShort].start)}`,
          line: `${planBelow} of the next 13 weeks below zero, bottoming out at ${money(planLow, cur)}${touched ? ` (was ${money(baseLow, cur)})` : ''}.` };

  return (
    <section className={`card ${c.cockpit}`} aria-label="Cash cockpit">
      <header className={c.head}>
        <div>
          <span className={c.kicker}>Cash cockpit · next 13 weeks</span>
          <h2 className={`${c.verdict} ${verdict.tone}`}>{verdict.head}</h2>
          <p className="muted" style={{ margin: 0 }}>{verdict.line}</p>
        </div>
        <div className={c.big}>
          <div><span className="muted small">In the bank now</span><strong>{money(Number(data.forecast.opening_cash), cur)}</strong></div>
          <div><span className="muted small">Lowest point</span><strong className={planLow < 0 ? c.neg : ''}>{money(planLow, cur)}</strong>
            {touched && planLow !== baseLow && <em className={planLow > baseLow ? c.up : c.down}>{planLow > baseLow ? '+' : ''}{money(planLow - baseLow, cur)}</em>}</div>
        </div>
      </header>

      <div className={c.chartWrap} onMouseLeave={() => setHover(null)}>
        <svg viewBox={`0 0 ${W} ${H}`} className={c.chart} role="img"
          aria-label={`Forecast cash each week. Lowest ${money(planLow, cur)}. ${planBelow} weeks below zero.`}>
          <defs>
            <linearGradient id="ccFill" x1="0" x2="0" y1="0" y2="1">
              <stop offset="0%" className={c.fillTop} />
              <stop offset="100%" className={c.fillBottom} />
            </linearGradient>
            <clipPath id="ccBelow"><rect x="0" y={zero} width={W} height={Math.max(0, H - zero)} /></clipPath>
          </defs>
          {plan.map((w, i) => (Number(w.payroll) < 0
            ? <g key={`p${i}`}><rect x={x(i) - 9} y={padT} width={18} height={H - padT - padB} className={c.payBand} /><text x={x(i)} y={padT - 5} className={c.payLabel}>payroll</text></g>
            : null))}
          <path d={`${planPath} L${x(plan.length - 1)},${zero} L${x(0)},${zero} Z`} className={c.area} fill="url(#ccFill)" />
          <path d={`${planPath} L${x(plan.length - 1)},${zero} L${x(0)},${zero} Z`} className={c.areaNeg} clipPath="url(#ccBelow)" />
          <line x1={padL} x2={W - padR} y1={zero} y2={zero} className={c.zero} />
          {floor > 0 && <><line x1={padL} x2={W - padR} y1={y(floor)} y2={y(floor)} className={c.floor} /><text x={W - padR} y={y(floor) - 5} className={c.floorLabel}>minimum {money(floor, cur)}</text></>}
          {touched && <path d={basePath} className={c.ghost} />}
          <path d={planPath} className={c.line} />
          {plan.map((w, i) => (
            <g key={w.start}>
              <rect x={x(i) - (W / plan.length) / 2} y={0} width={W / plan.length} height={H} fill="transparent"
                onMouseEnter={() => setHover(i)} onFocus={() => setHover(i)} tabIndex={0} aria-label={`Week of ${short(w.start)}: ${money(w.plan, cur)}`} />
              <circle cx={x(i)} cy={y(w.plan)} r={hover === i ? 6 : 3.5} className={w.plan < 0 ? c.dotNeg : c.dot} />
              {i % 2 === 0 && <text x={x(i)} y={H - 8} className={c.axis}>{short(w.start)}</text>}
            </g>
          ))}
          {hover !== null && <line x1={x(hover)} x2={x(hover)} y1={padT} y2={H - padB} className={c.cursor} />}
        </svg>
        {h && (
          <div className={c.tip} style={{ left: `${(x(hover!) / W) * 100}%` }}>
            <strong>Week of {short(h.start)}</strong>
            <span>Closes at <b className={h.plan < 0 ? c.neg : ''}>{money(h.plan, cur)}</b></span>
            {Number(h.receipts) > 0 && <span className="muted small">In: customers {money(Number(h.receipts), cur)}</span>}
            {Number(h.recurring) > 0 && <span className="muted small">In: recurring {money(Number(h.recurring), cur)}</span>}
            {Number(h.payroll) < 0 && <span className="muted small">Out: payroll {money(-Number(h.payroll), cur)}</span>}
            {Number(h.payables) < 0 && <span className="muted small">Out: bills {money(-Number(h.payables), cur)}</span>}
            {Number(h.leases) < 0 && <span className="muted small">Out: leases {money(-Number(h.leases), cur)}</span>}
            {h.change !== 0 && <span className={h.change > 0 ? c.up : c.down}>Your plan: {h.change > 0 ? '+' : ''}{money(h.change, cur)}</span>}
          </div>
        )}
      </div>

      {(data.receipts.length > 0 || fixable) && (
        <div className={c.levers}>
          {data.receipts.length > 0 && (
            <div className={c.group}>
              <h4>The forecast is counting on <span className="muted small">overdue, assumed paid this week</span></h4>
              {data.receipts.slice(0, 5).map((r) => (
                <label key={r.customer_id} className={`${c.lever} ${missing[r.customer_id] ? c.off : ''}`}>
                  <input type="checkbox" checked={!missing[r.customer_id]} onChange={(e) => setMissing({ ...missing, [r.customer_id]: !e.target.checked })} />
                  <span className={c.what}><strong>{r.customer} pays</strong><span className="muted small">{r.invoices} · {r.days_late} days late</span></span>
                  <span className={c.amt}>{money(Number(r.amount), cur)}</span>
                </label>
              ))}
              <p className={c.hint}>Untick one to see your cash if it doesn’t arrive.</p>
            </div>
          )}
          {fixable && (
            <div className={c.group}>
              <h4>Ways to fix it <span className="muted small">try them, nothing changes yet</span></h4>
              {data.bills.slice(0, 5).map((b) => (
                <label key={b.bill_id} className={`${c.lever} ${delayed[b.bill_id] ? c.on : ''}`}>
                  <input type="checkbox" checked={!!delayed[b.bill_id]} disabled={firstShort < 0} onChange={(e) => setDelayed({ ...delayed, [b.bill_id]: e.target.checked })} />
                  <span className={c.what}><strong>Pay {b.bill_number} later</strong><span className="muted small">{b.vendor} · due {short(b.due_date)}{firstShort >= 0 && firstShort + 1 < weeks.length ? ` → pay ${short(weeks[firstShort + 1].start)}` : ''} · no discount lost</span></span>
                  <span className={c.amt}>{money(Number(b.amount), cur)}</span>
                </label>
              ))}
              {line && (
                <div className={`${c.lever} ${draw > 0 ? c.on : ''}`}>
                  <span className={c.what} style={{ gridColumn: '1 / span 2' }}>
                    <strong>Draw on {line.lender}</strong>
                    <span className="muted small">{line.kind === 'overdraft' ? 'Overdraft' : 'Credit line'} with {money(Number(line.room), cur)} free · {line.rate_type === 'floating' ? `SOFR + ${line.rate}%` : `${line.rate}%`}</span>
                    <input type="range" min={0} max={Number(line.room)} step={500} value={draw} onChange={(e) => setDraw(Number(e.target.value))} aria-label={`Amount to draw on ${line.lender}`} className={c.slider} />
                  </span>
                  <span className={c.amt}>{money(draw, cur)}</span>
                </div>
              )}
            </div>
          )}
        </div>
      )}

      <footer className={c.foot}>
        <span className="muted small">From your books, open invoices and bills, payroll, leases, recurring invoices and forecast adjustments. Interest on any draw isn’t included.</span>
        <div className={c.buttons}>
          {touched && <button type="button" className="button small secondary" onClick={() => { setMissing({}); setDelayed({}); setDraw(0); }}>Reset</button>}
          <Link href="/dashboard/finance/treasury" className="button small secondary">Full forecast</Link>
          {baseBelow > 0 && canEdit && <button type="button" className="button small" disabled={sending} onClick={send}>{sending ? 'Sending…' : 'Send plan for approval'}</button>}
        </div>
      </footer>
    </section>
  );
}

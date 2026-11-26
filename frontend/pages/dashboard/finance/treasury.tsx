import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import Link from 'next/link';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card, FinancePage, Meter, Signed, Stat, Tabs } from '@/components/FinanceKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import {
  Exposure, Facility, KIND_LABEL, MAJORS, Market, Overview, Week,
  compact, daysBetween, effectiveRate, exposures, forecast, isLine, money, shortDay
} from '@/lib/treasury';
import s from '@/styles/finance.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Treasury() {
  return <AppShell><TreasuryApp /></AppShell>;
}

type View = 'overview' | 'forecast' | 'debt' | 'fx';

function TreasuryApp() {
  const [view, setView] = useState<View>('overview');
  const [data, setData] = useState<Overview | null>(null);
  const [market, setMarket] = useState<Market | null>(null);
  const [error, setError] = useState('');
  const [collectOverdue, setCollectOverdue] = useState(true);

  const load = useCallback(async () => {
    try {
      const overview = await rpc<Overview>('treasury', 'overview');
      setData(overview);
      setError('');
      fetch(`/api/finance/market?base=${overview.base}`).then((r) => r.json()).then(setMarket).catch(() => setMarket(null));
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const sofr = market?.sofr?.rate ?? null;
  const weeks = useMemo(() => (data ? forecast(data, sofr, collectOverdue) : []), [data, sofr, collectOverdue]);
  const fx = useMemo(() => (data ? exposures(data, market?.fx?.rates ?? null) : []), [data, market]);

  if (error) {
    return (
      <FinancePage title="Treasury" line="Cash, the next 13 weeks, borrowing and currency risk, from your own books.">
        <ErrorNotice title="Treasury didn’t load" message={error} onRetry={load} />
      </FinancePage>
    );
  }
  if (!data) {
    return (
      <FinancePage title="Treasury" line="Cash, the next 13 weeks, borrowing and currency risk, from your own books.">
        <SkeletonStats count={4} />
        <SkeletonTable rows={6} columns={5} />
      </FinancePage>
    );
  }

  const base = data.base;
  const cash = data.cash.reduce((sum, c) => sum + Number(c.balance), 0);
  const undrawn = data.facilities.filter(isLine).reduce((sum, f) => sum + Math.max(0, Number(f.limit_amount || 0) - Number(f.drawn)), 0);
  const debt = data.facilities.reduce((sum, f) => sum + Number(f.drawn), 0);
  const priced = data.facilities.filter((f) => Number.isFinite(effectiveRate(f, sofr)) && Number(f.drawn) > 0);
  const avgRate = priced.length ? priced.reduce((sum, f) => sum + effectiveRate(f, sofr) * Number(f.drawn), 0) / priced.reduce((sum, f) => sum + Number(f.drawn), 0) : null;
  const low = weeks.reduce((min, w) => (w.closing < min.closing ? w : min), weeks[0]);

  const live = (
    <>
      Live from your books: {data.cash.length} cash {data.cash.length === 1 ? 'account' : 'accounts'}, {data.items.filter((i) => i.direction === 'in').length} open invoices, {data.items.filter((i) => i.direction === 'out').length} open bills.
      {market?.fx && <> Rates: ECB {shortDay(market.fx.date)}{market.sofr && <>, SOFR {shortDay(market.sofr.date)}</>}.</>}
      {market?.errors?.length ? <> {market.errors.join(' and ')} not available right now.</> : null}
    </>
  );

  return (
    <FinancePage title="Treasury" line="Cash, the next 13 weeks, borrowing and currency risk, from your own books." live={live}>
      <p className="sr-only" role="status" aria-live="polite">{data.cash.length} cash {data.cash.length === 1 ? 'account' : 'accounts'}, {data.facilities.length} {data.facilities.length === 1 ? 'loan' : 'loans'}, cash in the bank {money(cash, base)}</p>
      <div className="stats">
        <Stat label="Cash in the bank" value={money(cash, base)} note={`Ledger balance, ${data.cash.length} ${data.cash.length === 1 ? 'account' : 'accounts'}`} />
        <Stat label="Available liquidity" value={money(cash + undrawn, base)} note={undrawn ? `Includes ${money(undrawn, base)} undrawn on credit lines` : 'Cash only. No credit lines set up'} />
        <Stat
          label="13-week low point"
          value={low ? money(low.closing, base) : '-'}
          valueTone={low && low.closing < data.min_cash ? -1 : undefined}
          note={low ? (low.closing < data.min_cash ? `Below your ${money(data.min_cash, base)} minimum, week of ${shortDay(low.start)}` : `Week of ${shortDay(low.start)}${data.min_cash ? `, above your ${money(data.min_cash, base)} minimum` : ''}`) : undefined}
        />
        <Stat label="Borrowing" value={money(debt, base)} note={avgRate !== null ? `${avgRate.toFixed(2)}% average cost today` : data.facilities.length ? 'Waiting for today’s SOFR' : 'No loans recorded'} />
      </div>

      <Tabs<View> value={view} onChange={setView} options={[
        { id: 'overview', label: 'Overview' },
        { id: 'forecast', label: '13-week forecast' },
        { id: 'debt', label: 'Debt' },
        { id: 'fx', label: 'FX and rates' }
      ]} />

      {view === 'overview' && <OverviewView data={data} weeks={weeks} fx={fx} sofr={sofr} onOpen={setView} />}
      {view === 'forecast' && <ForecastView data={data} weeks={weeks} collectOverdue={collectOverdue} setCollectOverdue={setCollectOverdue} reload={load} />}
      {view === 'debt' && <DebtView data={data} sofr={sofr} reload={load} />}
      {view === 'fx' && <FxView data={data} market={market} fx={fx} reload={load} />}
    </FinancePage>
  );
}

// =====================================================================================
// Overview
// =====================================================================================
function OverviewView({ data, weeks, fx, sofr, onOpen }: { data: Overview; weeks: Week[]; fx: Exposure[]; sofr: number | null; onOpen: (v: View) => void }) {
  const base = data.base;
  const today = data.as_of;
  const overdueIn = data.items.filter((i) => i.direction === 'in' && i.due_date < today);
  const overdueOut = data.items.filter((i) => i.direction === 'out' && i.due_date < today);
  const lowWeeks = weeks.filter((w) => w.closing < data.min_cash);
  const maturing = data.facilities.filter((f) => f.maturity && daysBetween(today, f.maturity) <= 365 && Number(f.drawn) > 0);
  const unhedged = fx.filter((e) => e.baseValue !== null && Math.abs(e.unhedged * (e.spot || 0)) > 0 && Math.abs(e.coverPct) < 50);
  const next30 = data.items.filter((i) => i.expected_date >= today && daysBetween(today, i.expected_date) <= 30);
  const totalCash = data.cash.reduce((sum, c) => sum + Number(c.balance), 0);

  const alerts: { level: 'critical' | 'high' | 'medium'; title: string; line: string; view?: View }[] = [];
  if (lowWeeks.length) alerts.push({ level: 'critical', title: `Cash falls below your minimum in ${lowWeeks.length} of the next 13 weeks`, line: `First in the week of ${shortDay(lowWeeks[0].start)}, at ${money(lowWeeks[0].closing, base)}. Chase invoices, move bills or draw on a credit line.`, view: 'forecast' });
  if (overdueIn.length) alerts.push({ level: 'high', title: `${money(overdueIn.reduce((s2, i) => s2 + Number(i.base_open), 0), base)} of invoices are overdue`, line: `${overdueIn.length} ${overdueIn.length === 1 ? 'invoice' : 'invoices'}, oldest from ${overdueIn[0].party}, due ${shortDay(overdueIn[0].due_date)}.` });
  if (overdueOut.length) alerts.push({ level: 'high', title: `${overdueOut.length} ${overdueOut.length === 1 ? 'bill is' : 'bills are'} past due`, line: `${money(overdueOut.reduce((s2, i) => s2 + Number(i.base_open), 0), base)} owed. The forecast pays them this week.` });
  maturing.forEach((f) => alerts.push({ level: daysBetween(today, f.maturity!) <= 120 ? 'high' : 'medium', title: `${f.lender} ${KIND_LABEL[f.kind].toLowerCase()} is due ${shortDay(f.maturity!)}`, line: `${money(Number(f.drawn), base)} to repay or refinance in ${daysBetween(today, f.maturity!)} days.`, view: 'debt' }));
  unhedged.forEach((e) => alerts.push({ level: 'medium', title: `${e.currency} exposure is ${Math.round(e.coverPct)}% hedged`, line: `${money(e.unhedged, e.currency)} open, worth about ${money((e.unhedged) * (e.spot || 0), base)} today.`, view: 'fx' }));
  if (data.facilities.some((f) => f.rate_type === 'floating') && sofr === null) alerts.push({ level: 'medium', title: 'Today’s SOFR isn’t available', line: 'Interest on floating-rate loans is left out of the forecast until it loads.' });

  return (
    <>
      <div className={s.grid2}>
        <Card title="Cash accounts" aside={<Link href="/dashboard/accounting/banking">Banking</Link>}>
          {data.cash.length === 0
            ? <EmptyState compact icon="bank" title="No bank account yet" line="Mark an account as cash or bank in your chart of accounts." action={{ label: 'Chart of accounts', href: '/dashboard/accounting/accounts' }} />
            : (
              <div className={s.rows}>
                {data.cash.map((c) => (
                  <Meter key={c.id}
                    label={<>{c.code} {c.name} <span className="muted small">{c.last_statement ? `statement to ${shortDay(c.last_statement)}` : 'no statement imported'}</span></>}
                    value={money(Number(c.balance), base)}
                    pct={totalCash > 0 ? (Number(c.balance) / totalCash) * 100 : 0}
                    level={Number(c.balance) < 0 ? 'danger' : undefined} />
                ))}
              </div>
            )}
        </Card>

        <Card title="Needs attention" aside={alerts.length ? `${alerts.length}` : undefined}>
          {alerts.length === 0
            ? <EmptyState compact tone="done" icon="check" title="Nothing needs attention" line="Cash stays above your minimum and nothing is overdue." />
            : (
              <div className="stack" style={{ gap: 8 }}>
                {alerts.slice(0, 6).map((a) => (
                  <div key={a.title} className={`${s.alert} ${a.level === 'critical' ? s.critical : a.level === 'medium' ? s.medium : ''}`} style={{ padding: '10px 12px' }}>
                    <div><strong>{a.title}</strong><p className="muted small">{a.line}</p></div>
                    {a.view && <button className="small" onClick={() => onOpen(a.view!)}>Open</button>}
                  </div>
                ))}
              </div>
            )}
        </Card>
      </div>

      <Card title="Next 30 days" aside="Expected dates, using how late each customer usually pays">
        {next30.length === 0
          ? <p className="muted">No invoices or bills are due in the next 30 days.</p>
          : (
            <div className="table-wrap">
              <table className={s.collapse}>
                <thead><tr><th>Expected</th><th className={s.lo}>Document</th><th>Who</th><th className="num">Amount</th><th className={s.lo}>Note</th></tr></thead>
                <tbody>
                  {next30.map((i) => (
                    <tr key={i.id}>
                      <td>{shortDay(i.expected_date)}</td>
                      <td className={s.lo}><strong>{i.number}</strong></td>
                      <td>{i.party}</td>
                      <td className="num"><Signed value={i.direction === 'in' ? 1 : -1}>{i.direction === 'in' ? '+' : '-'}{money(Number(i.base_open), base, 2)}</Signed></td>
                      <td className={`muted small ${s.lo}`}>{i.days_late > 0 ? `Due ${shortDay(i.due_date)}, usually ${i.days_late} days late` : i.currency !== base ? `${money(Number(i.open_amount), i.currency, 2)}` : ''}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
      </Card>
    </>
  );
}

// =====================================================================================
// 13-week forecast
// =====================================================================================
function ForecastView({ data, weeks, collectOverdue, setCollectOverdue, reload }: {
  data: Overview; weeks: Week[]; collectOverdue: boolean; setCollectOverdue: (v: boolean) => void; reload: () => void;
}) {
  const base = data.base;
  const account = useAccount();
  const [chosen, setChosen] = useState<number | null>(null);
  const [editing, setEditing] = useState(false);
  const week = chosen === null ? null : weeks[chosen];
  const hasOverdue = data.items.some((i) => i.direction === 'in' && i.expected_date < weeks[0]?.start);

  return (
    <>
      <div className={s.toolbar}>
        <label className={s.toggle} title={hasOverdue ? undefined : 'No overdue invoices right now'}>
          <input type="checkbox" checked={collectOverdue} disabled={!hasOverdue} onChange={(e) => setCollectOverdue(e.target.checked)} />
          Count overdue invoices as paid this week
        </label>
        <span className="muted small">
          Minimum cash {money(data.min_cash, base)}{' '}
          {account?.canEdit !== false && <button className="small" onClick={() => setEditing(true)}>Change</button>}
        </span>
      </div>

      <Card title="Cash balance, week by week" aside={data.customers_with_history ? `Learned from ${data.customers_with_history} customers’ payment history` : 'Uses due dates'}>
        <ForecastChart weeks={weeks} floor={data.min_cash} base={base} chosen={chosen} onChoose={setChosen} />
        <div className={s.legend}>
          <span><i style={{ background: 'var(--good)' }} /> Money in</span>
          <span><i style={{ background: 'var(--danger)' }} /> Money out</span>
          <span><i /> Closing cash</span>
          <span>Dashed line is your minimum. Click a week for detail.</span>
        </div>
      </Card>

      {week && (
        <Card title={`Week of ${shortDay(week.start)}`} aside={<button className="small" onClick={() => setChosen(null)}>Close</button>}>
          {week.flows.length === 0
            ? <p className="muted">Nothing is expected in or out this week.</p>
            : (
              <ul className={s.flowList}>
                {week.flows.map((f, i) => (
                  <li key={i}>
                    <span>{f.label} · {f.party}{f.overdue && <span className="badge overdue" style={{ marginLeft: 8 }}>overdue</span>}</span>
                    <Signed value={f.amount}>{f.amount > 0 ? '+' : '-'}{money(Math.abs(f.amount), base, 2)}</Signed>
                  </li>
                ))}
              </ul>
            )}
        </Card>
      )}

      <div className="card table-wrap">
        <table className={s.collapse}>
          <thead><tr><th>Week of</th><th className={`num ${s.lo}`}>Opening</th><th className="num">Money in</th><th className="num">Money out</th><th className={`num ${s.lo}`}>Net</th><th className="num">Closing</th></tr></thead>
          <tbody>
            {weeks.map((w, i) => (
              <tr key={w.start} className={`${s.clickRow} ${w.closing < data.min_cash ? s.lowRow : ''} ${chosen === i ? s.selectedRow : ''}`} onClick={() => setChosen(i)} tabIndex={0} onKeyDown={(e) => e.key === 'Enter' && setChosen(i)}>
                <td>{shortDay(w.start)}{i === 0 && <span className="muted small"> this week</span>}</td>
                <td className={`num ${s.lo}`}>{money(w.opening, base)}</td>
                <td className="num">{w.receipts ? money(w.receipts, base) : '-'}</td>
                <td className="num">{w.payments ? money(w.payments, base) : '-'}</td>
                <td className={`num ${s.lo}`}><Signed value={w.net}>{w.net ? `${w.net > 0 ? '+' : '-'}${money(Math.abs(w.net), base)}` : '-'}</Signed></td>
                <td className="num"><strong>{money(w.closing, base)}</strong>{w.closing < data.min_cash && <div className="small">Below minimum</div>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className={s.source}>Opening cash is the ledger balance of your cash accounts today. Money in is open invoices on the date each customer is expected to pay. Money out is open bills by due date, loan interest at month end and loans that mature. New sales and regular costs such as payroll aren’t included until they’re invoiced or billed.</p>

      {editing && <MinCashForm data={data} onClose={() => setEditing(false)} onSaved={() => { setEditing(false); reload(); }} />}
    </>
  );
}

function ForecastChart({ weeks, floor, base, chosen, onChoose }: { weeks: Week[]; floor: number; base: string; chosen: number | null; onChoose: (i: number) => void }) {
  const W = 760, H = 280, pad = { l: 64, r: 16, t: 16, b: 34 };
  const values = weeks.flatMap((w) => [w.closing, w.receipts, -w.payments, w.opening]).concat(floor, 0);
  let max = Math.max(...values), min = Math.min(...values);
  const span = max - min || 1;
  max += span * 0.08; min -= span * 0.04;
  const slot = (W - pad.l - pad.r) / weeks.length;
  const cx = (i: number) => pad.l + slot * i + slot / 2;
  const y = (v: number) => pad.t + (1 - (v - min) / (max - min)) * (H - pad.t - pad.b);
  const ticks = Array.from({ length: 5 }, (_, i) => min + ((max - min) * i) / 4);
  const line = weeks.map((w, i) => `${i ? 'L' : 'M'}${cx(i)},${y(w.closing)}`).join(' ');
  const bw = Math.min(14, slot * 0.28);

  return (
    <svg className={s.forecast} viewBox={`0 0 ${W} ${H}`} role="img" aria-label={`Closing cash for each of the next ${weeks.length} weeks: from ${money(weeks[0]?.closing ?? 0, base)} to ${money(weeks[weeks.length - 1]?.closing ?? 0, base)}, lowest ${money(Math.min(...weeks.map((w) => w.closing)), base)}${weeks.some((w) => w.closing < floor) ? ', below your minimum' : ''}`}>
      {ticks.map((t) => (
        <g key={t}>
          <line className={s.grid} x1={pad.l} x2={W - pad.r} y1={y(t)} y2={y(t)} />
          <text x={pad.l - 8} y={y(t) + 4} textAnchor="end">{compact(t, base)}</text>
        </g>
      ))}
      {weeks.map((w, i) => (
        <g key={w.start} onClick={() => onChoose(i)} style={{ cursor: 'pointer' }}>
          <rect x={cx(i) - slot / 2} y={pad.t} width={slot} height={H - pad.t - pad.b} fill={chosen === i ? 'var(--accent-soft)' : 'transparent'} />
          {w.receipts > 0 && <rect className={s.inBar} x={cx(i) - bw - 1} y={y(w.receipts)} width={bw} height={Math.max(1, y(0) - y(w.receipts))} rx={2} />}
          {w.payments > 0 && <rect className={s.outBar} x={cx(i) + 1} y={y(0)} width={bw} height={Math.max(1, y(-w.payments) - y(0))} rx={2} />}
          <text x={cx(i)} y={H - 12} textAnchor="middle">{shortDay(w.start)}</text>
          <title>{`Week of ${shortDay(w.start)}: in ${money(w.receipts, base)}, out ${money(w.payments, base)}, closing ${money(w.closing, base)}`}</title>
        </g>
      ))}
      {floor > 0 && (
        <g>
          <line className={s.floor} x1={pad.l} x2={W - pad.r} y1={y(floor)} y2={y(floor)} />
          <text className={s.floorLabel} x={W - pad.r - 4} y={y(floor) - 6} textAnchor="end">Minimum {compact(floor, base)}</text>
        </g>
      )}
      <path className={s.bal} d={line} />
      {weeks.map((w, i) => <circle key={w.start} className={`${s.balDot} ${w.closing < floor ? s.low : ''}`} cx={cx(i)} cy={y(w.closing)} r={4} />)}
    </svg>
  );
}

function MinCashForm({ data, onClose, onSaved }: { data: Overview; onClose: () => void; onSaved: () => void }) {
  const [amount, setAmount] = useState(String(data.min_cash || ''));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('treasury', 'set_min_cash', { p_amount: Number(amount || 0) });
        toast.success('Minimum cash saved', { detail: `Weeks below ${money(Number(amount || 0), data.base)} are flagged.` });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Minimum cash" onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">The least cash you want in the bank at any time. Weeks that fall below it are flagged in red.</p>
        <div className="form-grid">
          <label>Amount ({data.base})<input type="number" min="0" step="100" required autoFocus value={amount} onChange={(e) => setAmount(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// =====================================================================================
// Debt
// =====================================================================================
function DebtView({ data, sofr, reload }: { data: Overview; sofr: number | null; reload: () => void }) {
  const base = data.base;
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [editing, setEditing] = useState<Facility | 'new' | null>(null);
  const { busy, run } = useSubmit();
  const total = data.facilities.reduce((sum, f) => sum + Number(f.drawn), 0);
  const floating = data.facilities.filter((f) => f.rate_type === 'floating').reduce((sum, f) => sum + Number(f.drawn), 0);
  const interest = data.facilities.reduce((sum, f) => {
    const r = effectiveRate(f, sofr);
    return Number.isFinite(r) ? sum + (Number(f.drawn) * r) / 100 : sum;
  }, 0);

  const remove = async (f: Facility) => {
    if (!(await confirmDialog(`Delete the ${f.lender} ${KIND_LABEL[f.kind].toLowerCase()}?`))) return;
    run(async () => {
      try {
        await rpc('treasury', 'delete_facility', { p_id: f.id });
        toast.success('Loan deleted');
        reload();
      } catch (err: any) { toast.error('It wasn’t deleted', { detail: err.message }); }
    });
  };

  return (
    <>
      <div className={s.toolbar}>
        <span className="muted small">{sofr !== null ? `SOFR today ${sofr.toFixed(2)}%. Floating rates update with it.` : 'Waiting for today’s SOFR.'}</span>
        {canEdit && <button className="primary" onClick={() => setEditing('new')}><Icon name="plus" size={16} /> Add loan or credit line</button>}
      </div>

      {data.facilities.length === 0
        ? <div className="card"><EmptyState icon="bank" title="No loans or credit lines yet" line="Add what the company borrows to see the cost, what’s still available and when each one is due." action={canEdit ? { label: 'Add loan or credit line', onClick: () => setEditing('new') } : undefined} /></div>
        : (
          <>
            <div className="card table-wrap">
              <table className={s.collapse}>
                <thead><tr><th>Lender</th><th className={s.lo}>Type</th><th className="num">Drawn</th><th className={`num ${s.lo}`}>Limit</th><th className={s.lo}>Rate</th><th className="num">Rate today</th><th className="num">Interest a year</th><th>Due</th>{canEdit && <th />}</tr></thead>
                <tbody>
                  {data.facilities.map((f) => {
                    const r = effectiveRate(f, sofr);
                    return (
                      <tr key={f.id}>
                        <td><strong>{f.lender}</strong>{f.notes && <div className="muted small">{f.notes}</div>}</td>
                        <td className={s.lo}>{KIND_LABEL[f.kind]}</td>
                        <td className="num">{money(Number(f.drawn), base)}</td>
                        <td className={`num ${s.lo}`}>{f.limit_amount ? money(Number(f.limit_amount), base) : '-'}</td>
                        <td className={s.lo}>{f.rate_type === 'fixed' ? `Fixed ${Number(f.rate).toFixed(2)}%` : `SOFR + ${Number(f.rate).toFixed(2)}%`}</td>
                        <td className="num">{Number.isFinite(r) ? `${r.toFixed(2)}%` : '-'}</td>
                        <td className="num">{Number.isFinite(r) ? money((Number(f.drawn) * r) / 100, base) : '-'}</td>
                        <td>{f.maturity ? <>{shortDay(f.maturity)} <span className="muted small">{new Date(f.maturity).getUTCFullYear()}</span></> : '-'}</td>
                        {canEdit && <td><div className={s.rowActions}><button className="small" disabled={busy} onClick={() => setEditing(f)}>Edit</button><button className="small" disabled={busy} onClick={() => remove(f)}>Delete</button></div></td>}
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>

            <div className={s.grid2}>
              <Card title="Credit lines" aside="Drawn against the limit">
                <div className={s.rows}>
                  {data.facilities.filter((f) => f.limit_amount).map((f) => {
                    const used = (Number(f.drawn) / Number(f.limit_amount)) * 100;
                    return <Meter key={f.id} label={`${f.lender} · ${KIND_LABEL[f.kind]}`} value={`${money(Number(f.limit_amount) - Number(f.drawn), base)} free`} pct={used} level={used > 90 ? 'danger' : used > 75 ? 'warn' : 'good'} />;
                  })}
                  {!data.facilities.some((f) => f.limit_amount) && <p className="muted">No credit lines with a limit.</p>}
                </div>
              </Card>
              <Card title="If rates move" aside="Floating-rate borrowing only">
                <dl className={s.kv}>
                  <div><dt>Interest a year today</dt><dd>{money(interest, base)}</dd></div>
                  <div><dt>Floating-rate debt</dt><dd>{money(floating, base)} · {total ? Math.round((floating / total) * 100) : 0}%</dd></div>
                  {[-1, 0.5, 1, 2].map((shift) => (
                    <div key={shift}><dt>Rates {shift > 0 ? '+' : ''}{shift}%</dt><dd><Signed value={-shift}>{shift > 0 ? '+' : '-'}{money(Math.abs((floating * shift) / 100), base)} a year</Signed></dd></div>
                  ))}
                </dl>
              </Card>
            </div>
          </>
        )}

      {editing && <FacilityForm base={base} facility={editing === 'new' ? null : editing} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); reload(); }} />}
    </>
  );
}

function FacilityForm({ base, facility, onClose, onSaved }: { base: string; facility: Facility | null; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    lender: facility?.lender || '', kind: facility?.kind || 'term_loan',
    limit_amount: facility?.limit_amount ? String(facility.limit_amount) : '', drawn: facility ? String(facility.drawn) : '',
    rate_type: facility?.rate_type || 'fixed', rate: facility ? String(facility.rate) : '', maturity: facility?.maturity || '', notes: facility?.notes || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: keyof typeof form, value: string) => setForm((now) => ({ ...now, [key]: value }));
  const line = form.kind === 'revolver' || form.kind === 'overdraft';

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('treasury', 'save_facility', { p_id: facility?.id ?? null, p_data: { ...form, limit_amount: line ? form.limit_amount : '' } });
        toast.success(facility ? 'Loan saved' : 'Loan added', { detail: 'The forecast now includes its interest and repayment.' });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={facility ? 'Edit loan or credit line' : 'Add loan or credit line'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Lender<input required autoFocus maxLength={120} value={form.lender} onChange={(e) => set('lender', e.target.value)} placeholder="e.g. First Harbor Bank" /></label>
          <label>Type
            <select value={form.kind} onChange={(e) => set('kind', e.target.value)}>
              {Object.entries(KIND_LABEL).map(([id, label]) => <option key={id} value={id}>{label}</option>)}
            </select>
          </label>
          <label>Amount drawn ({base})<input type="number" min="0" step="0.01" required value={form.drawn} onChange={(e) => set('drawn', e.target.value)} /></label>
          {line && <label>Limit ({base})<input type="number" min="0.01" step="0.01" required value={form.limit_amount} onChange={(e) => set('limit_amount', e.target.value)} /></label>}
          <label>Rate
            <select value={form.rate_type} onChange={(e) => set('rate_type', e.target.value)}>
              <option value="fixed">Fixed</option>
              <option value="floating">Floating, over SOFR</option>
            </select>
          </label>
          <label>{form.rate_type === 'fixed' ? 'Annual rate (%)' : 'Margin over SOFR (%)'}<input type="number" step="0.01" min="-5" max="50" required value={form.rate} onChange={(e) => set('rate', e.target.value)} /></label>
          <label>Due date<input type="date" value={form.maturity} onChange={(e) => set('maturity', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={2} maxLength={500} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>{facility ? 'Save' : 'Add'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// =====================================================================================
// FX and rates
// =====================================================================================
function FxView({ data, market, fx, reload }: { data: Overview; market: Market | null; fx: Exposure[]; reload: () => void }) {
  const base = data.base;
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [adding, setAdding] = useState(false);
  const { busy, run } = useSubmit();
  const rates = market?.fx;
  const board = MAJORS.filter((c) => c !== base && rates?.rates[c]);

  const remove = async (id: string) => {
    if (!(await confirmDialog('Delete this hedge?'))) return;
    run(async () => {
      try {
        await rpc('treasury', 'delete_hedge', { p_id: id });
        toast.success('Hedge deleted');
        reload();
      } catch (err: any) { toast.error('It wasn’t deleted', { detail: err.message }); }
    });
  };

  return (
    <>
      <Card title="Currency exposure" aside={canEdit ? <button className="small" onClick={() => setAdding(true)}><Icon name="plus" size={14} /> Add hedge</button> : undefined}>
        {fx.length === 0
          ? <p className="muted" style={{ margin: 0 }}>All open invoices and bills are in {base}, so there’s no currency risk to hedge right now. Invoices or bills in another currency show here, with how much is covered.</p>
          : (
            <div className="table-wrap">
              <table className={s.collapse}>
                <thead><tr><th>Currency</th><th className={`num ${s.lo}`}>Owed to you</th><th className={`num ${s.lo}`}>You owe</th><th className="num">Net</th><th className={`num ${s.lo}`}>Hedged</th><th className="num">Unhedged in {base}</th><th className="num">Hedge value</th><th>Cover</th></tr></thead>
                <tbody>
                  {fx.map((e) => (
                    <tr key={e.currency}>
                      <td><strong>{e.currency}</strong>{e.spot && <div className="muted small">{e.spot.toFixed(4)} {base}</div>}</td>
                      <td className={`num ${s.lo}`}>{money(e.receivable, e.currency)}</td>
                      <td className={`num ${s.lo}`}>{money(e.payable, e.currency)}</td>
                      <td className="num">{money(e.net, e.currency)}</td>
                      <td className={`num ${s.lo}`}>{money(e.hedged, e.currency)}</td>
                      <td className="num">{e.spot ? money(e.unhedged * e.spot, base) : '-'}</td>
                      <td className="num">{e.hedgeValue !== null ? <Signed value={e.hedgeValue}>{money(e.hedgeValue, base)}</Signed> : '-'}</td>
                      <td style={{ minWidth: 120 }}><Meter label="" value={`${Math.round(e.coverPct)}%`} pct={e.coverPct} level={e.coverPct > 110 ? 'warn' : e.coverPct >= 50 ? 'good' : 'warn'} /></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        {data.hedges.length > 0 && (
          <div className="table-wrap" style={{ marginTop: 16 }}>
            <table className={s.collapse}>
              <thead><tr><th>Hedge</th><th className="num">Amount</th><th className={`num ${s.lo}`}>Contract rate</th><th>Value date</th><th className={s.lo}>Counterparty</th>{canEdit && <th />}</tr></thead>
              <tbody>
                {data.hedges.map((h) => (
                  <tr key={h.id}>
                    <td>Forward, {h.side} {h.currency}</td>
                    <td className="num">{money(Number(h.notional), h.currency)}</td>
                    <td className={`num ${s.lo}`}>{Number(h.contract_rate).toFixed(4)}</td>
                    <td>{shortDay(h.value_date)}</td>
                    <td className={s.lo}>{h.counterparty || '-'}</td>
                    {canEdit && <td><div className={s.rowActions}><button className="small" disabled={busy} onClick={() => remove(h.id)}>Delete</button></div></td>}
                  </tr>
                ))}
              </tbody>
            </table>
            <p className={s.source}>Hedge value is at today’s spot rate, before forward points.</p>
          </div>
        )}
      </Card>

      <div className={s.grid2}>
        <Card title={`Exchange rates against ${base}`} aside={rates ? `ECB, ${shortDay(rates.date)}` : undefined}>
          {!rates
            ? <p className="muted">{market ? `Rates for ${base} aren’t available from the ECB right now.` : 'Loading rates…'}</p>
            : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Currency</th><th className="num">1 {base} =</th><th className="num">In {base}</th><th className="num">30 days</th><th>Trend</th></tr></thead>
                  <tbody>
                    {board.map((c) => (
                      <tr key={c}>
                        <td><strong>{c}</strong></td>
                        <td className="num">{rates.rates[c].toFixed(rates.rates[c] > 50 ? 2 : 4)}</td>
                        <td className="num">{(1 / rates.rates[c]).toFixed(4)}</td>
                        <td className="num"><Signed value={rates.change30[c] || 0}>{(rates.change30[c] || 0) > 0 ? '+' : ''}{(rates.change30[c] || 0).toFixed(2)}%</Signed></td>
                        <td><Spark values={(rates.history[c] || []).map((v) => 1 / v)} /></td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          <p className={s.source}>A rise means the currency got stronger against {base}.</p>
        </Card>

        <Card title="US Treasury yield curve" aside={market?.curve ? `US Treasury, ${shortDay(market.curve.date)}` : undefined}>
          {market?.curve ? <YieldCurve points={market.curve.points} /> : <p className="muted">{market ? 'Treasury yields aren’t available right now.' : 'Loading yields…'}</p>}
          {market?.sofr && <p className={s.source}>SOFR {market.sofr.rate.toFixed(2)}% on {shortDay(market.sofr.date)}, from {market.sofr.source || 'the New York Fed'}.</p>}
        </Card>
      </div>

      {adding && <HedgeForm data={data} market={market} fx={fx} onClose={() => setAdding(false)} onSaved={() => { setAdding(false); reload(); }} />}
    </>
  );
}

function Spark({ values }: { values: number[] }) {
  if (values.length < 2) return null;
  const W = 90, H = 24;
  const max = Math.max(...values), min = Math.min(...values);
  const points = values.map((v, i) => `${(i / (values.length - 1)) * W},${H - 2 - ((v - min) / (max - min || 1)) * (H - 4)}`).join(' ');
  const up = values[values.length - 1] >= values[0];
  return <svg className={s.spark} width={W} height={H} aria-hidden><polyline points={points} stroke={up ? 'var(--good)' : 'var(--danger)'} /></svg>;
}

function YieldCurve({ points }: { points: { tenor: string; yld: number; change: number }[] }) {
  const W = 520, H = 220, pad = { l: 40, r: 12, t: 14, b: 28 };
  const lo = Math.floor(Math.min(...points.map((p) => p.yld)) * 4) / 4 - 0.25;
  const hi = Math.ceil(Math.max(...points.map((p) => p.yld)) * 4) / 4 + 0.1;
  const x = (i: number) => pad.l + (i / (points.length - 1)) * (W - pad.l - pad.r);
  const y = (v: number) => pad.t + (1 - (v - lo) / (hi - lo)) * (H - pad.t - pad.b);
  const line = points.map((p, i) => `${i ? 'L' : 'M'}${x(i)},${y(p.yld)}`).join(' ');
  const ticks = Array.from({ length: 4 }, (_, i) => lo + ((hi - lo) * i) / 3);
  return (
    <>
      <svg className={s.curve} viewBox={`0 0 ${W} ${H}`} role="img" aria-label={`US Treasury yields by maturity: ${points.map((p) => `${p.tenor} ${p.yld.toFixed(2)}%`).join(', ')}`}>
        {ticks.map((t) => <g key={t}><line className={s.grid} x1={pad.l} x2={W - pad.r} y1={y(t)} y2={y(t)} /><text x={pad.l - 6} y={y(t) + 4} textAnchor="end">{t.toFixed(2)}%</text></g>)}
        <path className={s.area} d={`${line} L${x(points.length - 1)},${H - pad.b} L${x(0)},${H - pad.b} Z`} />
        <path className={s.line} d={line} />
        {points.map((p, i) => <g key={p.tenor}><circle className={s.dot} cx={x(i)} cy={y(p.yld)} r={3.5}><title>{`${p.tenor}: ${p.yld.toFixed(2)}%`}</title></circle><text x={x(i)} y={H - 8} textAnchor="middle">{p.tenor}</text></g>)}
      </svg>
      <div className="table-wrap" style={{ marginTop: 8 }}>
        <table>
          <tbody>
            <tr><td>Yield</td>{points.map((p) => <td key={p.tenor} className="num">{p.yld.toFixed(2)}</td>)}</tr>
            <tr><td>Day</td>{points.map((p) => <td key={p.tenor} className="num"><Signed value={p.change}>{p.change > 0 ? '+' : ''}{Math.round(p.change * 100)}</Signed></td>)}</tr>
          </tbody>
        </table>
      </div>
    </>
  );
}

function HedgeForm({ data, market, fx, onClose, onSaved }: { data: Overview; market: Market | null; fx: Exposure[]; onClose: () => void; onSaved: () => void }) {
  const first = fx[0];
  const choices = Array.from(new Set([...fx.map((e) => e.currency), ...MAJORS.filter((c) => c !== data.base)]));
  const spotFor = (c: string) => (market?.fx?.rates[c] ? (1 / market.fx.rates[c]).toFixed(4) : '');
  const [form, setForm] = useState({
    currency: first?.currency || choices[0], side: first && first.net < 0 ? 'buy' : 'sell',
    notional: first ? String(Math.abs(Math.round(first.unhedged))) : '', contract_rate: spotFor(first?.currency || choices[0]),
    value_date: '', counterparty: ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: keyof typeof form, value: string) => setForm((now) => ({ ...now, [key]: value, ...(key === 'currency' ? { contract_rate: spotFor(value) } : {}) }));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('treasury', 'save_hedge', { p_data: form });
        toast.success('Hedge added', { detail: `${form.side === 'sell' ? 'Sell' : 'Buy'} ${money(Number(form.notional), form.currency)} on ${shortDay(form.value_date)}` });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title="Add FX hedge" onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">Record a forward contract you’ve agreed with your bank. Sell covers money customers owe you in that currency; buy covers bills you owe.</p>
        <div className="form-grid">
          <label>Currency
            <select value={form.currency} onChange={(e) => set('currency', e.target.value)}>
              {choices.map((c) => <option key={c} value={c}>{c}</option>)}
            </select>
          </label>
          <label>Direction
            <select value={form.side} onChange={(e) => set('side', e.target.value)}>
              <option value="sell">Sell {form.currency}</option>
              <option value="buy">Buy {form.currency}</option>
            </select>
          </label>
          <label>Amount ({form.currency})<input type="number" min="0.01" step="0.01" required value={form.notional} onChange={(e) => set('notional', e.target.value)} /></label>
          <label>Contract rate ({data.base} per {form.currency})<input type="number" min="0.00000001" step="any" required value={form.contract_rate} onChange={(e) => set('contract_rate', e.target.value)} /></label>
          <label>Value date<input type="date" required min={data.as_of} value={form.value_date} onChange={(e) => set('value_date', e.target.value)} /></label>
          <label>Bank<input maxLength={120} value={form.counterparty} onChange={(e) => set('counterparty', e.target.value)} placeholder="Optional" /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Add hedge</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

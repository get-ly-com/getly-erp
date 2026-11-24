import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card, FinancePage, Meter, Signed, Stat, Tabs } from '@/components/FinanceKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { CLASS_LABEL, PortfolioData, Quote, analyse } from '@/lib/portfolio';
import {
  Alert, Analysis, BOND_DURATION, CASH_DURATION, Exposures, LIMIT_LABEL, LimitCheck, LimitKey, Limits, NEAR, Replay, RiskData, SCENARIOS, Shock, VarRow,
  alerts as findAlerts, applyShock, checkLimits, concentration, correlations, dailyReturns, exposuresOf, histogram, replays, valueAtRisk
} from '@/lib/risk';
import { Market, Overview, compact, money, shortDay } from '@/lib/treasury';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/finance.module.css';
import r from '@/styles/finance-risk.module.css';

export default function Risk() {
  return <AppShell><RiskApp /></AppShell>;
}

type View = 'overview' | 'var' | 'stress' | 'concentration' | 'limits' | 'alerts';

const LINE = 'How much the company could lose, where the risk sits, and the limits you have set, from your real holdings, cash and loans.';
const pct = (v: number, digits = 1, sign = false) => `${sign && v > 0 ? '+' : ''}${v.toFixed(digits)}%`;
const signedMoney = (v: number, base: string) => `${v > 0 ? '+' : v < 0 ? '-' : ''}${money(Math.abs(v), base)}`;
const lower = (label: string) => label.charAt(0).toLowerCase() + label.slice(1);
const day = (d: string) => `${shortDay(d)} ${d.slice(0, 4)}`;

const fetchQuotes = async (symbols: string[]) => {
  if (!symbols.length) return { quotes: {} as Record<string, Quote>, missing: [] as string[] };
  const response = await fetch(`/api/finance/quotes?range=2y&symbols=${symbols.map(encodeURIComponent).join(',')}`);
  if (!response.ok) throw new Error('Prices aren’t available right now');
  return response.json() as Promise<{ quotes: Record<string, Quote>; missing: string[] }>;
};

function RiskApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [view, setView] = useState<View>('overview');
  const [portfolio, setPortfolio] = useState<PortfolioData | null>(null);
  const [overview, setOverview] = useState<Overview | null>(null);
  const [risk, setRisk] = useState<RiskData | null>(null);
  const [quotes, setQuotes] = useState<Record<string, Quote>>({});
  const [missing, setMissing] = useState<string[]>([]);
  const [market, setMarket] = useState<Market | null>(null);
  const [priced, setPriced] = useState(false);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(false);
  const [acking, setAcking] = useState<Alert | null>(null);

  const reloadRisk = useCallback(() => rpc<RiskData>('treasury', 'risk_overview').then(setRisk).catch((err) => toast.error('Limits didn’t reload', { detail: err.message })), []);

  const load = useCallback(async () => {
    try {
      const [p, o, k] = await Promise.all([
        rpc<PortfolioData>('treasury', 'portfolio'),
        rpc<Overview>('treasury', 'overview'),
        rpc<RiskData>('treasury', 'risk_overview')
      ]);
      setPortfolio(p); setOverview(o); setRisk(k); setError('');
      const symbols = Array.from(new Set([...p.positions.filter((x) => Number(x.quantity) > 0).map((x) => x.symbol), p.benchmark]));
      setPriced(false);
      fetchQuotes(symbols)
        .then((res) => { setQuotes(res.quotes); setMissing(res.missing); })
        .catch(() => { setQuotes({}); setMissing(symbols); })
        .finally(() => setPriced(true));
      fetch(`/api/finance/market?base=${o.base}`).then((res) => res.json()).then(setMarket).catch(() => setMarket(null));
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const a = useMemo(() => (portfolio && priced ? analyse(portfolio, quotes, null) : null), [portfolio, quotes, priced]);
  const calc = useMemo(() => {
    if (!a || !overview || !risk || !portfolio) return null;
    const rs = dailyReturns(a).map((x) => x.r);
    const ex = exposuresOf(a, overview, market?.fx?.rates ?? null);
    const v = valueAtRisk(rs, a.total);
    const conc = concentration(a);
    const hasHistory = rs.length >= 60 && a.total > 0;
    const var95 = v.rows.find((x) => x.horizon === 1 && x.confidence === 95)!;
    const monthly = Number(risk.spend.monthly_out);
    const checks = checkLimits(risk.limits, {
      varPct: hasHistory ? (var95.hist / a.total) * 100 : null,
      topHolding: conc.top ? conc.top.weight : a.rows.length ? 0 : null,
      topClass: conc.topClass ? conc.topClass.pct : a.rows.length ? 0 : null,
      cashMonths: monthly > 0 ? ex.cash / monthly : Infinity,
      floatingPct: ex.debt > 0 ? (ex.floating / ex.debt) * 100 : 0
    });
    const stress = SCENARIOS.map((sc) => ({ ...sc, result: applyShock(a, ex, sc.shock) }));
    const replay = hasHistory ? replays(a, quotes) : [];
    return { rs, ex, v, conc, hasHistory, var95, checks, monthly, stress, replay, alerts: findAlerts(checks, risk.acks) };
  }, [a, overview, risk, portfolio, market, quotes]);

  if (error) {
    return <FinancePage title="Risk" line={LINE}><ErrorNotice title="Risk didn’t load" message={error} onRetry={load} /></FinancePage>;
  }
  if (!portfolio || !overview || !risk || !a || !calc) {
    return <FinancePage title="Risk" line={LINE}><SkeletonStats count={4} /><SkeletonTable rows={6} columns={5} /></FinancePage>;
  }

  const base = portfolio.base;
  const { ex, v, conc, hasHistory, var95, checks, alerts, stress, replay } = calc;
  const span = calc.rs.length >= 400 ? 'past two years' : 'past year';
  const held = a.rows.length;
  const open = alerts.open;
  const worstStress = [...stress, ...replay.map((x) => ({ name: x.name, result: { total: x.change } }))]
    .reduce((m, x) => (x.result.total < m.result.total ? x : m), { name: '', result: { total: 0 } } as { name: string; result: { total: number } });
  const asOf = quotes[portfolio.benchmark]?.time;

  const live = (
    <>
      Live from your books and trades: {held} {held === 1 ? 'holding' : 'holdings'}, {overview.cash.length} cash {overview.cash.length === 1 ? 'account' : 'accounts'}, {overview.facilities.length} {overview.facilities.length === 1 ? 'loan' : 'loans'}.
      {hasHistory && <> Prices from Yahoo Finance{asOf ? `, ${new Date(asOf).toLocaleString('en-US', { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' })}` : ''}, {v.days} trading days of history.</>}
      {missing.length > 0 && <> No price for {missing.join(', ')}{held ? '; shown at cost' : ''}.</>}
      {market?.errors?.length ? <> {market.errors.join(' and ')} not available right now.</> : null}
    </>
  );
  const actions = canEdit ? <button className="primary" onClick={() => setEditing(true)}><Icon name="settings" size={16} /> {risk.limits ? 'Edit limits' : 'Set limits'}</button> : undefined;
  const varCheck = checks.find((c) => c.key === 'var')!;
  const holdingCheck = checks.find((c) => c.key === 'holding')!;

  return (
    <FinancePage title="Risk" line={LINE} actions={actions} live={live}>
      <p className="sr-only" role="status" aria-live="polite">{open.length} open {open.length === 1 ? 'alert' : 'alerts'}{open.length ? `, ${open.filter((x) => x.severity === 'breach').length} over a limit` : ''}</p>
      <div className="stats">
        <Stat label="1-day value at risk" value={hasHistory ? money(var95.hist, base) : '-'}
          valueTone={varCheck.status === 'breach' ? -1 : undefined}
          note={hasHistory ? `${pct((var95.hist / a.total) * 100, 2)} of investments, 95% confidence${varCheck.limit !== null ? ` · limit ${pct(varCheck.limit, 2)}` : ''}` : held ? 'Waiting for price history' : 'No investments yet'} />
        <Stat label="Worst stress test" value={worstStress.result.total < 0 ? signedMoney(worstStress.result.total, base) : '-'} valueTone={worstStress.result.total < 0 ? -1 : undefined}
          note={worstStress.result.total < 0 ? worstStress.name : 'Nothing to stress yet'} />
        <Stat label="Largest holding" value={conc.top ? pct(conc.top.weight) : '-'}
          valueTone={holdingCheck.status === 'breach' ? -1 : undefined}
          note={conc.top ? `${conc.top.symbol}, not counting cash and T-bills${holdingCheck.limit !== null ? ` · limit ${pct(holdingCheck.limit, 0)}` : ''}` : 'No investments outside cash'} />
        <Stat label="Open alerts" value={open.length} valueTone={open.length ? -1 : 1}
          note={open.length ? `${open.filter((x) => x.severity === 'breach').length} over a limit` : risk.limits ? 'Every limit is in range' : 'No limits set yet'} />
      </div>

      <Tabs<View> value={view} onChange={setView} options={[
        { id: 'overview', label: 'Overview' }, { id: 'var', label: 'Value at risk' }, { id: 'stress', label: 'Stress tests' },
        { id: 'concentration', label: 'Concentration' }, { id: 'limits', label: 'Limits' },
        { id: 'alerts', label: `Alerts${open.length ? ` (${open.length})` : ''}` }
      ]} />

      {view === 'overview' && (
        <>
          {open.length > 0 && (
            <div className={`card ${s.attention}`} role="note" aria-label="Needs attention">
              <strong>Needs attention</strong>
              <ul>
                {open.slice(0, 4).map((x) => <li key={x.key}><b>{x.severity === 'breach' ? 'Over limit' : 'Close to limit'}:</b> {alertTitle(x)}.</li>)}
                {open.length > 4 && <li>And {open.length - 4} more.</li>}
              </ul>
              <button type="button" className="small" onClick={() => setView('alerts')}>Review alerts</button>
            </div>
          )}
          {missing.length > 0 && held > 0 && open.length === 0 && (
            <div className={`card ${s.attention}`} role="note" aria-label="Needs attention">
              <strong>Needs attention</strong>
              <ul><li>No live price for <b>{missing.join(', ')}</b>, so {missing.length === 1 ? 'it is' : 'they are'} valued at cost and left out of value at risk.</li></ul>
            </div>
          )}
          <div className={s.grid2}>
            <Card title="Limits" aside={<button className="small" onClick={() => setView('limits')}>See all</button>}>
              <LimitMeters checks={checks} base={base} canEdit={canEdit} onEdit={() => setEditing(true)} compact />
            </Card>
            <Card title="What is exposed" aside="Today">
              <dl className={s.kv}>
                <div><dt>Investments <span className="muted small">{held} {held === 1 ? 'holding' : 'holdings'}</span></dt><dd>{money(ex.investments, base)}</dd></div>
                <div><dt>Cash in the bank</dt><dd>{money(ex.cash, base)}</dd></div>
                <div><dt>Borrowing <span className="muted small">{ex.floating ? `${money(ex.floating, base)} at a floating rate` : 'all at fixed rates'}</span></dt><dd>{money(ex.debt, base)}</dd></div>
                <div><dt>Other currencies, unhedged</dt><dd>{ex.foreign === null ? <span className="muted">Rates not available</span> : ex.foreignCurrencies.length ? <Signed value={ex.foreign}>{money(ex.foreign, base)}</Signed> : <span className="muted">None</span>}</dd></div>
                <div><dt>Money going out a month <span className="muted small">average of the last {Number(risk.spend.months)} months</span></dt><dd>{money(calc.monthly, base)}</dd></div>
              </dl>
            </Card>
          </div>
          {held === 0
            ? <div className="card"><EmptyState compact icon="money" title="No investments yet" line="Value at risk, stress tests and correlation start once the company records what it has invested in. Cash and borrowing limits already work." action={{ label: 'Go to Portfolio', href: '/dashboard/finance/portfolio' }} /></div>
            : hasHistory
              ? (
                <Card title="Daily gains and losses" aside={`Today’s holdings over the ${span}`}>
                  <Histogram rs={calc.rs} total={a.total} base={base} var95={var95.hist} var99={v.rows.find((x) => x.horizon === 1 && x.confidence === 99)!.hist} />
                </Card>
              )
              : <NoHistory onRetry={load} />}
        </>
      )}

      {view === 'var' && (held === 0 ? <NoInvestments /> : !hasHistory ? <NoHistory onRetry={load} /> : <VarView rows={v.rows} v={v} a={a} base={base} span={span} rs={calc.rs} />)}

      {view === 'stress' && <StressView a={a} ex={ex} base={base} stress={stress} replay={replay} span={span} />}

      {view === 'concentration' && (held === 0 ? <NoInvestments /> : <ConcentrationView a={a} quotes={quotes} base={base} checks={checks} conc={conc} span={span} hasHistory={hasHistory} />)}

      {view === 'limits' && (
        <Card title="Limits" aside={risk.limits ? `Set by ${risk.limits.updated_by || 'a teammate'}, ${shortDay(risk.limits.updated_at.slice(0, 10))}` : 'Amber from 80% of a limit, red when over'}>
          <LimitMeters checks={checks} base={base} canEdit={canEdit} onEdit={() => setEditing(true)} />
          {risk.limits && <p className={s.source}>Value at risk and concentration use investments only. The cash buffer is cash in the bank against the average money going out each month over the last {Number(risk.spend.months)} months.</p>}
        </Card>
      )}

      {view === 'alerts' && <AlertsView alerts={alerts} acks={risk.acks} base={base} canEdit={canEdit} hasLimits={!!risk.limits} onAck={setAcking} onSetLimits={() => setEditing(true)} />}

      {editing && <LimitsForm limits={risk.limits} checks={checks} onClose={() => setEditing(false)} onSaved={() => { setEditing(false); reloadRisk(); }} />}
      {acking && <AckForm alert={acking} onClose={() => setAcking(null)} onSaved={() => { setAcking(null); reloadRisk(); }} />}
    </FinancePage>
  );
}

function NoInvestments() {
  return <div className="card"><EmptyState icon="money" title="No investments yet" line="Record what the company has invested in on the Portfolio screen. This part of Risk then works from those holdings." action={{ label: 'Go to Portfolio', href: '/dashboard/finance/portfolio' }} /></div>;
}

function NoHistory({ onRetry }: { onRetry: () => void }) {
  return <div className="card"><EmptyState compact icon="info" title="Price history isn’t available right now" line="Value at risk and replays need daily prices. Stress tests below still use your holdings." action={{ label: 'Try again', onClick: onRetry }} /></div>;
}

// =====================================================================================
// Limits
// =====================================================================================
const showValue = (c: LimitCheck, v: number | null) =>
  v === null ? '-' : c.unit === 'months' ? (v === Infinity ? 'no spending recorded' : `${v.toFixed(1)} months`) : pct(v, c.key === 'var' ? 2 : 1);

function LimitMeters({ checks, canEdit, onEdit, compact: small }: { checks: LimitCheck[]; base: string; canEdit: boolean; onEdit: () => void; compact?: boolean }) {
  if (checks.every((c) => c.status === 'none')) {
    return <EmptyState compact icon="info" title="No limits set" line="Set the most risk the company is happy to carry, such as a cap on any one holding or a minimum cash buffer. Alerts then tell you when you get close." action={canEdit ? { label: 'Set limits', onClick: onEdit } : undefined} />;
  }
  return (
    <div className={s.rows}>
      {checks.filter((c) => !small || c.status !== 'none').map((c) => {
        const level = c.status === 'breach' ? 'danger' : c.status === 'near' ? 'warn' : 'good';
        const used = c.utilisation ?? 0;
        return (
          <div key={c.key}>
            <Meter
              label={<>{c.label} <span className="muted small">{c.status === 'none' ? 'no limit' : `${showValue(c, c.actual)} ${c.kind === 'max' ? 'of' : 'against a minimum of'} ${showValue(c, c.limit)}`}</span></>}
              value={c.status === 'none' ? '-' : c.status === 'na' ? <span className="muted">not measured</span> : <span className={r[level]}>{c.status === 'breach' ? (c.kind === 'max' ? 'Over limit' : 'Below minimum') : `${used.toFixed(0)}% used`}</span>}
              pct={c.status === 'none' || c.status === 'na' ? 0 : used}
              target={c.status === 'none' ? undefined : NEAR}
              level={c.status === 'none' || c.status === 'na' ? undefined : level} />
            {!small && <p className="muted small" style={{ margin: '4px 0 0' }}>{c.line}</p>}
          </div>
        );
      })}
    </div>
  );
}

const FIELDS: { key: keyof Omit<Limits, 'updated_at' | 'updated_by'>; check: LimitKey; label: string; unit: string; hint: string; step: string; suggest: string }[] = [
  { key: 'max_var_pct', check: 'var', label: 'Most 1-day value at risk', unit: '% of investments', hint: 'A cautious company keeps this between 0.5% and 1.5%.', step: '0.05', suggest: '1' },
  { key: 'max_holding_pct', check: 'holding', label: 'Largest single holding', unit: '% of investments', hint: 'Cash and T-bill funds don’t count.', step: '0.5', suggest: '25' },
  { key: 'max_class_pct', check: 'class', label: 'Largest asset class', unit: '% of investments', hint: 'For example, no more than 60% in shares.', step: '0.5', suggest: '60' },
  { key: 'min_cash_months', check: 'cash_months', label: 'Cash buffer', unit: 'months of spending', hint: 'Cash in the bank should cover at least this many months of money going out.', step: '0.5', suggest: '3' },
  { key: 'max_floating_pct', check: 'floating', label: 'Floating-rate borrowing', unit: '% of all borrowing', hint: 'Floating-rate loans cost more when interest rates rise.', step: '1', suggest: '50' }
];

function LimitsForm({ limits, checks, onClose, onSaved }: { limits: Limits | null; checks: LimitCheck[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState<Record<string, string>>(() =>
    Object.fromEntries(FIELDS.map((f) => [f.key, limits ? (limits[f.key] === null ? '' : String(Number(limits[f.key]))) : f.suggest])));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('treasury', 'risk_save_limits', { p_data: form });
        toast.success('Limits saved', { detail: 'Alerts are checked against them straight away.' });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title="Risk limits" onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">{limits ? 'Leave a box empty for no limit.' : 'We filled in common starting points. Change them to suit the company, or leave a box empty for no limit.'}</p>
        <div className="form-grid">
          {FIELDS.map((f) => {
            const now = checks.find((c) => c.key === f.check);
            return (
              <label key={f.key}>{f.label} ({f.unit})
                <input type="number" min="0" step={f.step} value={form[f.key]} onChange={(e) => setForm((x) => ({ ...x, [f.key]: e.target.value }))} placeholder="No limit" />
                <span className="muted small">{f.hint}{now && now.actual !== null ? ` Now: ${showValue(now, now.actual)}.` : ''}</span>
              </label>
            );
          })}
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save limits</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// =====================================================================================
// Alerts
// =====================================================================================
const ADVICE: Record<LimitKey, string> = {
  var: 'Move some money from shares into bonds or T-bills, or raise the limit if the company is happy with this much risk.',
  holding: 'Sell part of the largest holding or add to others, so no single holding carries this much weight.',
  class: 'Rebalance towards the other asset classes. The Portfolio screen shows the trades.',
  cash_months: 'Keep more cash in the bank, for example by selling some T-bills, chasing invoices, or drawing on a credit line.',
  floating: 'Think about fixing the rate on part of the floating-rate borrowing, or repaying it first.'
};

const alertTitle = (x: Alert) => {
  const what = lower(x.label);
  if (x.severity === 'breach') return x.kind === 'max' ? `${x.label} is over its limit` : `${x.label} is below its minimum`;
  return `${x.label.charAt(0).toUpperCase()}${what.slice(1)} is at ${(x.utilisation ?? 0).toFixed(0)}% of its limit`;
};

function AlertsView({ alerts, acks, canEdit, hasLimits, onAck, onSetLimits }: {
  alerts: { open: Alert[]; hidden: Alert[] }; acks: RiskData['acks']; base: string; canEdit: boolean; hasLimits: boolean; onAck: (a: Alert) => void; onSetLimits: () => void;
}) {
  return (
    <div className="stack">
      {!hasLimits && <div className="card"><EmptyState compact icon="info" title="No limits set" line="Alerts come from your limits. Set some to be told when the company gets close." action={canEdit ? { label: 'Set limits', onClick: onSetLimits } : undefined} /></div>}
      {hasLimits && alerts.open.length === 0 && <div className="card"><EmptyState compact tone="done" icon="check" title="No open alerts" line={alerts.hidden.length ? `${alerts.hidden.length} handled ${alerts.hidden.length === 1 ? 'alert is' : 'alerts are'} still close to a limit. ${alerts.hidden.length === 1 ? 'It comes' : 'They come'} back if things get worse.` : 'Every limit is under 80% used.'} /></div>}
      {alerts.open.map((x) => (
        <div key={x.key} className={`card ${s.alert} ${x.severity === 'breach' ? s.critical : ''}`}>
          <div>
            <span className={`badge ${x.severity === 'breach' ? 'overdue' : 'due'}`}>{x.severity === 'breach' ? 'Over limit' : 'Close to limit'}</span>
            <p><strong>{alertTitle(x)}</strong></p>
            <p className="muted">{showValue(x, x.actual)} {x.kind === 'max' ? 'against a limit of' : 'against a minimum of'} {showValue(x, x.limit)}. {ADVICE[x.key]}</p>
            {x.worse && x.lastAck && <p className="muted small">Back because it got worse. Marked handled by {x.lastAck.acked_by || 'a teammate'} on {shortDay(x.lastAck.acked_at.slice(0, 10))} at {Number(x.lastAck.utilisation).toFixed(0)}% used.</p>}
          </div>
          {canEdit && <button aria-label={`Mark handled: ${alertTitle(x)}`} onClick={() => onAck(x)}>Mark handled</button>}
        </div>
      ))}
      {acks.length > 0 && (
        <Card title="Handled" aside="Most recent first">
          <div className="table-wrap">
            <table className={s.collapse}>
              <thead><tr><th>When</th><th>Alert</th><th className="num">Used then</th><th className={s.lo}>By</th><th className={s.lo}>Note</th></tr></thead>
              <tbody>
                {acks.slice(0, 15).map((k) => (
                  <tr key={k.id}>
                    <td>{day(k.acked_at.slice(0, 10))}</td>
                    <td>{LIMIT_LABEL[k.alert_key]} <span className={`badge ${k.severity === 'breach' ? 'overdue' : 'due'}`}>{k.severity === 'breach' ? 'Over' : 'Close'}</span></td>
                    <td className="num">{Number(k.utilisation).toFixed(0)}%</td>
                    <td className={s.lo}>{k.acked_by || '-'}</td>
                    <td className={`muted small ${s.lo}`}>{k.note}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </Card>
      )}
    </div>
  );
}

function AckForm({ alert, onClose, onSaved }: { alert: Alert; onClose: () => void; onSaved: () => void }) {
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('treasury', 'risk_ack', { p_key: alert.key, p_severity: alert.severity, p_utilisation: Math.min(alert.utilisation ?? 0, 99999), p_note: note });
        toast.success('Marked handled', { detail: 'It comes back if it gets worse, or in 30 days if it’s still open.' });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Mark handled" onClose={onClose}>
      <form onSubmit={submit}>
        <p><strong>{alertTitle(alert)}</strong></p>
        <p className="muted">It stays hidden unless it gets worse, or for 30 days.</p>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>What was done<input autoFocus maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Optional, for example: agreed with the board to keep for now" /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Mark handled</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// =====================================================================================
// Value at risk
// =====================================================================================
function VarView({ rows, v, a, base, span, rs }: { rows: VarRow[]; v: ReturnType<typeof valueAtRisk>; a: Analysis; base: string; span: string; rs: number[] }) {
  const share = (x: number) => <span className="muted small">{pct(a.total ? (x / a.total) * 100 : 0, 2)}</span>;
  const r95 = rows.find((x) => x.horizon === 1 && x.confidence === 95)!;
  const r99 = rows.find((x) => x.horizon === 1 && x.confidence === 99)!;
  return (
    <>
      <div className="card table-wrap">
        <table>
          <thead>
            <tr><th>How much could be lost</th><th className="num">From real price history</th><th className="num">Average loss beyond that</th><th className="num">Bell-curve estimate</th><th className="num">Average loss beyond that</th></tr>
          </thead>
          <tbody>
            {rows.map((x) => (
              <tr key={`${x.horizon}-${x.confidence}`}>
                <td><strong>{x.horizon === 1 ? 'In one day' : 'Over 10 trading days'}</strong> <span className="muted small">{x.confidence}% confidence</span></td>
                <td className="num"><Signed value={-1}>{money(x.hist, base)}</Signed> {share(x.hist)}</td>
                <td className="num">{money(x.histCvar, base)} {share(x.histCvar)}</td>
                <td className="num">{money(x.normal, base)} {share(x.normal)}</td>
                <td className="num">{money(x.normalCvar, base)} {share(x.normalCvar)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <Card title="Daily gains and losses" aside={`Today’s holdings over the ${span}, ${v.days} days`}>
        <Histogram rs={rs} total={a.total} base={base} var95={r95.hist} var99={r99.hist} />
      </Card>
      <div className={s.grid2}>
        <Card title="What these mean" aside="In plain terms">
          <dl className={s.kv}>
            <div><dt>On 19 days out of 20</dt><dd>lose less than {money(r95.hist, base)}</dd></div>
            <div><dt>On 99 days out of 100</dt><dd>lose less than {money(r99.hist, base)}</dd></div>
            <div><dt>On the worst 1 day in 20, on average</dt><dd>lose {money(r95.histCvar, base)}</dd></div>
            <div><dt>Worst single day</dt><dd><Signed value={v.worstDay}>{signedMoney(v.worstDay, base)}</Signed></dd></div>
            <div><dt>Biggest fall from a high</dt><dd><Signed value={a.risk.maxDrawdown}>{pct(a.risk.maxDrawdown)}</Signed></dd></div>
          </dl>
        </Card>
        <Card title="How it is worked out" aside="Look-through">
          <p className="muted small" style={{ marginTop: 0 }}>We take today’s holdings and replay each trading day of the {span} using real prices, adjusted for dividends. “From real price history” reads the loss straight off those days. The 10-day figures use every run of 10 trading days in a row ({v.tenDayWindows} of them).</p>
          <p className="muted small">The “bell-curve estimate” assumes returns follow a normal curve with the same daily swing ({pct(v.sd * 100, 2)} a day). Real markets have more bad days than a bell curve expects, so when the historical figure is higher, trust it.</p>
          <p className="muted small" style={{ marginBottom: 0 }}>Cash in the bank and loans are not in these figures. Their risks are in Stress tests and Limits.</p>
        </Card>
      </div>
    </>
  );
}

function Histogram({ rs, total, base, var95, var99 }: { rs: number[]; total: number; base: string; var95: number; var99: number }) {
  const bins = histogram(rs, total);
  if (!bins.length) return <p className="muted">Not enough price history yet.</p>;
  const W = 760, H = 240, pad = { l: 36, r: 12, t: 26, b: 30 };
  const lo = bins[0].from, hi = bins[bins.length - 1].to;
  const top = Math.max(...bins.map((b) => b.count));
  const x = (v: number) => pad.l + ((v - lo) / (hi - lo)) * (W - pad.l - pad.r);
  const y = (c: number) => pad.t + (1 - c / top) * (H - pad.t - pad.b);
  const ticks = Array.from({ length: 5 }, (_, i) => lo + ((hi - lo) * i) / 4);
  return (
    <>
      <svg className={r.chart} viewBox={`0 0 ${W} ${H}`} role="img" aria-label={`Histogram of daily gains and losses. 95% value at risk ${money(var95, base)}`}>
        {[0.5, 1].map((f) => <line key={f} className={r.grid} x1={pad.l} x2={W - pad.r} y1={y(top * f)} y2={y(top * f)} />)}
        <text x={pad.l - 6} y={y(top) + 4} textAnchor="end">{top}</text>
        {bins.map((b) => (
          <rect key={b.from} className={b.to <= -var95 ? r.loss : r.binBar} x={x(b.from) + 1} y={y(b.count)} width={Math.max(1, x(b.to) - x(b.from) - 2)} height={H - pad.b - y(b.count)} rx={2}>
            <title>{`${b.count} ${b.count === 1 ? 'day' : 'days'} between ${money(b.from, base)} and ${money(b.to, base)}`}</title>
          </rect>
        ))}
        {[{ v: var99, label: '99%' }, { v: var95, label: '95%' }].map((m) => -m.v >= lo && (
          <g key={m.label}>
            <line className={r.varLine} x1={x(-m.v)} x2={x(-m.v)} y1={pad.t - 8} y2={H - pad.b} />
            <text className={r.varText} x={x(-m.v)} y={pad.t - 12} textAnchor="middle">{m.label} {compact(-m.v, base)}</text>
          </g>
        ))}
        {lo < 0 && hi > 0 && <line className={r.zero} x1={x(0)} x2={x(0)} y1={pad.t} y2={H - pad.b} />}
        {ticks.map((t) => <text key={t} x={x(t)} y={H - 10} textAnchor="middle">{compact(t, base)}</text>)}
      </svg>
      <div className={s.legend}><span><i className={r.keyLoss} /> Days worse than the 95% value at risk</span><span>Bar height is the number of days</span></div>
    </>
  );
}

// =====================================================================================
// Stress tests
// =====================================================================================
type StressRow = (typeof SCENARIOS)[number] & { result: ReturnType<typeof applyShock> };

function StressView({ a, ex, base, stress, replay, span }: { a: Analysis; ex: Exposures; base: string; stress: StressRow[]; replay: Replay[]; span: string }) {
  const [shock, setShock] = useState<Shock>({ equity: -10, rateBp: 100, alt: 0, fx: 0 });
  const custom = applyShock(a, ex, shock);
  const set = (key: keyof Shock, value: number) => setShock((now) => ({ ...now, [key]: value }));
  const severity = (v: number) => {
    const share = ex.investments ? Math.abs(v) / ex.investments * 100 : 0;
    return v >= 0 ? ['active', 'Gain'] : share > 15 ? ['overdue', 'Severe'] : share > 5 ? ['due', 'High'] : ['new', 'Mild'];
  };
  const noFx = ex.foreign === null ? 'Today’s exchange rates aren’t available, so currency effects are left out.' : !ex.foreignCurrencies.length ? 'No money is owed to or by the company in other currencies, so currency moves have no effect.' : null;

  return (
    <>
      <Card title="Try your own shock" aside="Applied to today’s holdings, cash and loans">
        <div className={s.inputs}>
          <label>Share prices <span className={s.inputValue}>{pct(shock.equity, 0, true)}</span>
            <input type="range" min={-50} max={30} step={1} value={shock.equity} onChange={(e) => set('equity', Number(e.target.value))} /></label>
          <label>Interest rates <span className={s.inputValue}>{shock.rateBp > 0 ? '+' : ''}{(shock.rateBp / 100).toFixed(2)}%</span>
            <input type="range" min={-300} max={400} step={25} value={shock.rateBp} onChange={(e) => set('rateBp', Number(e.target.value))} /></label>
          <label>Gold and alternatives <span className={s.inputValue}>{pct(shock.alt, 0, true)}</span>
            <input type="range" min={-40} max={40} step={1} value={shock.alt} onChange={(e) => set('alt', Number(e.target.value))} /></label>
          <label>Your currency, {base} <span className={s.inputValue}>{pct(shock.fx, 0, true)}</span>
            <input type="range" min={-25} max={25} step={1} value={shock.fx} onChange={(e) => set('fx', Number(e.target.value))} /></label>
        </div>
        <div className={r.shockResult}>
          <div><span className="stat-label">Change in value</span><div className={`stat-value ${s[custom.total >= 0 ? 'up' : 'down']}`}>{signedMoney(custom.total, base)}</div><span className="muted small">{pct(custom.pct, 1, true)} of investments</span></div>
          <div><span className="stat-label">Investments after</span><div className="stat-value">{money(ex.investments + custom.investments, base)}</div></div>
          <div><span className="stat-label">Interest on floating loans</span><div className={`stat-value ${s[custom.extraInterest > 0 ? 'down' : custom.extraInterest < 0 ? 'up' : 'flat']}`}>{signedMoney(custom.extraInterest, base)}</div><span className="muted small">{ex.floating ? `a year, on ${money(ex.floating, base)}` : 'no floating-rate loans'}</span></div>
        </div>
        {a.rows.length > 0 && (
          <dl className={s.kv}>
            {custom.byClass.map((c) => <div key={c.asset_class}><dt>{CLASS_LABEL[c.asset_class]}</dt><dd><Signed value={c.change}>{signedMoney(c.change, base)}</Signed></dd></div>)}
            {ex.foreignCurrencies.length > 0 && <div><dt>Money in other currencies</dt><dd><Signed value={custom.currency}>{signedMoney(custom.currency, base)}</Signed></dd></div>}
          </dl>
        )}
      </Card>

      <div className="card table-wrap">
        <table>
          <thead><tr><th>Scenario</th><th className="num">Investments</th><th className="num">Currency</th><th className="num">Total</th><th className="num">Floating loan interest</th><th>Severity</th></tr></thead>
          <tbody>
            {stress.map((sc) => {
              const level = severity(sc.result.total);
              return (
                <tr key={sc.id}>
                  <td><strong>{sc.name}</strong><div className="muted small">{sc.line}</div></td>
                  <td className="num"><Signed value={sc.result.investments}>{signedMoney(sc.result.investments, base)}</Signed> <span className="muted small">{pct(sc.result.pct, 1, true)}</span></td>
                  <td className="num">{sc.result.currency ? <Signed value={sc.result.currency}>{signedMoney(sc.result.currency, base)}</Signed> : <span className="muted">-</span>}</td>
                  <td className="num"><strong><Signed value={sc.result.total}>{signedMoney(sc.result.total, base)}</Signed></strong></td>
                  <td className="num">{sc.result.extraInterest ? <Signed value={-sc.result.extraInterest}>{signedMoney(sc.result.extraInterest, base)} a year</Signed> : <span className="muted">-</span>}</td>
                  <td><span className={`badge ${level[0]}`}>{level[1]}</span></td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>

      <Card title="Replays from real prices" aside={`Worst stretches for today’s holdings over the ${span}`}>
        {replay.length === 0
          ? <p className="muted" style={{ margin: 0 }}>{a.rows.length ? 'Price history isn’t available right now, so there is nothing to replay.' : 'No investments to replay yet.'}</p>
          : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Replay</th><th>Dates</th>{replay[0].byClass.map((c) => <th key={c.asset_class} className="num">{CLASS_LABEL[c.asset_class]}</th>)}<th className="num">Total</th></tr></thead>
                <tbody>
                  {replay.map((x) => (
                    <tr key={x.id}>
                      <td><strong>{x.name}</strong></td>
                      <td className="muted small">{x.id === 'day' ? day(x.to) : `${day(x.from)} to ${day(x.to)}`}</td>
                      {x.byClass.map((c) => <td key={c.asset_class} className="num"><Signed value={c.change}>{signedMoney(c.change, base)}</Signed></td>)}
                      <td className="num"><strong><Signed value={x.change}>{signedMoney(x.change, base)}</Signed></strong> <span className="muted small">{pct(ex.investments ? (x.change / ex.investments) * 100 : 0, 1, true)}</span></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
      </Card>

      <p className={s.source}>
        How shocks are applied: shares and stock funds move by the market move times each holding’s beta to the benchmark (1 where we can’t measure it). Bond funds lose about {BOND_DURATION}% for each 1% rise in rates, T-bill funds about {CASH_DURATION}%. Floating-rate loans cost the rate change on what is drawn, each year. Cash in the bank keeps its value.
        {noFx && <> {noFx}</>}
      </p>
    </>
  );
}

// =====================================================================================
// Concentration and correlation
// =====================================================================================
function ConcentrationView({ a, quotes, base, checks, conc, span, hasHistory }: {
  a: Analysis; quotes: Record<string, Quote>; base: string; checks: LimitCheck[]; conc: ReturnType<typeof concentration>; span: string; hasHistory: boolean;
}) {
  const holdingLimit = checks.find((c) => c.key === 'holding')!.limit;
  const classLimit = checks.find((c) => c.key === 'class')!.limit;
  const corr = useMemo(() => (hasHistory ? correlations(a, quotes) : { symbols: [], matrix: [] }), [a, quotes, hasHistory]);
  const level = (v: number, limit: number | null) => (limit === null ? undefined : v > limit ? 'danger' : v >= (limit * NEAR) / 100 ? 'warn' : 'good');

  return (
    <>
      <div className={s.grid2}>
        <Card title="By holding" aside={holdingLimit !== null ? `Tick shows your ${pct(holdingLimit, 0)} limit` : 'No limit set'}>
          <div className={s.rows}>
            {a.rows.map((h) => (
              <Meter key={h.symbol}
                label={<>{h.symbol} <span className="muted small">{money(h.value, base)}{h.asset_class === 'cash' ? ' · cash, not counted' : ''}</span></>}
                value={pct(h.weight)} pct={h.weight}
                target={h.asset_class === 'cash' || holdingLimit === null ? undefined : holdingLimit}
                level={h.asset_class === 'cash' ? undefined : level(h.weight, holdingLimit)} />
            ))}
          </div>
        </Card>
        <Card title="By asset class" aside={classLimit !== null ? `Tick shows your ${pct(classLimit, 0)} limit` : 'No limit set'}>
          <div className={s.rows}>
            {a.allocation.filter((c) => c.value > 0).map((c) => (
              <Meter key={c.asset_class}
                label={<>{CLASS_LABEL[c.asset_class]} <span className="muted small">{money(c.value, base)}{c.asset_class === 'cash' ? ' · not counted' : ''}</span></>}
                value={pct(c.pct)} pct={c.pct}
                target={c.asset_class === 'cash' || classLimit === null ? undefined : classLimit}
                level={c.asset_class === 'cash' ? undefined : level(c.pct, classLimit)} />
            ))}
          </div>
          <dl className={s.kv}>
            <div><dt>Holdings, in effect <span className="muted small">how many equal-sized holdings this spread is worth</span></dt><dd>{conc.effective.toFixed(1)}</dd></div>
          </dl>
        </Card>
      </div>

      <Card title="How holdings move together" aside={`Correlation of daily returns over the ${span}`}>
        {corr.symbols.length < 2
          ? <p className="muted" style={{ margin: 0 }}>{hasHistory ? 'Correlation needs at least two holdings with price history.' : 'Price history isn’t available right now.'}</p>
          : (
            <>
              <div className="table-wrap">
                <table className={r.corr}>
                  <thead><tr><th />{corr.symbols.map((x) => <th key={x} className="num">{x}</th>)}</tr></thead>
                  <tbody>
                    {corr.symbols.map((x, i) => (
                      <tr key={x}>
                        <th>{x}</th>
                        {corr.matrix[i].map((v, j) => (
                          <td key={j} className={`num ${r.cell}`}
                            style={v === null || i === j ? undefined : { background: `color-mix(in srgb, ${v >= 0 ? 'var(--danger)' : 'var(--series-1)'} ${Math.round(Math.abs(v) * 55)}%, transparent)` }}
                            title={v === null ? 'Not enough shared history' : `${x} and ${corr.symbols[j]}: ${v.toFixed(2)}`}>
                            {i === j ? <span className="muted">1</span> : v === null ? '-' : v.toFixed(2)}
                          </td>
                        ))}
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              <p className={s.source}>1 means two holdings rise and fall together, 0 means no link, below 0 means one tends to rise when the other falls. Holdings that move together give less protection when markets fall.</p>
            </>
          )}
      </Card>
    </>
  );
}


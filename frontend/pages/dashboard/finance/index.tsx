import { useCallback, useEffect, useMemo, useState } from 'react';
import Link from 'next/link';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card, FinancePage, Meter, Stat } from '@/components/FinanceKit';
import CashCockpit, { Cockpit } from '@/components/CashCockpit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { Centre, Reminders, TIER_LABEL, Tier, detectTier, measure } from '@/lib/command';
import { rpc } from '@/lib/db';
import { PortfolioData } from '@/lib/portfolio';
import { Market, Overview, cockpitWeeks, forecast, money, shortDay } from '@/lib/treasury';
import s from '@/styles/finance.module.css';
import c from '@/styles/finance-command.module.css';

export default function CommandCentre() {
  return <AppShell><CommandApp /></AppShell>;
}

const TITLE = 'Command centre';
const LINE = 'What to do with the company’s money this week, in order of what it’s worth.';

// What each part of Finance is for, and who gets most from it
const TOOLKIT: { group: string; items: { name: string; href: string; line: string; tiers: Tier[] }[] }[] = [
  {
    group: 'Run',
    items: [
      { name: 'Cash and treasury', href: '/dashboard/finance/treasury', line: 'Bank balances, a 13-week forecast, loans and currency risk.', tiers: ['small', 'mid', 'enterprise'] }
    ]
  },
  {
    group: 'Invest',
    items: [
      { name: 'Portfolio', href: '/dashboard/finance/portfolio', line: 'Spare cash invested, at live prices, against your targets.', tiers: ['small', 'mid', 'enterprise'] },
      { name: 'Fixed income', href: '/dashboard/finance/fixed-income', line: 'T-bills, notes, bonds and CDs, priced off the live curve.', tiers: ['mid', 'enterprise'] },
      { name: 'Trading desk', href: '/dashboard/finance/desk', line: 'Live positions, watchlist and orders.', tiers: ['mid', 'enterprise'] },
      { name: 'Derivatives', href: '/dashboard/finance/derivatives', line: 'Options and FX forwards to protect against price moves.', tiers: ['enterprise'] }
    ]
  },
  {
    group: 'Control',
    items: [
      { name: 'Risk', href: '/dashboard/finance/risk', line: 'How much could be lost, stress tests and limits.', tiers: ['mid', 'enterprise'] },
      { name: 'Attribution', href: '/dashboard/finance/attribution', line: 'Where investment returns actually came from.', tiers: ['enterprise'] }
    ]
  }
];

function CommandApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [centre, setCentre] = useState<Centre | null>(null);
  const [overview, setOverview] = useState<Overview | null>(null);
  const [portfolio, setPortfolio] = useState<PortfolioData | null>(null);
  const [market, setMarket] = useState<Market | null>(null);
  const [reminders, setReminders] = useState<Reminders>(null);
  const [cockpit, setCockpit] = useState<Cockpit | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try {
      const [cc, ov, pf] = await Promise.all([
        rpc<Centre>('treasury', 'command_centre'),
        rpc<Overview>('treasury', 'overview'),
        rpc<PortfolioData>('treasury', 'portfolio').catch(() => null)
      ]);
      setCentre(cc); setOverview(ov); setPortfolio(pf); setError('');
      rpc<Cockpit>('treasury', 'cash_cockpit').then(setCockpit).catch(() => setCockpit(null));
      fetch(`/api/finance/market?base=${cc.base}`).then((r) => r.json()).then(setMarket).catch(() => setMarket(null));
      rpc<any>('accounting', 'reminder_overview')
        .then((ro) => setReminders(!ro?.settings?.enabled ? 'off' : ro.email_connected && !ro.is_demo ? 'sending' : 'waiting'))
        .catch(() => setReminders(null));
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const sofr = market?.sofr?.rate ?? null;
  const tbill = market?.curve?.points.find((p) => p.tenor === '3M')?.yld ?? null;
  // Prefer the full server forecast (payroll, leases, recurring, adjustments); the in-browser one misses those.
  // Prefer the full server forecast (payroll, leases, recurring, adjustments); the in-browser one misses those.
  const weeks = useMemo(() => cockpitWeeks(cockpit) ?? (overview ? forecast(overview, sofr, true) : []), [cockpit, overview, sofr]);
  const m = useMemo(() => (centre && overview ? measure({ centre, overview, weeks, portfolio, tbill, sofr, reminders }) : null), [centre, overview, weeks, portfolio, tbill, sofr, reminders]);

  if (error) {
    return <FinancePage title={TITLE} line={LINE}><ErrorNotice title="The command centre didn’t load" message={error} onRetry={load} /></FinancePage>;
  }
  if (!centre || !overview || !m) {
    return <FinancePage title={TITLE} line={LINE}><SkeletonStats count={4} /><SkeletonTable rows={5} columns={3} /></FinancePage>;
  }

  const base = centre.base;
  const detected = detectTier(centre);
  const tier: Tier = centre.size_tier || detected;

  const setTier = async (value: string) => {
    try {
      await rpc('treasury', 'set_size_tier', { p_tier: value === 'auto' ? null : value });
      toast.success(value === 'auto' ? 'Size worked out automatically' : `Set up for a ${TIER_LABEL[value as Tier].toLowerCase()}`);
      load();
    } catch (err: any) { toast.error('It wasn’t changed', { detail: err.message }); }
  };

  const actions = (
    <label className={c.tier}>
      <span className="muted small">Set up for</span>
      <select value={centre.size_tier || 'auto'} disabled={!canEdit} onChange={(e) => setTier(e.target.value)} aria-label="Company size">
        <option value="auto">{TIER_LABEL[detected]} (worked out)</option>
        {(['small', 'mid', 'enterprise'] as Tier[]).map((t) => <option key={t} value={t}>{TIER_LABEL[t]}</option>)}
      </select>
    </label>
  );

  const live = (
    <>
      Live from your books, bank, loans and investments: {centre.staff} staff, {money(Number(centre.revenue_12m), base)} sales over 12 months.
      {tbill !== null && <> T-bills {tbill.toFixed(2)}% today.</>}
      {market?.errors?.length ? <> {market.errors.join(' and ')} not available right now.</> : null}
    </>
  );

  const healthTone = m.health >= 75 ? c.good : m.health >= 50 ? c.warn : c.danger;
  const worth = m.actions.filter((a) => a.per === 'year').reduce((sum, a) => sum + a.value, 0);
  const now = m.actions.filter((a) => a.key === 'overdue').reduce((sum, a) => sum + a.value, 0);

  return (
    <FinancePage title={TITLE} line={LINE} actions={actions} live={live}>
      <p className="sr-only" role="status" aria-live="polite">{`Finance health ${m.health} out of 100, ${m.actions.length} ${m.actions.length === 1 ? 'action' : 'actions'} suggested`}</p>
      <div className="stats">
        <Stat label="Cash in the bank" value={money(m.cash, base)} note={m.runway !== null ? `${m.runway.toFixed(1)} months of costs` : 'No costs recorded yet'} />
        {cockpit ? (() => {
          const low = cockpit.forecast.weeks.reduce((a, w) => (Number(w.closing) < Number(a.closing) ? w : a), cockpit.forecast.weeks[0]);
          const today = m.cash <= Number(low.closing);
          const v = today ? m.cash : Number(low.closing);
          return <Stat label="Lowest point, next 13 weeks" value={money(v, base)} valueTone={v < Number(overview.min_cash) ? -1 : undefined}
            note={today ? `Today, before the money you’re owed arrives · minimum ${money(Number(overview.min_cash), base)}` : `Week of ${shortDay(low.start)}, payroll included · minimum ${money(Number(overview.min_cash), base)}`} />;
        })() : (
          <Stat label="Lowest point, next 13 weeks" value={money(m.low, base)} valueTone={m.low < Number(overview.min_cash) ? -1 : undefined}
            note={m.lowWeek ? `Week of ${shortDay(m.lowWeek.start)} · minimum ${money(Number(overview.min_cash), base)}` : undefined} />
        )}
        <Stat label="Days to get paid" value={m.dso !== null ? `${Math.round(m.dso)} days` : '-'}
          note={centre.avg_days_to_pay !== null ? `Paid invoices took ${Math.round(Number(centre.avg_days_to_pay))} days on average` : 'No paid invoices yet'} />
        <Stat label="On the table" value={money(worth, base)} valueTone={worth > 0 ? 1 : undefined} note={`a year from the actions below${now ? `, plus ${money(now, base)} overdue to collect now` : ''}`} />
      </div>

      {cockpit && cockpit.forecast?.weeks?.length > 1 && <CashCockpit data={cockpit} canEdit={canEdit} />}

      <div className={c.top}>
        <section className={`card ${c.health}`}>
          <div className={`${c.ring} ${healthTone}`} style={{ ['--p' as any]: m.health }} role="img" aria-label={`Finance health ${m.health} out of 100`}>
            <span>{m.health}</span><small>out of 100</small>
          </div>
          <div>
            <h3 className={s.cardTitle}>Finance health</h3>
            <p className="muted small" style={{ marginTop: 0 }}>{m.health >= 75 ? 'In good shape. Keep the spare cash working.' : m.health >= 50 ? 'Sound, with a few things worth fixing below.' : 'Needs attention. Start with the first action below.'}</p>
            <div className={s.rows}>
              {m.pillars.map((p) => (
                <div key={p.key} title={p.how}>
                  <Meter label={<>{p.label} <span className="muted small">{p.value}</span></>} value={`${Math.round(p.score)}/${p.max}`} pct={(p.score / p.max) * 100}
                    level={p.score / p.max >= 0.75 ? 'good' : p.score / p.max >= 0.4 ? 'warn' : 'danger'} />
                  <span className="sr-only">{p.how}</span>
                </div>
              ))}
            </div>
            <p className={s.source} aria-hidden="true">Hover a line to see how it’s worked out.</p>
          </div>
        </section>

        <Card title="Do these now" aside={m.actions.length ? `${m.actions.length} ${m.actions.length === 1 ? 'action' : 'actions'}, most valuable first` : undefined}>
          {m.actions.length === 0
            ? <EmptyState compact tone="done" icon="check" title="Nothing to do right now" line="Cash covers the next 13 weeks, nothing is overdue and spare cash is working." />
            : (
              <ol className={c.actions}>
                {m.actions.map((a, i) => (
                  <li key={a.key} className={c[a.tone]}>
                    <span className={c.rank}>{i + 1}</span>
                    <div className={c.body}>
                      <strong>{a.title}</strong>
                      <p className="muted small">{a.line}</p>
                      <details><summary className="small">How this is worked out</summary><p className="muted small">{a.how}</p></details>
                    </div>
                    <div className={c.worth}>
                      {a.value > 0 && <span className={c.value}>{money(a.value, base)}{a.per === 'year' ? <small> a year</small> : a.key === 'dso' ? <small> freed</small> : null}</span>}
                      {a.cta && <Link className="button small" href={a.cta.href}>{a.cta.label}</Link>}
                    </div>
                  </li>
                ))}
              </ol>
            )}
        </Card>
      </div>

      <div className={s.grid2}>
        <Card title="Cash position" aside={<Link href="/dashboard/finance/treasury">Treasury</Link>}>
          {!cockpit && <MiniForecast weeks={weeks} floor={Number(overview.min_cash)} base={base} />}
          <dl className={s.kv} style={{ marginTop: cockpit ? 0 : 12 }}>
            <div><dt>Spare cash the forecast never needs</dt><dd>{money(m.idle, base)}</dd></div>
            <div><dt>Borrowing</dt><dd>{money(m.debt, base)}{m.cover !== null && <span className="muted small"> · interest covered {m.cover.toFixed(1)} times</span>}</dd></div>
            <div><dt>Invested</dt><dd>{money(m.invested, base)} <span className="muted small">at cost</span></dd></div>
          </dl>
        </Card>

        <Card title="Who owes you" aside={<Link href="/dashboard/accounting/reminders">{reminders === 'sending' ? 'Reminders are sending' : 'Automatic reminders'}</Link>}>
          {centre.late_customers.length === 0
            ? <EmptyState compact tone="done" icon="check" title="Nobody is overdue" line={`${money(Number(centre.ar_open), base)} is owed and none of it is late.`} />
            : (
              <dl className={s.kv}>
                {centre.late_customers.map((l) => (
                  <div key={`${l.party}-${l.customer_id}`}>
                    <dt>{l.party} <span className="muted small">{l.invoices} {Number(l.invoices) === 1 ? 'invoice' : 'invoices'}, {l.oldest_days} days late</span></dt>
                    <dd>{money(Number(l.amount), base)}</dd>
                  </div>
                ))}
              </dl>
            )}
          {centre.late_share !== null && <p className={s.source}>{Number(centre.late_share).toFixed(0)}% of invoices paid in the last year were paid late. Payment terms you can see, pay-now links and reminders before the due date help most.</p>}
        </Card>
      </div>

      {tier !== 'small' && (
        <div className={s.grid2}>
          <Card title="Currencies" aside={centre.fx.length ? `${centre.fx.length} besides ${base}` : undefined}>
            {centre.fx.length === 0
              ? <p className="muted" style={{ margin: 0 }}>Every invoice and bill in the last 12 months was in {base}. When you sell or buy abroad, the volume, what bank exchange markups cost and what’s hedged show here.</p>
              : (
                <dl className={s.kv}>
                  {centre.fx.map((f) => <div key={f.currency}><dt>{f.currency} <span className="muted small">{f.documents} invoices and bills</span></dt><dd>{money(Number(f.volume), base)}</dd></div>)}
                </dl>
              )}
          </Card>
          <Card title="Days to get paid and to pay" aside="Last 12 months">
            <dl className={s.kv}>
              <div><dt>Customers pay you in</dt><dd>{m.dso !== null ? `${Math.round(m.dso)} days` : '-'}</dd></div>
              <div><dt>You pay suppliers in</dt><dd>{m.dpo !== null ? `${Math.round(m.dpo)} days` : '-'}</dd></div>
              <div><dt>Gap your cash has to fund</dt><dd>{m.dso !== null && m.dpo !== null ? `${Math.round(m.dso - m.dpo)} days` : '-'}</dd></div>
            </dl>
            <p className={s.source}>The bigger the gap, the more cash growth eats. Closing it is often cheaper than borrowing.</p>
          </Card>
        </div>
      )}

      {tier === 'enterprise' && (
        <Card title="Group cash" aside={centre.group ? centre.group.name : undefined}>
          {!centre.group
            ? <EmptyState compact icon="company" title="See every company in one place" line="Put your companies in a group in Accounting to see cash across all of them here, and consolidated reports." action={{ label: 'Set up a company group', href: '/dashboard/accounting/group' }} />
            : (
              <>
                <dl className={s.kv}>
                  {centre.group.companies.map((g) => <div key={g.id}><dt>{g.name}{g.is_current && <span className="muted small"> · this company</span>}</dt><dd>{money(Number(g.cash), g.currency)}</dd></div>)}
                </dl>
                {centre.group.total_companies > centre.group.companies.length && <p className={s.source}>{centre.group.total_companies - centre.group.companies.length} more companies in the group that you don’t have access to.</p>}
              </>
            )}
        </Card>
      )}

      <section>
        <h3 className={s.cardTitle}>Everything in Finance <span>Highlighted for a {TIER_LABEL[tier].toLowerCase()}</span></h3>
        <div className={c.toolkit}>
          {TOOLKIT.flatMap((g) => g.items.map((item) => ({ ...item, group: g.group }))).map((item) => (
            <Link key={item.href} href={item.href} className={`card ${c.tool} ${item.tiers.includes(tier) ? c.fit : ''}`}>
              <span className="muted small">{item.group}</span>
              <strong>{item.name}</strong>
              <span className="muted small">{item.line}</span>
              {!item.tiers.includes(tier) && <span className={c.later}>For when you grow</span>}
            </Link>
          ))}
        </div>
      </section>
    </FinancePage>
  );
}

function MiniForecast({ weeks, floor, base }: { weeks: ReturnType<typeof forecast>; floor: number; base: string }) {
  if (!weeks.length) return null;
  const W = 520, H = 120, pad = 6;
  const values = weeks.map((w) => w.closing).concat(floor);
  const hi = Math.max(...values) * 1.05, lo = Math.min(0, ...values);
  const x = (i: number) => pad + (i / (weeks.length - 1)) * (W - pad * 2);
  const y = (v: number) => pad + (1 - (v - lo) / (hi - lo || 1)) * (H - pad * 2);
  const path = weeks.map((w, i) => `${i ? 'L' : 'M'}${x(i)},${y(w.closing)}`).join(' ');
  return (
    <svg className={c.mini} viewBox={`0 0 ${W} ${H}`} role="img" aria-label={`Closing cash for the next ${weeks.length} weeks: from ${money(weeks[0].closing, base)} to ${money(weeks[weeks.length - 1].closing, base)}, lowest ${money(Math.min(...weeks.map((w) => w.closing)), base)}`}>
      <path className={c.area} d={`${path} L${x(weeks.length - 1)},${H - pad} L${x(0)},${H - pad} Z`} />
      {floor > 0 && <line className={c.floor} x1={pad} x2={W - pad} y1={y(floor)} y2={y(floor)} />}
      <path className={c.line} d={path} />
      {weeks.map((w, i) => <circle key={w.start} cx={x(i)} cy={y(w.closing)} r={3} className={w.closing < floor ? c.lowDot : c.dot}><title>{`Week of ${shortDay(w.start)}: ${money(w.closing, base)}`}</title></circle>)}
    </svg>
  );
}

import ErrorNotice from '@/components/ErrorNotice';
import PlanLimitNote, { atPlanCap } from '@/components/PlanLimitNote';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/core.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';
import CountryRuleCheck from '@/components/CountryRuleCheck';
import CountryPackChanges from '@/components/CountryPackChanges';

export default function Countries() {
  return <AppShell><CountriesApp /></AppShell>;
}

type Pack = {
  code: string; name: string; region: string; currency: string; languages: string[];
  tax_name: string | null; tax_standard: number | null; tax_reduced: number[]; tax_note: string | null;
  fiscal_year_start: string; week_starts: number; weekend: number[]; date_format: string; phone_prefix: string | null;
  checked_on: string; active: boolean; is_home: boolean;
  tax_return_every: string | null; tax_return_due_days: number | null;
  coverage: { einvoice: boolean; payroll: boolean; tax: boolean; per_diem: boolean; tax_dates?: boolean };
};

const DAYS = ['', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const SHORT = ['', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

// Where each missing piece is set up
const COVER: { key: keyof Pack['coverage']; label: string; href: string }[] = [
  { key: 'tax', label: 'Tax rules', href: '/dashboard/accounting/tax-engine' },
  { key: 'einvoice', label: 'E-invoicing', href: '/dashboard/accounting/e-invoicing' },
  { key: 'payroll', label: 'Payroll rules', href: '/dashboard/hr/payroll-rules' },
  { key: 'per_diem', label: 'Per diems', href: '/dashboard/travel/policy' },
  { key: 'tax_dates', label: 'Tax return dates', href: '/dashboard/governance/dates' }
];
const EVERY: Record<string, string> = { month: 'Monthly', two_months: 'Every two months', quarter: 'Quarterly', year: 'Yearly' };

const yearStart = (mmdd: string) => {
  const [m, d] = mmdd.split('-').map(Number);
  return `${d} ${MONTHS[m - 1]}`;
};
const rate = (pack: Pack) => {
  if (!pack.tax_name) return 'None';
  if (pack.tax_standard === null) return `${pack.tax_name}, set locally`;
  const reduced = pack.tax_reduced.filter((n) => Number(n) > 0);
  return `${pack.tax_name} ${Number(pack.tax_standard)}%${reduced.length ? ` (also ${reduced.map(Number).join('%, ')}%)` : ''}`;
};

function CountriesApp() {
  const account = useAccount();
  const canChange = !!account?.isManager;
  const [packs, setPacks] = useState<Pack[] | null>(null);
  const [plan, setPlan] = useState<{ plan: string; countries_limit: number | null } | null>(null);
  const [error, setError] = useState('');
  const [region, setRegion] = useState('mine');
  const [search, setSearch] = useState('');
  const { busy, run } = useSubmit();

  const load = () => Promise.all([
    rpc<Pack[]>('core', 'country_packs_for'),
    rpc<{ plan: string; countries_limit: number | null }>('core', 'country_plan_for').catch(() => null)
  ])
    .then(([rows, planInfo]) => { setPacks(rows || []); setPlan(planInfo); setError(''); })
    .catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const change = (pack: Pack, active: boolean, home = false) => run(async () => {
    try {
      await rpc('core', 'set_country', { p_country: pack.code, p_active: active, p_home: home });
      toast.success(active ? (home ? `${pack.name} is your home country` : `${pack.name} added`) : `${pack.name} removed`);
      await load();
    } catch (err: any) { toast.error('Couldn’t change countries', { detail: err.message }); }
  });

  const addDates = () => run(async () => {
    try {
      const added = await rpc<number>('core', 'add_tax_dates', { p_count: 4 });
      toast.success(added ? `${added} tax return dates added` : 'Your tax return dates are already up to date', { detail: added ? 'They are on Governance > Key dates, with a reminder 14 days before each one.' : undefined });
      await load();
    } catch (err: any) { toast.error('Couldn’t add tax dates', { detail: err.message }); }
  });

  const mine = (packs || []).filter((p) => p.active);
  const countryCapped = atPlanCap(plan?.plan, mine.length, plan?.countries_limit);
  const regions = Array.from(new Set((packs || []).map((p) => p.region)));
  const view = (packs || [])
    .filter((p) => (region === 'mine' ? p.active : region === 'all' || p.region === region))
    .filter((p) => !search || `${p.name} ${p.code} ${p.currency}`.toLowerCase().includes(search.toLowerCase()));
  const gaps = mine.reduce((n, p) => n + COVER.filter((c) => !p.coverage[c.key]).length, 0);

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Countries</h1>
          <p className="muted">The local rules for each country you trade in: currency, sales tax, fiscal year, working week and date format. Every app reads them, and each card shows what is still to set up there.</p>
        </div>
      </div>

      {error && <ErrorNotice title="Countries didn’t load" message={error} onRetry={load} />}
      {!packs && !error && <div className="stack" role="status" aria-label="Loading countries"><SkeletonStats count={3} /><div className="card"><SkeletonTable rows={4} /></div></div>}

      {packs && (
        <>
          <div className="stats">
            <div className="card"><span className="stat-label">Countries you trade in</span><span className="stat-value">{mine.length}</span><span className="muted">{mine.find((p) => p.is_home)?.name ? `Home: ${mine.find((p) => p.is_home)?.name}` : 'No home country set'}</span></div>
            <div className="card"><span className="stat-label">Still to set up</span><span className="stat-value">{gaps}</span><span className="muted">Tax, e-invoicing, payroll or per diems</span></div>
            <div className="card"><span className="stat-label">Countries with a pack</span><span className="stat-value">{packs.length}</span><span className="muted">More are added each release</span></div>
          </div>
          {plan && <PlanLimitNote plan={plan.plan} used={mine.length} limit={plan.countries_limit} thing="countries" />}

          <CountryPackChanges variant="section" reloadKey={packs} />

          <CountryRuleCheck reloadKey={packs} />

          {canChange && mine.some((p) => p.tax_return_every) && (
            <div className="card">
              <div className={styles.head}>
                <div>
                  <h2>Tax filing calendar</h2>
                  <p className="muted small">Put the next four sales tax returns for every country you trade in onto Key dates, with a reminder 14 days before each one. Run it again any time; it never adds a date twice.</p>
                </div>
                <button className="primary" disabled={busy} onClick={addDates}>Add tax return dates</button>
              </div>
            </div>
          )}

          <div className={styles.filters}>
            <label className="sr-only" htmlFor="country-search">Find a country</label>
            <input id="country-search" type="search" placeholder="Find a country or currency" value={search} onChange={(e) => setSearch(e.target.value)} />
            <div className={styles.chips} role="group" aria-label="Region">
              {[['mine', `Mine (${mine.length})`], ['all', 'All'], ...regions.map((r) => [r, r])].map(([id, label]) => (
                <button key={id} type="button" className={`small ${region === id ? 'primary' : 'ghost'}`} aria-pressed={region === id} onClick={() => setRegion(id)}>{label}</button>
              ))}
            </div>
          </div>
          <p className="sr-only" role="status" aria-live="polite">{`${view.length} ${view.length === 1 ? 'country' : 'countries'} shown`}</p>

          {view.length === 0 ? (
            <div className="card">
              <EmptyState icon="governance" title={region === 'mine' ? 'No countries added yet' : 'No country matches'}
                line={region === 'mine' ? 'Add the countries you sell in or employ people in. Start with your home country.' : 'Try another name, code or currency.'}
                action={region === 'mine' ? { label: 'Show all countries', onClick: () => setRegion('all') } : undefined} />
            </div>
          ) : (
            <div className={styles.grid}>
              {view.map((pack) => (
                <article key={pack.code} className={`card ${styles.pack}`}>
                  <div className={styles.packHead}>
                    <strong>{pack.name}</strong>
                    <span className={styles.code}>{pack.code} · {pack.currency}</span>
                  </div>
                  {pack.is_home && <span className="badge approved">Home country</span>}
                  <dl className={styles.facts}>
                    <dt>Sales tax</dt><dd>{rate(pack)}</dd>
                    {pack.tax_return_every && <><dt>Tax returns</dt><dd>{EVERY[pack.tax_return_every]}, due {pack.tax_return_due_days} days after the period</dd></>}
                    <dt>Fiscal year</dt><dd>Starts {yearStart(pack.fiscal_year_start)}</dd>
                    <dt>Week</dt><dd>Starts {DAYS[pack.week_starts]}, weekend {pack.weekend.map((d) => SHORT[d]).join(' and ')}</dd>
                    <dt>Dates</dt><dd>{pack.date_format}</dd>
                    <dt>Languages</dt><dd>{pack.languages.join(', ').toUpperCase()}</dd>
                    {pack.phone_prefix && <><dt>Phone</dt><dd>{pack.phone_prefix}</dd></>}
                  </dl>
                  {pack.tax_note && <p className="small muted">{pack.tax_note}</p>}
                  {pack.active && (
                    <div className={styles.coverage} aria-label="Set up in each app">
                      {COVER.map((c) => pack.coverage[c.key]
                        ? <span key={c.key} className={styles.on}><Icon name="check" size={12} /> {c.label}</span>
                        : <Link key={c.key} href={c.href} className={styles.off} title={`Set up ${c.label.toLowerCase()} for ${pack.name}`}>Set up {c.label.toLowerCase()}</Link>)}
                    </div>
                  )}
                  <p className="muted small">Rates checked {formatDate(pack.checked_on)}. Confirm with your adviser before you file.</p>
                  {canChange && (
                    <div className={styles.actions}>
                      {!pack.active && <button className="small primary" disabled={busy || countryCapped} title={countryCapped ? 'Free plan: upgrade to add more countries' : undefined} onClick={() => change(pack, true, mine.length === 0)}>{mine.length === 0 ? 'Add as home country' : 'Add country'}</button>}
                      {pack.active && !pack.is_home && <button className="small" disabled={busy} onClick={() => change(pack, true, true)}>Make home</button>}
                      {pack.active && <button className="small ghost" disabled={busy} onClick={async () => (await confirmDialog(`Remove ${pack.name}? Its tax and payroll rules stop applying to new records.`)) && change(pack, false)}>Remove</button>}
                    </div>
                  )}
                </article>
              ))}
            </div>
          )}
          {!canChange && <p className="muted small">Only owners and admins can add or remove countries.</p>}
        </>
      )}
    </div>
  );
}

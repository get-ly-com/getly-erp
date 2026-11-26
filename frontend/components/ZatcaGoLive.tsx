import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { celebrate } from '@/components/Celebrate';
import { api, formatDate } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import e from '@/styles/einvoice.module.css';

// "Saudi go-live" tab on the E-invoicing page (migrations 1075-1076): takes a Saudi company through ZATCA Phase 2
// (integration) without a developer. A readiness check with live counts (einvoice.zatca_readiness), which wave and
// deadline apply from its revenue, then a guided run over the existing onboarding (/api/einvoice/onboard): practise in
// ZATCA's simulation, a test run of one standard and one simplified invoice (/api/einvoice/test-run), then production.
// The interface is English; the Arabic seller name is checked because ZATCA's invoice output needs it.

type Msg = { code: string; message: string; plain: string };
type Wave = { wave: number; threshold: number; years: string[]; start?: string; deadline: string | null; source?: string; confidence?: string };
type Profile = Record<string, any> & {
  environment: 'developer' | 'simulation' | 'production'; status: 'not_started' | 'compliance' | 'checks_passed' | 'active';
  vat_ok: boolean; cr_ok: boolean; address_ok: boolean; additional_ok: boolean; arabic_ok: boolean;
  has_compliance_cert: boolean; has_production_cert: boolean; compliance_checks: any[] | null; cert_expires_at: string | null;
};
type TestDoc = { id: string; number: string; flow: string; status: string; zatca_status: string | null; warnings: Msg[]; errors: Msg[]; created_at: string };
type Readiness = {
  company: string; is_demo: boolean; base_currency: string; profile: Profile | null;
  go_live: { revenue: Record<string, number>; notified_wave: number | null; notified_deadline: string | null };
  books_revenue: Record<string, number>; revenue: Record<string, number>; wave: Wave | null; waves: Wave[];
  rules: { reporting_hours: number; penalties: string[]; notice_months?: number; sources?: { url: string; checked?: string }[] };
  invoices: { checked: number; failing: number; failing_unsent: number; reasons: { reason: string; count: number }[];
    examples: { id: string; number: string; customer: string; problems: string[] }[] };
  customers: { invoiced: number; business: number; missing: number; list: { id: string; name: string; problems: string[] }[] };
  documents: { total: number; cleared: number; reported: number; rejected: number; failed: number; late: number; tests: number; last_test: TestDoc[] | null };
};
type Item = { ok: boolean | null; label: string; line: string; fix?: 'setup' | 'details' };

const YEARS = ['2022', '2023', '2024', '2025'];
const SAR = (n: number) => `SAR ${Math.round(n).toLocaleString('en-US')}`;
const daysTo = (iso: string) => Math.ceil((new Date(`${iso.slice(0, 10)}T23:59:59+03:00`).getTime() - Date.now()) / 864e5);
const ENV_LABEL: Record<string, string> = { developer: 'developer sandbox', simulation: 'simulation', production: 'production' };
// Fields save_profile takes; switching environment sends them back unchanged so nothing is lost
const PROFILE_KEYS = ['seller_name', 'seller_name_ar', 'vat_number', 'seller_id', 'seller_id_scheme', 'street', 'street_ar', 'building', 'plot',
  'district', 'district_ar', 'city', 'city_ar', 'postal_code', 'region', 'branch_name', 'industry', 'location', 'invoice_types', 'start_date'];

export default function ZatcaGoLive({ isManager, goTab }: { isManager: boolean; goTab: (tab: 'setup' | 'details') => void }) {
  const [data, setData] = useState<Readiness | null>(null);
  const [error, setError] = useState('');
  const [revenueOpen, setRevenueOpen] = useState(false);

  const load = useCallback(async () => {
    try { setData(await rpc<Readiness>('einvoice', 'zatca_readiness')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  if (error) return <section className="card"><ErrorNotice message={error} /><button onClick={load}>Try again</button></section>;
  if (!data) return <div className="stack"><SkeletonStats count={3} /><SkeletonTable rows={6} columns={3} /></div>;

  const p = data.profile;
  const deadline = data.go_live.notified_deadline || data.wave?.deadline || data.wave?.start || null;
  const waveNo = data.go_live.notified_wave || data.wave?.wave || null;
  const expiresIn = p?.cert_expires_at ? daysTo(p.cert_expires_at) : null;
  const inv = data.invoices;
  const cust = data.customers;

  const items: Item[] = [
    { ok: !!p?.vat_ok, label: 'VAT number', line: p?.vat_number ? (p.vat_ok ? `VAT ${p.vat_number}` : `${p.vat_number} isn’t valid: 15 digits, starting and ending with 3`) : 'Add your 15-digit VAT number', fix: 'setup' },
    { ok: !!p?.cr_ok, label: 'Commercial registration (CR)', line: p?.seller_id ? (p.cr_ok ? `${p.seller_id_scheme === 'CRN' ? 'CR' : p.seller_id_scheme} ${p.seller_id}` : `${p.seller_id} isn’t a 10-digit CR number`) : 'Add your CR number (or the licence ZATCA has for you)', fix: 'setup' },
    { ok: !!p?.address_ok && !!p?.additional_ok, label: 'National address', line: p ? (p.address_ok ? `${p.building} ${p.street}, ${p.district}, ${p.city} ${p.postal_code}${p.additional_ok ? '' : ' (the additional number should be 4 digits)'}` : 'Needs a street, a 4-digit building number, district, city and 5-digit postal code, as on your Saudi national address') : 'Add your national address', fix: 'setup' },
    { ok: !!p?.arabic_ok, label: 'Arabic seller name on invoices', line: p?.arabic_ok ? `${p.seller_name_ar} prints on every e-invoice` : 'ZATCA needs your legal name in Arabic on the invoice. Type it once; the screens stay in English.', fix: 'setup' },
    { ok: cust.missing === 0 ? (cust.business > 0 ? true : null) : false, label: 'Business customers', line: cust.business === 0 ? `None of the ${cust.invoiced} customers invoiced this year has a VAT number yet. Business customers need one (and an address) for standard invoices.` : cust.missing ? `${cust.missing} of ${cust.business} business customers are missing a VAT number, ID or a full address for standard invoices` : `All ${cust.business} business customers have a VAT number and full address`, fix: 'details' },
    { ok: inv.checked === 0 ? null : inv.failing === 0, label: 'Invoices from the last 90 days', line: inv.checked === 0 ? 'No invoices in the last 90 days to test' : inv.failing ? `${inv.failing} of ${inv.checked} would fail ZATCA’s checks today` : `All ${inv.checked} would pass ZATCA’s checks today`, fix: 'details' },
    { ok: !!p?.egs_serial, label: 'Invoicing unit (EGS)', line: p?.egs_serial ? `1 unit: ${p.branch_name || 'Main branch'} (${ENV_LABEL[p.environment]}). Every branch and till issues through this unit.` : 'Made for you in step 2 below' },
    { ok: p?.status === 'active' && p.environment === 'production' && (expiresIn === null || expiresIn > 30), label: 'Production certificate', line: !p || p.status !== 'active' ? 'Not issued yet' : p.environment !== 'production' ? `Issued for the ${ENV_LABEL[p.environment]} only. Production comes last.` : expiresIn !== null ? (expiresIn > 30 ? `Valid until ${formatDate(p.cert_expires_at!)} (${expiresIn} days)` : `Expires ${formatDate(p.cert_expires_at!)}: renew it now by running the production steps again with a new one-time password`) : 'Issued' }
  ];
  const ready = items.filter((i) => i.ok).length;

  return (
    <div className="stack">
      <section className="card">
        <h3 className={e.title}>Your ZATCA Phase 2 deadline {isManager && <button className="small ghost" onClick={() => setRevenueOpen(true)}>Revenue and notification</button>}</h3>
        {waveNo && deadline ? (
          <>
            <p><strong>Wave {waveNo}</strong>: connect to ZATCA by <strong>{formatDate(deadline)}</strong>{' '}
              <span className={`badge ${daysTo(deadline) < 0 ? 'failed' : daysTo(deadline) < 90 ? 'pending' : 'info'}`}>{daysTo(deadline) < 0 ? 'Passed' : `${daysTo(deadline)} days left`}</span></p>
            <p className="muted small">{data.go_live.notified_wave ? 'From the notification ZATCA sent you.' : `Your VAT-taxable revenue was over ${SAR(data.wave!.threshold)} in ${data.wave!.years.filter((y) => (data.revenue[y] || 0) > data.wave!.threshold).join(' or ')}. ZATCA confirms the wave by notice at least ${data.rules.notice_months || 6} months ahead; enter the notice here when it comes.`}</p>
          </>
        ) : (
          <p className="muted">{Object.keys(data.revenue).length === 0 ? 'Enter your VAT-taxable revenue for past years to see which wave you are in.' : 'Your revenue so far is below every wave ZATCA has announced. ZATCA keeps announcing smaller waves, so check back, or enter the wave from ZATCA’s notification.'}</p>
        )}
        <div className="table-wrap">
          <table>
            <thead><tr><th>Wave</th><th>VAT-taxable revenue over</th><th>In</th><th>Connect by</th></tr></thead>
            <tbody>{data.waves.filter((w) => w.wave === waveNo || daysTo(w.deadline || w.start || '2000-01-01') > -400).map((w) => (
              <tr key={w.wave} className={w.wave === waveNo ? e.picked : undefined}>
                <td>{w.wave}{w.wave === waveNo && <span className="badge info">You</span>}</td><td>{SAR(w.threshold)}</td><td>{w.years.join(' or ')}</td><td>{w.deadline ? formatDate(w.deadline) : w.start ? `From ${formatDate(w.start)}` : ''}</td>
              </tr>))}</tbody>
          </table>
        </div>
        <p className="muted small">Revenue used: {YEARS.map((y) => `${y} ${data.revenue[y] !== undefined ? SAR(data.revenue[y]) : 'not known'}${data.go_live.revenue[y] !== undefined ? ' (entered)' : data.books_revenue[y] !== undefined ? ' (from Get-ly)' : ''}`).join(' · ')}</p>
      </section>

      <section className="card">
        <h3 className={e.title}>Readiness <span className="muted small">{ready} of {items.length} ready</span></h3>
        <ul className={e.checks}>
          {items.map((i) => (
            <li key={i.label}>
              <span className={`badge ${i.ok ? 'active' : i.ok === null ? 'info' : 'pending'}`}>{i.ok ? 'Ready' : i.ok === null ? 'Check' : 'To do'}</span>
              <strong>{i.label}</strong><span className="muted">{i.line}</span>
              {!i.ok && i.fix && <button className="small ghost" onClick={() => goTab(i.fix!)}>Fix</button>}
            </li>
          ))}
        </ul>
        {inv.reasons.length > 0 && (
          <div className={e.sub}>
            <p className="small"><strong>Why invoices would fail</strong></p>
            <ul className="small">{inv.reasons.map((r) => <li key={r.reason}>{r.reason} <span className="muted">({r.count})</span></li>)}</ul>
            <p className="muted small">For example: {inv.examples.slice(0, 5).map((x) => `${x.number} (${x.customer || 'no customer'})`).join(', ')}</p>
          </div>
        )}
        {cust.list.length > 0 && (
          <details className={e.sub}>
            <summary className="small">Customers to fix ({cust.missing})</summary>
            <ul className="small">{cust.list.map((c) => <li key={c.id}><strong>{c.name}</strong>: <span className="muted">{c.problems.join('; ')}</span></li>)}</ul>
          </details>
        )}
      </section>

      {data.is_demo ? <p className="notice">This is the demo company, so it never connects to ZATCA. Use a real company to go live.</p>
        : <Guide data={data} isManager={isManager} reload={load} goTab={goTab} />}

      <section className="card">
        <h3 className={e.title}>The rules in short</h3>
        <ul className="small">
          <li><strong>Standard tax invoices (B2B)</strong> go to ZATCA for clearance first. Only the cleared invoice may be given to the customer.</li>
          <li><strong>Simplified invoices (B2C)</strong> are given to the customer straight away and reported to ZATCA within {data.rules.reporting_hours} hours. Get-ly sends them at once and retries automatically.{data.documents.late > 0 && <strong> {data.documents.late} are late now.</strong>}</li>
          <li>Each invoice carries a QR code, a digital stamp, and the hash of the one before it, so the chain can’t be broken. Never delete or re-number an issued e-invoice; correct it with a credit or debit note.</li>
          <li>The production certificate (CSID) has an expiry date. Renew it before then with a new one-time password from Fatoora.</li>
          {data.rules.penalties.length > 0 && <li>Penalties: {data.rules.penalties.join('; ')}.</li>}
        </ul>
        {data.rules.sources && data.rules.sources.length > 0 && <p className="muted small">Sources: {data.rules.sources.map((s, i) => <span key={s.url}>{i > 0 && ', '}<a href={s.url} target="_blank" rel="noreferrer">{s.url.replace(/^https?:\/\//, '').replace(/\/$/, '')}</a></span>)}</p>}
      </section>

      {revenueOpen && <RevenueModal data={data} onClose={() => setRevenueOpen(false)} onSaved={() => { setRevenueOpen(false); load(); }} />}
    </div>
  );
}

// ---------- The guided go-live ----------

function Guide({ data, isManager, reload, goTab }: { data: Readiness; isManager: boolean; reload: () => Promise<void>; goTab: (tab: 'setup' | 'details') => void }) {
  const p = data.profile;
  const [otp, setOtp] = useState(p?.environment === 'developer' ? '123345' : '');
  const [running, setRunning] = useState<string | null>(null);
  const [checks, setChecks] = useState<any[] | null>(p?.compliance_checks || null);
  const [test, setTest] = useState<{ passed: boolean; results: any[] } | null>(null);
  const [confirmProd, setConfirmProd] = useState(false);
  useEffect(() => { setOtp(p?.environment === 'developer' ? '123345' : ''); }, [p?.environment]);
  useEffect(() => { setChecks(p?.compliance_checks || null); }, [p?.compliance_checks]);

  if (!p) return (
    <section className="card">
      <h3 className={e.title}>Go live in four steps</h3>
      <p>First, add your company as registered with ZATCA: legal name in English and Arabic, VAT and CR numbers, and national address.</p>
      {isManager ? <div><button className="primary" onClick={() => goTab('setup')}>Add company details</button></div> : <p className="muted small">An owner or admin does this.</p>}
    </section>
  );

  const env = p.environment;
  const lastTests = data.documents.last_test || [];
  const testPassed = test ? test.passed : lastTests.length > 0 && lastTests.every((t) => t.status === 'cleared' || t.status === 'reported');
  const live = env === 'production' && p.status === 'active';
  // 1 details, 2 connect, 3 checks + production certificate, 4 test run, 5 production
  const at = live ? 5 : p.status === 'active' ? (testPassed ? 5 : 4) : p.status === 'checks_passed' ? 3 : p.status === 'compliance' ? 3 : 2;

  const step = async (name: 'compliance' | 'checks' | 'production') => {
    setRunning(name);
    try {
      const tenant = await currentTenantId();
      const r = await api.post('/api/einvoice/onboard', { tenant, step: name, otp });
      if (name === 'compliance') toast.success('Connected to Fatoora', { detail: 'ZATCA issued a compliance certificate. Next, the checks.' });
      else if (name === 'checks') {
        setChecks(r.results);
        if (r.status === 'checks_passed') toast.success('All checks passed'); else toast.error('Some checks failed', { detail: 'See the list.' });
      } else { toast.success('Certificate issued', { detail: env === 'production' ? 'You are live with ZATCA.' : 'Now do the test run.' }); if (env === 'production') celebrate(); }
      await reload();
    } catch (err: any) { toast.error('That step didn’t work', { detail: err.message }); } finally { setRunning(null); }
  };
  const runTest = async () => {
    setRunning('test');
    try {
      const tenant = await currentTenantId();
      const r = await api.post('/api/einvoice/test-run', { tenant });
      setTest(r);
      if (r.passed) toast.success('Test run passed', { detail: 'ZATCA cleared the standard invoice and accepted the simplified one.' });
      else toast.error('Test run found problems', { detail: 'See what ZATCA said below.' });
      await reload();
    } catch (err: any) { toast.error('Test run didn’t work', { detail: err.message }); } finally { setRunning(null); }
  };
  const switchTo = async (next: 'simulation' | 'production') => {
    setRunning(`switch-${next}`);
    try {
      const form: Record<string, unknown> = { environment: next };
      for (const k of PROFILE_KEYS) form[k] = p[k] ?? '';
      await rpc('einvoice', 'save_profile', { p_data: form });
      toast.success(`Switched to ${ENV_LABEL[next]}`, { detail: 'Now get a one-time password from Fatoora for it.' });
      setTest(null); setChecks(null); setConfirmProd(false);
      await reload();
    } catch (err: any) { toast.error('Not switched', { detail: err.message }); } finally { setRunning(null); }
  };

  const cls = (i: number) => `${e.step} ${i < at ? e.done : i === at ? e.current : ''}`;
  const dot = (i: number) => <span className={e.dot}>{i < at ? '✓' : i}</span>;
  const portal = env === 'simulation' ? 'the Fatoora simulation portal' : 'the Fatoora portal';
  const otpForm = (label: string) => (
    <form className={e.row} onSubmit={(ev: FormEvent) => { ev.preventDefault(); step('compliance'); }}>
      <label>One-time password<input className={e.otp} inputMode="numeric" pattern="[0-9]{6}" maxLength={6} required value={otp} onChange={(ev) => setOtp(ev.target.value.replace(/\D/g, ''))} /></label>
      <button className="primary" disabled={!!running}>{running === 'compliance' ? 'Asking ZATCA…' : label}</button>
    </form>
  );

  return (
    <section className="card">
      <h3 className={e.title}>Go live step by step <span className="muted small">Now on ZATCA’s {ENV_LABEL[env]}. {env === 'production' ? 'Everything here counts for tax.' : 'Nothing here counts for tax.'}</span></h3>
      <ol className={e.steps}>
        <li className={cls(1)}>{dot(1)}
          <div className={e.stepBody}>
            <h3>Your details match ZATCA’s records</h3>
            <p className="muted">Fix anything marked “To do” above. Your VAT number, CR number and national address must match what ZATCA holds exactly, or onboarding fails.</p>
          </div>
        </li>
        <li className={cls(2)}>{dot(2)}
          <div className={e.stepBody}>
            <h3>Practise first: connect to the {env === 'production' ? 'production portal' : ENV_LABEL[env]}</h3>
            {env === 'developer' && <p className="muted">You’re on the developer sandbox. It needs no ZATCA account and its one-time password is always 123345. When you have access to Fatoora, switch to simulation to practise with your own VAT number.</p>}
            {env === 'simulation' && <p className="muted">Sign in to {portal} with your ZATCA account, choose <em>Onboard new solution unit/device</em>, ask for 1 one-time password, and type it here within an hour.</p>}
            {env === 'production' && <p className="muted">Sign in to fatoora.zatca.gov.sa, choose <em>Onboard new solution unit/device</em>, generate 1 one-time password, and type it here within an hour.</p>}
            {isManager && at === 2 && otpForm('Connect')}
            {isManager && env === 'developer' && p.status !== 'not_started' && <div><button className="small" disabled={!!running} onClick={() => switchTo('simulation')}>{running === 'switch-simulation' ? 'Switching…' : 'Switch to simulation'}</button></div>}
          </div>
        </li>
        <li className={cls(3)}>{dot(3)}
          <div className={e.stepBody}>
            <h3>ZATCA checks sample documents, then issues the certificate</h3>
            <p className="muted">Get-ly sends ZATCA a sample invoice, credit note and debit note for each kind you issue. When they pass, ZATCA issues the certificate that signs your invoices.</p>
            {isManager && at === 3 && (
              <div className={e.row}>
                {p.status === 'compliance' && <button className="primary" disabled={!!running} onClick={() => step('checks')}>{running === 'checks' ? 'Checking…' : checks ? 'Run the checks again' : 'Run the checks'}</button>}
                {p.status === 'checks_passed' && <button className="primary" disabled={!!running} onClick={() => step('production')}>{running === 'production' ? 'Asking ZATCA…' : 'Get the certificate'}</button>}
              </div>
            )}
            {checks && checks.length > 0 && at <= 3 && (
              <ul className={e.checks}>{checks.map((c: any) => (
                <li key={c.label}><span className={`badge ${c.ok ? 'approved' : 'failed'}`}>{c.ok ? 'Passed' : 'Failed'}</span> {c.label}
                  {!c.ok && c.errors?.[0] && <span className="muted small">{c.errors[0].plain} ({c.errors[0].code})</span>}</li>))}
              </ul>
            )}
          </div>
        </li>
        <li className={cls(4)}>{dot(4)}
          <div className={e.stepBody}>
            <h3>Test run</h3>
            <p className="muted">Sends one standard invoice (to a test business customer) and one simplified invoice (to a walk-in customer) to ZATCA’s {env === 'production' ? 'simulation' : ENV_LABEL[env]}, signed exactly as your real ones will be, and shows what ZATCA says.</p>
            {isManager && env !== 'production' && p.status === 'active' && <div><button className={at === 4 ? 'primary' : ''} disabled={!!running} onClick={runTest}>{running === 'test' ? 'Sending to ZATCA…' : testPassed ? 'Run it again' : 'Run the test'}</button></div>}
            <TestResults results={test?.results || lastTests.map((t) => ({ label: t.flow === 'clearance' ? 'Standard invoice (B2B, cleared by ZATCA)' : 'Simplified invoice (B2C, reported to ZATCA)', number: t.number, status: t.status, warnings: t.warnings, errors: t.errors }))} />
          </div>
        </li>
        <li className={cls(5)}>{dot(5)}
          <div className={e.stepBody}>
            <h3>Go live on production</h3>
            {live ? <p>You’re live. Every invoice you send from Get-ly is cleared or reported to ZATCA.{p.cert_expires_at ? ` The certificate is valid until ${formatDate(p.cert_expires_at)}.` : ''}</p> : (
              <>
                <p className="muted">When the test run passes in simulation, switch to production and repeat steps 2 and 3 with a one-time password from the real Fatoora portal. Do it before your deadline; invoices from then on count for tax.</p>
                {isManager && env !== 'production' && at === 5 && (env === 'simulation'
                  ? <div><button className="primary" disabled={!!running} onClick={() => setConfirmProd(true)}>Switch to production</button></div>
                  : <p className="muted small">Practise in simulation with your own VAT number before switching to production.</p>)}
                {isManager && env === 'production' && p.status !== 'active' && <p className="small">Now on production: do step 2 with a one-time password from fatoora.zatca.gov.sa, then step 3.</p>}
              </>
            )}
          </div>
        </li>
      </ol>
      {confirmProd && (
        <Modal title="Switch to ZATCA production?" onClose={() => setConfirmProd(false)}>
          <p>From now on every e-invoice Get-ly issues for {data.company} is legally cleared or reported to ZATCA. You’ll need a one-time password from fatoora.zatca.gov.sa to finish. The practice invoice chain from simulation is not carried over.</p>
          <div className="form-actions">
            <button className="primary" disabled={!!running} onClick={() => switchTo('production')}>{running === 'switch-production' ? 'Switching…' : 'Switch to production'}</button>
            <button onClick={() => setConfirmProd(false)}>Not yet</button>
          </div>
        </Modal>
      )}
    </section>
  );
}

function TestResults({ results }: { results: { label: string; number: string; status: string; warnings?: Msg[]; errors?: Msg[] }[] }) {
  if (!results.length) return null;
  return (
    <ul className={e.messages}>
      {results.map((r) => {
        const good = r.status === 'cleared' || r.status === 'reported';
        return (
          <li key={r.number} className={`${e.message} ${good ? '' : e.error}`}>
            <div><span className={`badge ${good ? 'approved' : 'failed'}`}>{good ? (r.status === 'cleared' ? 'Cleared' : 'Reported') : r.status === 'failed' ? 'Not sent' : 'Rejected'}</span> <strong>{r.label}</strong> <span className="muted small">{r.number}</span></div>
            {(r.errors || []).map((m, i) => <div key={`e${i}`}>{m.plain} <code>{m.code}: {m.message}</code></div>)}
            {(r.warnings || []).length > 0 && <div className="muted small">{r.warnings!.length} warning{r.warnings!.length === 1 ? '' : 's'} from ZATCA (accepted anyway): {r.warnings!.slice(0, 3).map((m) => m.plain).join(' ')}</div>}
          </li>
        );
      })}
    </ul>
  );
}

function RevenueModal({ data, onClose, onSaved }: { data: Readiness; onClose: () => void; onSaved: () => void }) {
  const [rev, setRev] = useState<Record<string, string>>(() => Object.fromEntries(YEARS.map((y) => [y, data.go_live.revenue[y] !== undefined ? String(data.go_live.revenue[y]) : ''])));
  const [wave, setWave] = useState(data.go_live.notified_wave ? String(data.go_live.notified_wave) : '');
  const [deadline, setDeadline] = useState(data.go_live.notified_deadline || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (ev: FormEvent) => {
    ev.preventDefault();
    run(async () => {
      try {
        await rpc('einvoice', 'zatca_save_go_live', { p_data: { revenue: rev, notified_wave: wave, notified_deadline: deadline } });
        toast.success('Saved'); onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Revenue and ZATCA notification" onClose={onClose}>
      <form onSubmit={submit}>
        <fieldset className="form-grid" disabled={busy}>
          <p className={e.legend}>VAT-taxable revenue in riyals (leave blank to use Get-ly’s figure)</p>
          {YEARS.map((y) => (
            <label key={y}>{y}
              <input inputMode="decimal" value={rev[y]} placeholder={data.books_revenue[y] !== undefined ? `Get-ly: ${data.books_revenue[y]}` : 'Not in Get-ly'} onChange={(ev) => setRev((r) => ({ ...r, [y]: ev.target.value.replace(/[^0-9.]/g, '') }))} />
            </label>
          ))}
          <p className={e.legend}>From ZATCA’s notification, if you have one</p>
          <label>Wave<input inputMode="numeric" value={wave} onChange={(ev) => setWave(ev.target.value.replace(/\D/g, ''))} /></label>
          <label>Connect by<input type="date" value={deadline} onChange={(ev) => setDeadline(ev.target.value)} /></label>
        </fieldset>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

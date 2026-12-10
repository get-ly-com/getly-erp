import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { PersonCell, fullName } from '@/components/HrForms';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, today } from '@/lib/api';
import { csvRecords, downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import { COUNTRIES, RULE_SOURCES, cash, getPath, setPath } from '@/lib/people';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/people.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function PayrollRules() {
  return <AppShell><RulesApp /></AppShell>;
}

type Field = { path: string; label: string; suffix?: string; hint?: string };

// The editable numbers in each country's pack. Lists (steps, bands, brackets) have their own editors.
const FIELDS: Record<string, { title: string; fields: Field[] }[]> = {
  SA: [
    { title: 'GOSI for Saudi employees', fields: [
      { path: 'gosi.legacy_employee', label: 'Annuities, employee', suffix: '%', hint: 'Joined GOSI before 3 July 2024' },
      { path: 'gosi.legacy_employer', label: 'Annuities, employer', suffix: '%', hint: 'Joined GOSI before 3 July 2024' },
      { path: 'gosi.saned_employee', label: 'SANED, employee', suffix: '%' },
      { path: 'gosi.saned_employer', label: 'SANED, employer', suffix: '%' },
      { path: 'gosi.hazard_employer', label: 'Occupational hazards, employer', suffix: '%' }
    ] },
    { title: 'GOSI for non-Saudi employees', fields: [
      { path: 'gosi.non_national_hazard_employer', label: 'Occupational hazards, employer', suffix: '%' }
    ] },
    { title: 'Contribution wage (basic plus housing)', fields: [
      { path: 'gosi.min_wage', label: 'Lowest wage counted', suffix: 'SAR', hint: 'From secondary sources. Check it.' },
      { path: 'gosi.max_wage', label: 'Highest wage counted', suffix: 'SAR' }
    ] },
    { title: 'End of service (Labour Law article 84)', fields: [
      { path: 'gratuity.first_years', label: 'Years at the first rate' },
      { path: 'gratuity.first_months_per_year', label: 'Months of wage a year, at first' },
      { path: 'gratuity.later_months_per_year', label: 'Months of wage a year, after' }
    ] }
  ],
  AE: [
    { title: 'GPSSA pension for UAE nationals', fields: [
      { path: 'gpssa.employee', label: 'Employee', suffix: '%' },
      { path: 'gpssa.employer', label: 'Employer', suffix: '%', hint: 'Private sector share when the government adds 2.5%' },
      { path: 'gpssa.min_wage', label: 'Lowest wage counted', suffix: 'AED' },
      { path: 'gpssa.max_wage', label: 'Highest wage counted', suffix: 'AED' }
    ] },
    { title: 'End of service gratuity (basic wage only)', fields: [
      { path: 'gratuity.first_years', label: 'Years at the first rate' },
      { path: 'gratuity.days_first', label: 'Days a year, at first' },
      { path: 'gratuity.days_later', label: 'Days a year, after' },
      { path: 'gratuity.cap_months', label: 'Most it can be, in months of wage' },
      { path: 'gratuity.min_years', label: 'Years before it is due' }
    ] }
  ],
  GB: [
    { title: 'National Insurance, category A (monthly)', fields: [
      { path: 'ni.primary_threshold', label: 'Primary threshold', suffix: 'GBP' },
      { path: 'ni.upper_earnings_limit', label: 'Upper earnings limit', suffix: 'GBP' },
      { path: 'ni.secondary_threshold', label: 'Secondary threshold', suffix: 'GBP' },
      { path: 'ni.employee_main', label: 'Employee main rate', suffix: '%' },
      { path: 'ni.employee_upper', label: 'Employee rate above the limit', suffix: '%' },
      { path: 'ni.employer', label: 'Employer rate', suffix: '%' }
    ] },
    { title: 'Workplace pension (qualifying earnings)', fields: [
      { path: 'pension.employee', label: 'Employee', suffix: '%' },
      { path: 'pension.employer', label: 'Employer', suffix: '%' },
      { path: 'pension.lower_year', label: 'Lower limit a year', suffix: 'GBP', hint: 'Check for 2026/27' },
      { path: 'pension.upper_year', label: 'Upper limit a year', suffix: 'GBP', hint: 'Check for 2026/27' }
    ] }
  ],
  US: [
    { title: 'FICA', fields: [
      { path: 'social_security.rate', label: 'Social Security, each side', suffix: '%' },
      { path: 'social_security.wage_base', label: 'Social Security wage base', suffix: 'USD' },
      { path: 'medicare.rate', label: 'Medicare, each side', suffix: '%' },
      { path: 'medicare.additional_rate', label: 'Additional Medicare, employee', suffix: '%' },
      { path: 'medicare.additional_over', label: 'Additional Medicare starts over', suffix: 'USD' }
    ] },
    { title: 'Federal unemployment (FUTA)', fields: [
      { path: 'futa.rate', label: 'Rate after state credit', suffix: '%' },
      { path: 'futa.wage_base', label: 'Wage base', suffix: 'USD' }
    ] },
    { title: 'State income tax', fields: [
      { path: 'state.rate', label: 'Company rate for everyone on this pack', suffix: '%', hint: 'A person can have their own rate' }
    ] },
    { title: 'Standard deduction (W-4 2020 or later)', fields: [
      { path: 'federal.single.standard_deduction', label: 'Single', suffix: 'USD' },
      { path: 'federal.married.standard_deduction', label: 'Married filing jointly', suffix: 'USD' }
    ] }
  ]
};

const countryName = (pack: any) => COUNTRIES[pack.country] || pack.country_name || pack.country;

// Packs made from a country pack carry a list of social insurance lines instead of hand-built fields
const isGeneric = (params: any) => Array.isArray(params?.social);

// Income tax sources from the country pack: plain links, or { url, checked } in newer packs. Anything else is skipped
// so one odd entry can never break the page (the Packs page crashed on exactly that).
const taxSources = (list: unknown): string[] =>
  (Array.isArray(list) ? list : [])
    .map((s: any) => (typeof s === 'string' ? s : typeof s?.url === 'string' ? s.url : ''))
    .filter((u) => /^https?:\/\//i.test(u));
const siteName = (url: string) => { try { return new URL(url).hostname.replace(/^www\./, ''); } catch { return url.slice(0, 40); } };

// Plain names for what changed between a pack and ErpJoy's latest figures (hr.rule_pack_latest)
const CHANGE_NAMES: Record<string, string> = {
  social: 'social insurance', brackets: 'tax bands', credit: 'tax credit', allowance: 'allowance', options: 'questions for each person',
  charges: 'extra charges', social_caps: 'contribution limits', tax_credits: 'tax credits', withholding_limit: 'no-tax limit',
  reduction: 'tax reduction', income_reductions: 'income reductions', expense_deduction: 'standard costs', deduct_social: 'deductible contributions',
  simplified_alternative: 'simplified deduction', tax_year: 'tax year', basis: 'description', minimum_base: 'personal minimum'
};
function describeChanges(changed: string[] | undefined) {
  const names = Array.from(new Set((changed || []).map((key) => {
    const last = key.replace(/^income_tax\./, '');
    return CHANGE_NAMES[last] || last.replace(/_/g, ' ');
  })));
  return names.length ? names.slice(0, 6).join(', ') + (names.length > 6 ? ` and ${names.length - 6} more` : '') : 'details';
}

const APPLIES: Record<string, string> = { all: 'Everyone', national: 'Nationals only', non_national: 'Non-nationals only' };

const SWITCHES: Record<string, { path: string; label: string }[]> = {
  GB: [{ path: 'pension.on', label: 'Work out workplace pension' }],
  US: [{ path: 'futa.on', label: 'Work out FUTA' }]
};

function RulesApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'packs' | 'people' | 'company'>('packs');
  const [editing, setEditing] = useState<any>(null);
  const [person, setPerson] = useState<any>(null);
  const [preview, setPreview] = useState<any>(null);
  const [adding, setAdding] = useState(false);
  const [importing, setImporting] = useState(false);

  const load = async () => {
    try {
      setData(await rpc('hr', 'payroll_setup'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  // Rule packs keep their own copy of the figures (migration 1128): refresh to ErpJoy's latest, or go back once
  const refreshPack = async (pack: any) => {
    if (!(await confirmDialog(`Replace the figures in "${pack.name}" with ErpJoy's latest for ${countryName(pack)}? Your current copy is kept so you can undo. Draft pay runs use the new figures when you recalculate them.`))) return;
    try {
      await rpc('hr', 'refresh_rule_pack', { p_pack: pack.id });
      toast.success('Pack refreshed', { detail: 'Check the figures, then mark the pack as checked again.' });
      await load();
    } catch (err: any) {
      toast.error('Not refreshed', { detail: err.message });
    }
  };
  const undoRefresh = async (pack: any) => {
    if (!(await confirmDialog(`Put back the figures "${pack.name}" had before it was refreshed?`))) return;
    try {
      await rpc('hr', 'undo_rule_pack_refresh', { p_pack: pack.id });
      toast.success('Earlier figures put back');
      await load();
    } catch (err: any) {
      toast.error('Not undone', { detail: err.message });
    }
  };

  const showPreview = async (row: any) => {
    try {
      setPreview({ row, result: await rpc('hr', 'preview_pay', { p_employee: row.employee_id, p_month: today() }) });
    } catch (err: any) {
      toast.error('Could not work it out', { detail: err.message });
    }
  };

  if (error && !data) {
    return (
      <div className="stack">
        <HrNav />
        <h1>Payroll rules</h1>
        <div className="card">
          <EmptyState icon="money" title="Payroll rules are for the people who run payroll"
            line="Owners and admins set these up, and accountants if HR settings allow it." action={{ label: 'Back to People', href: '/dashboard/hr' }} />
        </div>
      </div>
    );
  }

  const packs: any[] = data?.packs || [];
  const people: any[] = data?.people || [];
  const packName = (id: string) => packs.find((pack) => pack.id === id)?.name;

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Payroll rules</h1>
          <p className="muted">Country rules for tax, social insurance and end of service, used when you work out a pay run.</p>
        </div>
        <button className="primary" onClick={() => setAdding(true)}>Add a country</button>
      </div>

      <p className="notice" role="status" aria-live="polite">
        These rules are a starting point, taken from official sources on 7 November 2026. Laws and rates change, and some cases are not
        built in (cumulative UK tax, Scottish rates, student loans, US state rules, GOSI special cases). Check each pack with your accountant
        or the official source before you pay anyone, then mark it as checked. Other countries start from the social insurance rates in
        ErpJoy&apos;s country packs; add income tax brackets yourself where they apply. Filing is done on the government portals; Payroll gives you the totals.
      </p>

      <div className="tabs" role="tablist">
        <button role="tab" aria-selected={tab === 'packs'} className={tab === 'packs' ? 'active' : ''} onClick={() => setTab('packs')}>Rule packs</button>
        <button role="tab" aria-selected={tab === 'people'} className={tab === 'people' ? 'active' : ''} onClick={() => setTab('people')}>People</button>
        <button role="tab" aria-selected={tab === 'company'} className={tab === 'company' ? 'active' : ''} onClick={() => setTab('company')}>Company and bank</button>
      </div>

      {!data ? <SkeletonTable rows={4} columns={4} /> : tab === 'packs' ? (
        packs.length === 0 ? (
          <div className="card">
            <EmptyState icon="money" title="No rule packs yet"
              line="Add any of 180+ countries. People you don't put on a pack keep the flat rates in HR settings."
              action={{ label: 'Add a country', onClick: () => setAdding(true) }} />
          </div>
        ) : (
          <div className={s.grid}>
            {packs.map((pack) => (
              <div key={pack.id} className={`card ${s.packCard}`}>
                <div className={s.packTop}>
                  <div>
                    <div className={s.packName}>{pack.name}</div>
                    <div className="muted small">{countryName(pack)}, amounts in {pack.currency}</div>
                  </div>
                  {pack.is_active ? <span className="badge active">On</span> : <span className="badge inactive">Off</span>}
                </div>
                <div className={s.chips}>
                  <span className="chip">{pack.people} {Number(pack.people) === 1 ? 'person' : 'people'}</span>
                  {pack.checked_on ? <span className="badge done">Checked {formatDate(pack.checked_on)}</span> : <span className="badge due">Not checked yet</span>}
                </div>
                {pack.currency !== data.currency && (
                  <p className="muted small" style={{ margin: 0 }}>Your books are in {data.currency}. Limits in this pack are in {pack.currency}.</p>
                )}
                {pack.latest?.differs && (
                  <p className="small" role="status" style={{ margin: 0 }}>
                    <strong>ErpJoy has newer figures for {countryName(pack)}</strong>
                    {pack.latest.latest_year && pack.latest.latest_year !== pack.latest.current_year ? ` (${pack.latest.latest_year})` : ''}.{' '}
                    <span className="muted">Changed: {describeChanges(pack.latest.changed)}. If you edited this pack yourself, refreshing replaces your edits.</span>
                  </p>
                )}
                {pack.latest?.year_ended && !pack.latest?.differs && (
                  <p className="small" role="status" style={{ margin: 0 }}>
                    <strong>The tax year these figures cover ended on {formatDate(pack.latest.ends_on)}.</strong>{' '}
                    <span className="muted">ErpJoy is loading the new year&apos;s figures; until then, check the bands and rates with the official source before you pay anyone.</span>
                  </p>
                )}
                {pack.refreshed_at && <p className="muted small" style={{ margin: 0 }}>Refreshed to ErpJoy&apos;s figures {formatDate(pack.refreshed_at)}.</p>}
                <div className="row-actions" style={{ justifyContent: 'flex-start' }}>
                  <button className="small" onClick={() => setEditing(pack)}>Check and edit</button>
                  {pack.latest?.differs && <button className="small primary" onClick={() => refreshPack(pack)}>Refresh to latest figures</button>}
                  {pack.can_undo && <button className="small ghost" onClick={() => undoRefresh(pack)}>Undo refresh</button>}
                </div>
              </div>
            ))}
          </div>
        )
      ) : tab === 'people' ? (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Person</th><th>Rule pack</th><th className="num">Basic a month</th><th className="num">Allowances</th><th>Bank</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {people.map((row) => {
                const profile = row.profile;
                const allowances = profile ? Number(profile.housing_allowance) + Number(profile.transport_allowance) + Number(profile.other_allowance) : 0;
                const basic = profile?.basic_monthly ?? (row.pay_type === 'salary' ? Number(row.pay_amount || 0) / 12 : null);
                return (
                  <tr key={row.employee_id}>
                    <td className="wrap"><PersonCell person={row} size="small" sub={row.job_title} /></td>
                    <td>{profile?.rule_pack_id ? <>{packName(profile.rule_pack_id)}{profile.is_national && <span className="chip" style={{ marginLeft: 6 }}>National</span>}</>
                      : <span className="muted">Flat HR rates</span>}</td>
                    <td className="num">{basic === null ? <span className="muted">Hourly</span> : cash(basic)}</td>
                    <td className="num">{allowances ? cash(allowances) : '—'}</td>
                    <td>{profile?.iban ? <span className="chip">{profile.iban.slice(0, 4)} …{profile.iban.slice(-4)}</span> : <span className="muted">Not added</span>}</td>
                    <td>
                      <div className="row-actions">
                        {profile?.rule_pack_id && <button className="small ghost always" onClick={() => showPreview(row)}>See a month</button>}
                        <button className="small" onClick={() => setPerson(row)}>Set up</button>
                      </div>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      ) : (
        <CompanyForm company={data.company} onSaved={load} />
      )}

      {adding && <AddPack onClose={() => setAdding(false)} onSaved={async (pack: any) => { setAdding(false); await load(); setTab('packs'); setEditing(pack); }} />}
      {editing && <PackForm pack={editing} onClose={() => setEditing(null)} onSaved={async () => { setEditing(null); await load(); }} />}
      {importing && <OpeningsImport people={data?.people || []} onClose={() => setImporting(false)} onSaved={async () => { setImporting(false); await load(); }} />}
      {person && <ProfileForm row={person} packs={packs} onClose={() => setPerson(null)} onSaved={async () => { setPerson(null); await load(); }} />}
      <Drawer open={!!preview} title={preview ? `A month for ${fullName(preview.row)}` : ''} subtitle={preview?.result?.pack_name}
        onClose={() => setPreview(null)}>
        {preview && <Breakdown result={preview.result} />}
      </Drawer>
    </div>
  );
}

function Breakdown({ result }: { result: any }) {
  const items: any[] = result.items || [];
  const currency = result.currency;
  const group = (kind: string) => items.filter((item) => item.kind === kind);
  const line = (item: any, i: number) => (
    <div key={`${item.code}-${i}`}>
      <span>{item.label}{item.rate !== null && item.rate !== undefined && <span className={s.muted}> {Number(item.rate)}%{item.base ? ` of ${cash(item.base, currency)}` : ''}</span>}</span>
      <span>{cash(item.amount, currency)}</span>
    </div>
  );
  return (
    <div className="stack">
      <p className="muted small" style={{ margin: 0 }}>A full month from {formatDate(result.period_start)}, no unpaid leave or bonus. Amounts in {currency}.</p>
      <section><h3>Earnings</h3><div className={s.breakdown}>{group('earning').map(line)}<div className={s.total}><span>Gross pay</span><span>{cash(result.gross, currency)}</span></div></div></section>
      <section><h3>Taken from pay</h3><div className={s.breakdown}>
        {[...group('tax'), ...group('employee'), ...group('other')].map(line)}
        {!group('tax').length && !group('employee').length && !group('other').length && <div><span>Nothing</span><span>{cash(0, currency)}</span></div>}
        <div className={s.total}><span>Take-home pay</span><span>{cash(result.net, currency)}</span></div>
      </div></section>
      <section><h3>Paid by the company on top</h3><div className={s.breakdown}>
        {group('employer').map(line)}
        <div className={s.total}><span>Employer costs</span><span>{cash(result.employer_contributions, currency)}</span></div>
      </div></section>
      {group('info').length > 0 && <section><h3>Good to know</h3><div className={s.breakdown}>{group('info').map(line)}</div></section>}
    </div>
  );
}

function AddPack({ onClose, onSaved }: { onClose: () => void; onSaved: (pack: any) => void }) {
  const [country, setCountry] = useState('SA');
  const [choices, setChoices] = useState<any[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => {
    rpc('hr', 'payroll_countries').then((list: any) => setChoices(Array.isArray(list) ? list : [])).catch(() => setChoices([]));
  }, []);
  const builtIn = choices.filter((c) => c.built_in);
  const fromPacks = choices.filter((c) => !c.built_in);
  const chosen = choices.find((c) => c.country === country);
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const pack = await rpc('hr', 'add_rule_pack', { p_country: country });
        toast.success('Rule pack added', { detail: `${pack.name}. Check the figures before you use it.` });
        onSaved({ ...pack, people: 0 });
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Add a country" onClose={onClose}>
      <form onSubmit={submit}>
        <label>Country
          <select value={country} onChange={(e) => setCountry(e.target.value)}>
            {choices.length === 0 ? Object.entries(COUNTRIES).map(([code, name]) => <option key={code} value={code}>{name}</option>) : (
              <>
                <optgroup label="Full rules built in">
                  {builtIn.map((c) => <option key={c.country} value={c.country}>{COUNTRIES[c.country] || c.name}</option>)}
                </optgroup>
                <optgroup label="Social insurance from country packs">
                  {fromPacks.map((c) => <option key={c.country} value={c.country}>{c.name}{c.income_tax ? ' (with income tax)' : ''}{c.status === 'verified' ? '' : ' (unverified)'}</option>)}
                </optgroup>
              </>
            )}
          </select>
        </label>
        <p className="muted">You get your own copy of the current rules, which you can change. You can add more than one, for example for next tax year.</p>
        {chosen && !chosen.built_in && (
          <p className="notice">{chosen.name} starts with the social insurance rates from ErpJoy&apos;s country pack.{' '}
            {chosen.income_tax ? 'Income tax comes worked out from current tables.' : 'Income tax is not worked out until you add its brackets.'}{' '}
            Check every line against the official source before you pay anyone.</p>
        )}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Add</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function NumberField({ field, params, onChange }: { field: Field; params: any; onChange: (next: any) => void }) {
  const value = getPath(params, field.path);
  return (
    <label>
      {field.label}{field.suffix ? ` (${field.suffix})` : ''}
      <input type="number" step="any" min="0" required value={value ?? ''}
        onChange={(e) => onChange(setPath(params, field.path, e.target.value === '' ? null : Number(e.target.value)))} />
      {field.hint && <span className={s.fieldHint}>{field.hint}</span>}
    </label>
  );
}

function PackForm({ pack, onClose, onSaved }: { pack: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ name: pack.name, currency: pack.currency, is_active: pack.is_active, checked: false });
  const [params, setParams] = useState<any>(pack.params);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('hr', 'save_rule_pack', { p_pack: pack.id, p_data: { ...form, params } });
        toast.success('Rule pack saved', { detail: form.checked ? 'Marked as checked today.' : 'Draft pay runs pick it up when you recalculate them.' });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const remove = () => run(async () => {
    if (!(await confirmDialog(`Delete ${pack.name}?`))) return;
    try {
      await rpc('hr', 'delete_rule_pack', { p_pack: pack.id });
      toast.success('Rule pack deleted', { detail: pack.name });
      onSaved();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const list = (path: string) => (getPath(params, path) || []) as any[];
  const setList = (path: string, rows: any[]) => setParams(setPath(params, path, rows));

  return (
    <Modal title={`${countryName(pack)} rules`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className={s.fields}>
          <label>Name<input required maxLength={80} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
          <label>Currency<input required maxLength={3} value={form.currency} onChange={(e) => setForm({ ...form, currency: e.target.value.toUpperCase() })} /></label>
        </div>
        <label className={s.check} style={{ marginTop: 12 }}>
          <input type="checkbox" checked={form.is_active} onChange={(e) => setForm({ ...form, is_active: e.target.checked })} /> Use this pack in pay runs
        </label>

        {(FIELDS[pack.country] || []).map((group) => (
          <div key={group.title} className={s.section}>
            <h3>{group.title}</h3>
            <div className={s.fields}>
              {group.fields.map((field) => <NumberField key={field.path} field={field} params={params} onChange={setParams} />)}
            </div>
          </div>
        ))}

        {(SWITCHES[pack.country] || []).map((item) => (
          <label key={item.path} className={s.check} style={{ marginTop: 12 }}>
            <input type="checkbox" checked={Boolean(getPath(params, item.path))} onChange={(e) => setParams(setPath(params, item.path, e.target.checked))} /> {item.label}
          </label>
        ))}

        {isGeneric(params) && (
          <GenericRules params={params} currency={form.currency} list={list} setList={setList} setParams={setParams} />
        )}

        {pack.country === 'SA' && (
          <div className={s.section}>
            <h3>Annuities for people who joined GOSI from 3 July 2024</h3>
            <p className="muted small" style={{ margin: 0 }}>Each side pays this rate from the date shown. The rate for a month is the latest step on or before its first day.</p>
            <table className={s.rowsTable}>
              <thead><tr><th>From</th><th>Each side (%)</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {list('gosi.new_law').map((row, i) => (
                  <tr key={i}>
                    <td><input type="date" required value={row.from} onChange={(e) => setList('gosi.new_law', list('gosi.new_law').map((x, j) => (j === i ? { ...x, from: e.target.value } : x)))} /></td>
                    <td><input type="number" step="any" min="0" required value={row.each} onChange={(e) => setList('gosi.new_law', list('gosi.new_law').map((x, j) => (j === i ? { ...x, each: Number(e.target.value) } : x)))} /></td>
                    <td><button type="button" className="small ghost" onClick={() => setList('gosi.new_law', list('gosi.new_law').filter((_, j) => j !== i))}>Remove</button></td>
                  </tr>
                ))}
              </tbody>
            </table>
            <div><button type="button" className="small" onClick={() => setList('gosi.new_law', [...list('gosi.new_law'), { from: today(), each: 11 }])}>Add a step</button></div>
          </div>
        )}

        {pack.country === 'GB' && (
          <div className={s.section}>
            <h3>Income tax bands, England, Wales and Northern Ireland ({params.tax_year})</h3>
            <p className="muted small" style={{ margin: 0 }}>Taxable pay after the personal allowance, for a year. Worked out a month at a time (month 1 basis).</p>
            <table className={s.rowsTable}>
              <thead><tr><th>Up to (GBP, blank for no limit)</th><th>Rate (%)</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {list('income_tax.bands').map((row, i) => (
                  <tr key={i}>
                    <td><input type="number" step="any" min="0" value={row.upto ?? ''} onChange={(e) => setList('income_tax.bands', list('income_tax.bands').map((x, j) => (j === i ? { ...x, upto: e.target.value === '' ? null : Number(e.target.value) } : x)))} /></td>
                    <td><input type="number" step="any" min="0" required value={row.rate} onChange={(e) => setList('income_tax.bands', list('income_tax.bands').map((x, j) => (j === i ? { ...x, rate: Number(e.target.value) } : x)))} /></td>
                    <td><button type="button" className="small ghost" onClick={() => setList('income_tax.bands', list('income_tax.bands').filter((_, j) => j !== i))}>Remove</button></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}

        {pack.country === 'US' && ['single', 'married'].map((status) => (
          <div key={status} className={s.section}>
            <h3>Federal brackets, {status === 'single' ? 'single' : 'married filing jointly'} ({params.tax_year})</h3>
            <table className={s.rowsTable}>
              <thead><tr><th>Taxable income over (USD)</th><th>Rate (%)</th></tr></thead>
              <tbody>
                {list(`federal.${status}.brackets`).map((row, i) => (
                  <tr key={i}>
                    <td><input type="number" step="any" min="0" required value={row.from} onChange={(e) => setList(`federal.${status}.brackets`, list(`federal.${status}.brackets`).map((x, j) => (j === i ? { ...x, from: Number(e.target.value) } : x)))} /></td>
                    <td><input type="number" step="any" min="0" required value={row.rate} onChange={(e) => setList(`federal.${status}.brackets`, list(`federal.${status}.brackets`).map((x, j) => (j === i ? { ...x, rate: Number(e.target.value) } : x)))} /></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ))}

        <div className={s.section}>
          <h3>Check against the official source</h3>
          <ul className={s.sources}>
            {(RULE_SOURCES[pack.country] || []).map((source) => <li key={source.url}><a href={source.url} target="_blank" rel="noreferrer">{source.label}</a></li>)}
          </ul>
          <label className={s.check}>
            <input type="checkbox" checked={form.checked} onChange={(e) => setForm({ ...form, checked: e.target.checked })} />
            I have checked these figures for my company{pack.checked_on ? ` (last checked ${formatDate(pack.checked_on)})` : ''}
          </label>
        </div>

        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
          {Number(pack.people) === 0 && <button type="button" className="danger" disabled={busy} onClick={remove}>Delete</button>}
        </div>
      </form>
    </Modal>
  );
}

const WAGE_PARTS: [string, string][] = [['basic', 'Basic'], ['housing', 'Housing'], ['transport', 'Transport'], ['other', 'Other allowances']];

function GenericRules({ params, currency, list, setList, setParams }: {
  params: any; currency: string; list: (path: string) => any[]; setList: (path: string, rows: any[]) => void; setParams: (next: any) => void;
}) {
  const toCheck: string[] = Array.isArray(params.to_check) ? params.to_check : [];
  const flagged = (i: number) => toCheck.some((path) => path.startsWith(`social.${i}.`));
  const edit = (path: string, i: number, patch: any) => setList(path, list(path).map((row, j) => (j === i ? { ...row, ...patch } : row)));
  const num = (value: string) => (value === '' ? null : Number(value));
  const parts: string[] = Array.isArray(params.wage_parts) ? params.wage_parts : ['basic'];
  const setTax = (patch: any) => setParams({ ...params, income_tax: { ...(params.income_tax || {}), ...patch } });
  return (
    <>
      <div className={s.section}>
        <h3>Social insurance</h3>
        <p className="muted small" style={{ margin: 0 }}>
          Taken from ErpJoy&apos;s country pack{params.pack_status ? ` (${params.pack_status}${params.pack_updated ? `, ${formatDate(params.pack_updated)}` : ''})` : ''}.
          Rates are a percentage of the contribution wage, up to the highest wage counted. Lines marked to check had a missing rate or a cap
          ErpJoy could not read.
        </p>
        <table className={s.rowsTable}>
          <thead><tr><th>Line</th><th>Who pays</th><th>Employee (%)</th><th>Employer (%)</th><th>Highest wage counted ({currency}, blank for none)</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {list('social').map((row, i) => (
              <tr key={i}>
                <td>
                  <input required maxLength={80} value={row.label ?? ''} onChange={(e) => edit('social', i, { label: e.target.value })} />
                  {row.note && <span className={s.fieldHint}>{row.note}</span>}
                  {flagged(i) && <span className="badge due" style={{ marginTop: 4 }}>Check this line</span>}
                </td>
                <td>
                  <select value={row.applies || 'all'} onChange={(e) => edit('social', i, { applies: e.target.value })}>
                    {Object.entries(APPLIES).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
                  </select>
                </td>
                <td><input type="number" step="any" min="0" max="60" required value={row.employee ?? 0} onChange={(e) => edit('social', i, { employee: num(e.target.value) ?? 0 })} /></td>
                <td><input type="number" step="any" min="0" max="60" required value={row.employer ?? 0} onChange={(e) => edit('social', i, { employer: num(e.target.value) ?? 0 })} /></td>
                <td><input type="number" step="any" min="0" value={row.max_wage ?? ''} onChange={(e) => edit('social', i, { max_wage: num(e.target.value) })} /></td>
                <td><button type="button" className="small ghost" onClick={() => setList('social', list('social').filter((_, j) => j !== i))}>Remove</button></td>
              </tr>
            ))}
          </tbody>
        </table>
        <div><button type="button" className="small" onClick={() => setList('social', [...list('social'), { code: `si_${Date.now()}`, label: 'Social insurance', applies: 'all', employee: 0, employer: 0, max_wage: null }])}>Add a line</button></div>
      </div>

      <div className={s.section}>
        <h3>Contribution wage is made of</h3>
        <div className={s.chips}>
          {WAGE_PARTS.map(([part, label]) => (
            <label key={part} className={s.check}>
              <input type="checkbox" checked={parts.includes(part)}
                onChange={(e) => setParams({ ...params, wage_parts: e.target.checked ? [...parts, part] : parts.filter((x) => x !== part) })} /> {label}
            </label>
          ))}
        </div>
      </div>

      <div className={s.section}>
        <h3>Income tax{params.income_tax?.tax_year ? `, ${params.income_tax.tax_year}` : ''}</h3>
        {params.income_tax?.basis && <p className="muted small" style={{ margin: 0 }}>{params.income_tax.basis}</p>}
        {taxSources(params.income_tax?.sources).length > 0 && (
          <p className="muted small" style={{ margin: 0 }}>
            Starting figures checked{params.income_tax.checked_on ? ` on ${formatDate(params.income_tax.checked_on)}` : ''} against{' '}
            {taxSources(params.income_tax.sources).map((url, i) => (
              <span key={`${url}-${i}`}>{i > 0 ? ', ' : ''}<a href={url} target="_blank" rel="noreferrer">{siteName(url)}</a></span>
            ))}.
          </p>
        )}
        {params.income_tax?.note && !params.income_tax?.sources && <p className="muted small" style={{ margin: 0 }}>From the country pack: {params.income_tax.note}</p>}
        <p className="muted small" style={{ margin: 0 }}>Yearly brackets on gross pay after the work expense deduction, any social insurance taken off and the tax-free allowance, worked out a month at a time. Leave empty to not work out income tax.</p>
        <div className={s.fields}>
          <label>Tax-free allowance a year ({currency})
            <input type="number" step="any" min="0" value={params.income_tax?.allowance ?? 0}
              onChange={(e) => setParams({ ...params, income_tax: { ...(params.income_tax || {}), allowance: num(e.target.value) ?? 0 } })} />
          </label>
          <label>Work expense deduction (% of gross pay)
            <input type="number" step="any" min="0" max="100" value={params.income_tax?.expense_deduction?.pct ?? ''}
              onChange={(e) => {
                const pct = num(e.target.value);
                const cur = params.income_tax?.expense_deduction || {};
                setTax({ expense_deduction: pct == null && !cur.rates ? null : { ...cur, pct } });
              }} />
            {Array.isArray(params.income_tax?.expense_deduction?.rates) && (
              <span className={s.fieldHint}>
                Share depends on gross pay a year: {params.income_tax.expense_deduction.rates.map((r: any) => `${r.pct}%${Number(r.from) > 0 ? ` over ${Number(r.from).toLocaleString()}` : ''}`).join(', ')}.
              </span>
            )}
          </label>
          <label>Largest work expense deduction a year ({currency}, blank for no limit)
            <input type="number" step="any" min="0" value={params.income_tax?.expense_deduction?.max ?? ''}
              disabled={!params.income_tax?.expense_deduction}
              onChange={(e) => setTax({ expense_deduction: { ...(params.income_tax?.expense_deduction || {}), max: num(e.target.value) } })} />
          </label>
          <label>Tax credit a year ({currency}, taken off the tax)
            <input type="number" step="any" min="0" value={params.income_tax?.credit ?? ''}
              onChange={(e) => setTax({ credit: num(e.target.value) })} />
          </label>
          <label>Minimum tax a year ({currency}, once income is over the nil band)
            <input type="number" step="any" min="0" value={params.income_tax?.min_tax ?? ''}
              onChange={(e) => setTax({ min_tax: num(e.target.value) })} />
          </label>
        </div>
        <label className={s.check}>
          <input type="checkbox" checked={Boolean(params.income_tax?.deduct_social)}
            onChange={(e) => setTax({ deduct_social: e.target.checked ? true : null })} /> Take the employee&apos;s social insurance off before tax
        </label>
        {Array.isArray(params.income_tax?.deduct_social) && (
          <p className="muted small" style={{ margin: 0 }}>
            Only these lines count: {params.income_tax.deduct_social.map((g: any) => `${Array.isArray(g.labels) ? g.labels.join(', ') : 'all lines'}${g.max != null ? ` (up to ${Number(g.max).toLocaleString()} a year)` : ''}`).join('; ')}.
            Line names must match the social insurance lines above.
          </p>
        )}
        {Array.isArray(params.income_tax?.brackets_by_income) && params.income_tax.brackets_by_income.length > 0 && (
          <p className="muted small" style={{ margin: 0 }}>
            Higher incomes use their own brackets: {params.income_tax.brackets_by_income.map((b: any) => `over ${Number(b.over).toLocaleString()}, ${(b.brackets || []).map((x: any) => `${x.rate}% from ${Number(x.from).toLocaleString()}`).join(', ')}`).join('; ')}.
          </p>
        )}
        <table className={s.rowsTable}>
          <thead><tr><th>Taxable income a year over ({currency})</th><th>Rate (%)</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {list('income_tax.brackets').map((row, i) => (
              <tr key={i}>
                <td><input type="number" step="any" min="0" required value={row.from} onChange={(e) => edit('income_tax.brackets', i, { from: Number(e.target.value) })} /></td>
                <td><input type="number" step="any" min="0" max="100" required value={row.rate} onChange={(e) => edit('income_tax.brackets', i, { rate: Number(e.target.value) })} /></td>
                <td><button type="button" className="small ghost" onClick={() => setList('income_tax.brackets', list('income_tax.brackets').filter((_, j) => j !== i))}>Remove</button></td>
              </tr>
            ))}
          </tbody>
        </table>
        <div><button type="button" className="small" onClick={() => {
          const rows = list('income_tax.brackets');
          setList('income_tax.brackets', [...rows, { from: rows.length ? Number(rows[rows.length - 1].from) + 10000 : 0, rate: rows.length ? Number(rows[rows.length - 1].rate) : 0 }]);
        }}>Add a bracket</button></div>

        <h4 style={{ margin: '12px 0 0' }}>Rebate, surcharge and cess</h4>
        <label className={s.check}>
          <input type="checkbox" checked={Boolean(params.income_tax?.rebate)}
            onChange={(e) => setTax({ rebate: e.target.checked ? { max_income: 0, max_amount: null, marginal_relief: false } : null })} /> Tax rebate for lower incomes
        </label>
        {params.income_tax?.rebate && (
          <div className={s.fields}>
            <label>No tax when taxable income is up to ({currency})
              <input type="number" step="any" min="0" required value={params.income_tax.rebate.max_income ?? 0}
                onChange={(e) => setTax({ rebate: { ...params.income_tax.rebate, max_income: num(e.target.value) ?? 0 } })} />
            </label>
            <label>Largest rebate ({currency}, blank for no limit)
              <input type="number" step="any" min="0" value={params.income_tax.rebate.max_amount ?? ''}
                onChange={(e) => setTax({ rebate: { ...params.income_tax.rebate, max_amount: num(e.target.value) } })} />
            </label>
            <label className={s.check}>
              <input type="checkbox" checked={Boolean(params.income_tax.rebate.marginal_relief)}
                onChange={(e) => setTax({ rebate: { ...params.income_tax.rebate, marginal_relief: e.target.checked } })} />
              Marginal relief: just above the limit, tax is no more than the income over it
            </label>
          </div>
        )}
        <div className={s.fields}>
          <label>Cess on the tax (%)
            <input type="number" step="any" min="0" max="20" value={params.income_tax?.cess_pct ?? 0}
              onChange={(e) => setTax({ cess_pct: num(e.target.value) ?? 0 })} />
          </label>
          <label>Cess name
            <input maxLength={60} value={params.income_tax?.cess_label ?? ''} placeholder="Cess"
              onChange={(e) => setTax({ cess_label: e.target.value || null })} />
          </label>
        </div>
        <table className={s.rowsTable}>
          <thead><tr><th>Surcharge when taxable income a year is over ({currency})</th><th>Surcharge on the tax (%)</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {list('income_tax.surcharge').map((row, i) => (
              <tr key={i}>
                <td><input type="number" step="any" min="0" required value={row.over} onChange={(e) => edit('income_tax.surcharge', i, { over: Number(e.target.value) })} /></td>
                <td><input type="number" step="any" min="0" max="100" required value={row.rate} onChange={(e) => edit('income_tax.surcharge', i, { rate: Number(e.target.value) })} /></td>
                <td><button type="button" className="small ghost" onClick={() => setList('income_tax.surcharge', list('income_tax.surcharge').filter((_, j) => j !== i))}>Remove</button></td>
              </tr>
            ))}
          </tbody>
        </table>
        <div><button type="button" className="small" onClick={() => setList('income_tax.surcharge', [...list('income_tax.surcharge'), { over: 0, rate: 0 }])}>Add a surcharge tier</button></div>
      </div>

      {params.end_of_service_note && (
        <div className={s.section}>
          <h3>End of service</h3>
          <p className="muted small" style={{ margin: 0 }}>From the country pack: {params.end_of_service_note} Not worked out on pay runs for this country yet.</p>
        </div>
      )}
    </>
  );
}

// Year-to-date opening balances for everyone at once (migration 1141): checked first, saved only if every row is fine
const OPENING_COLUMNS = ['employee_number', 'email', 'name', 'as_of', 'periods', 'gross', 'tax', 'social', 'note'];
function OpeningsImport({ people, onClose, onSaved }: { people: any[]; onClose: () => void; onSaved: () => void }) {
  const [rows, setRows] = useState<Record<string, string>[]>([]);
  const [fileName, setFileName] = useState('');
  const [result, setResult] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const template = () => downloadCsv('pay-so-far-this-year.csv', [OPENING_COLUMNS,
    ...people.filter((p) => !p.end_date).map((p) => [p.employee_number, '', fullName(p), '', '', '', '', '', ''])]);
  const send = (dryRun: boolean, list = rows) => run(async () => {
    setError('');
    try {
      const out = await rpc<any>('hr', 'import_payroll_openings', { p_rows: list.map(({ name, ...rest }) => rest), p_dry_run: dryRun });
      setResult(out);
      if (!dryRun && out?.saved) {
        toast.success(`Pay so far saved for ${out.saved} ${out.saved === 1 ? 'person' : 'people'}`, { detail: 'Recalculate a draft pay run to use them.' });
        onSaved();
      }
    } catch (err: any) { setError(err.message); }
  });
  const readFile = async (event: any) => {
    const file = event.target.files?.[0];
    if (!file) return;
    setFileName(file.name); setResult(null); setError('');
    const list = csvRecords(await file.text()).filter((r) => Object.values(r).some(Boolean));
    if (!list.length) { setRows([]); setError('The file has no rows under the header line'); return; }
    if (!('as_of' in list[0])) { setRows([]); setError('The header line needs an as_of column. Download the template to see the columns.'); return; }
    setRows(list);
    send(true, list);
  };
  const errors: any[] = result?.errors || [];
  return (
    <Modal title="Import pay and tax so far this year" onClose={onClose}>
      <p className="muted">For people paid on another payroll earlier this tax year. One row per person: <b>as_of</b> is the last day the old payroll covered (YYYY-MM-DD), then pay periods paid, gross pay, income tax withheld (<b>tax</b>) and employee contributions (<b>social</b>). Name people by employee number or email. Nothing is saved unless every row is right; importing the same date again replaces it.</p>
      <div className="row-actions" style={{ margin: '8px 0' }}>
        <button type="button" className="small" onClick={template}>Download the template</button>
      </div>
      <label>CSV file<input type="file" accept=".csv,text/csv" onChange={readFile} /></label>
      {error && <ErrorNotice message={error} />}
      {result && rows.length > 0 && (
        errors.length ? (
          <div className="notice" role="alert" style={{ marginTop: 12 }}>
            <b>{errors.length} {errors.length === 1 ? 'row needs' : 'rows need'} fixing in {fileName}</b>, so nothing has been saved:
            <ul style={{ margin: '6px 0 0', paddingLeft: 18 }}>
              {errors.slice(0, 50).map((e) => <li key={e.row}>Row {e.row + 1}{rows[e.row - 1]?.name ? ` (${rows[e.row - 1].name})` : ''}: {e.error}</li>)}
            </ul>
            {errors.length > 50 && <p className="muted small">and {errors.length - 50} more.</p>}
          </div>
        ) : (
          <p className="notice" role="status" style={{ marginTop: 12 }}>All {result.ok_rows} rows are fine: gross pay {cash(result.gross)}, income tax {cash(result.tax)} in total.</p>
        )
      )}
      <div className="form-actions">
        <button type="button" className="primary" disabled={busy || !rows.length || !result || errors.length > 0} onClick={() => send(false)}>
          {busy ? 'Saving…' : rows.length ? `Save ${rows.length} ${rows.length === 1 ? 'row' : 'rows'}` : 'Save'}
        </button>
        <button type="button" onClick={onClose}>Cancel</button>
      </div>
    </Modal>
  );
}

const blank = (value: any) => (value === null || value === undefined ? '' : String(value));
type TaxOptionDef = { key: string; type: 'bool' | 'count' | 'choice'; label: string; default?: string; choices?: [string, string][] };

function ProfileForm({ row, packs, onClose, onSaved }: { row: any; packs: any[]; onClose: () => void; onSaved: () => void }) {
  const profile = row.profile || {};
  const [form, setForm] = useState<any>({
    rule_pack_id: blank(profile.rule_pack_id), is_national: Boolean(profile.is_national), gosi_new_law: Boolean(profile.gosi_new_law),
    basic_monthly: blank(profile.basic_monthly), housing_allowance: blank(profile.housing_allowance), transport_allowance: blank(profile.transport_allowance),
    other_allowance: blank(profile.other_allowance), regular_deduction: blank(profile.regular_deduction),
    regular_deduction_label: blank(profile.regular_deduction_label), tax_code: blank(profile.tax_code), filing_status: profile.filing_status || 'single',
    extra_withholding: blank(profile.extra_withholding), state_rate: blank(profile.state_rate), national_id: blank(profile.national_id),
    bank_name: blank(profile.bank_name), bank_code: blank(profile.bank_code), iban: blank(profile.iban),
    home_address: blank(profile.home_address), home_postcode: blank(profile.home_postcode)
  });
  const [error, setError] = useState('');
  const set = (field: string, value: any) => setForm({ ...form, [field]: value });
  const chosenPack = packs.find((pack) => pack.id === form.rule_pack_id);
  const country = chosenPack?.country || '';
  const generic = isGeneric(chosenPack?.params);
  const nationalMatters = generic && chosenPack.params.social.some((line: any) => line.applies && line.applies !== 'all');
  const { busy, run } = useSubmit();
  // Per-employee tax details (migration 1126): what the country asks comes from hr.tax_options_for
  const [taxOpts, setTaxOpts] = useState<Record<string, any>>(profile.tax_options || {});
  const [optionDefs, setOptionDefs] = useState<TaxOptionDef[]>([]);
  useEffect(() => {
    let live = true;
    setOptionDefs([]);
    if (!generic || !country) return;
    rpc<TaxOptionDef[]>('hr', 'tax_options_for', { p_country: country }, false).then((d) => { if (live) setOptionDefs(Array.isArray(d) ? d : []); }).catch(() => {});
    return () => { live = false; };
  }, [country, generic]);
  const setOpt = (key: string, value: any) => setTaxOpts({ ...taxOpts, [key]: value });
  // Year-to-date from a previous payroll (migration 1140)
  const firstOpening = (row.openings || [])[0] || {};
  const [opening, setOpening] = useState<any>({
    as_of: blank(firstOpening.as_of), periods: blank(firstOpening.periods), gross: blank(firstOpening.gross),
    tax: blank(firstOpening.tax), social: blank(firstOpening.social), note: blank(firstOpening.note)
  });
  const setOpen = (field: string, value: any) => setOpening({ ...opening, [field]: value });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const tax_options: Record<string, any> = {};
        for (const [key, value] of Object.entries(taxOpts)) {
          if (value === '' || value === null || value === undefined || value === false) continue;
          tax_options[key] = typeof value === 'string' && /^\d+(\.\d+)?$/.test(value) && !optionDefs.some((o) => o.key === key && o.type === 'choice') ? Number(value) : value;
        }
        await rpc('hr', 'save_payroll_profile', { p_employee: row.employee_id, p_data: generic || country === 'US' || country === 'GB' ? { ...form, tax_options } : form });
        if (opening.as_of && (opening.as_of !== blank(firstOpening.as_of) || ['periods', 'gross', 'tax', 'social', 'note'].some((k) => opening[k] !== blank(firstOpening[k])))) {
          if (firstOpening.as_of && opening.as_of !== blank(firstOpening.as_of)) {
            await rpc('hr', 'save_payroll_opening', { p_employee: row.employee_id, p_data: { as_of: firstOpening.as_of } });
          }
          await rpc('hr', 'save_payroll_opening', { p_employee: row.employee_id, p_data: opening });
        } else if (!opening.as_of && firstOpening.as_of) {
          await rpc('hr', 'save_payroll_opening', { p_employee: row.employee_id, p_data: { as_of: firstOpening.as_of } });
        }
        toast.success('Payroll details saved', { detail: `${fullName(row)}. Recalculate a draft pay run to use them.` });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const money = (field: string, label: string, hint?: string) => (
    <label>{label}<input type="number" min="0" step="0.01" value={form[field]} onChange={(e) => set(field, e.target.value)} />{hint && <span className={s.fieldHint}>{hint}</span>}</label>
  );

  return (
    <Modal title={`Payroll details for ${fullName(row)}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className={s.fields}>
          <label>Rule pack
            <select value={form.rule_pack_id} onChange={(e) => set('rule_pack_id', e.target.value)}>
              <option value="">None (flat HR rates)</option>
              {packs.map((pack) => <option key={pack.id} value={pack.id}>{pack.name}{pack.is_active ? '' : ' (off)'}</option>)}
            </select>
          </label>
          {money('basic_monthly', 'Basic salary a month', row.pay_type === 'hourly' ? 'Hourly staff are paid by the hour; leave blank' : `Blank uses their yearly pay of ${cash(row.pay_amount)} / 12`)}
        </div>
        {(country === 'SA' || country === 'AE') && (
          <div className={s.section}>
            <label className={s.check}><input type="checkbox" checked={form.is_national} onChange={(e) => set('is_national', e.target.checked)} />
              {country === 'SA' ? 'Saudi national (pays GOSI annuities and SANED)' : 'UAE national (pays GPSSA pension)'}</label>
            {country === 'SA' && form.is_national && (
              <label className={s.check}><input type="checkbox" checked={form.gosi_new_law} onChange={(e) => set('gosi_new_law', e.target.checked)} />
                First joined GOSI on or after 3 July 2024 (new law rates)</label>
            )}
          </div>
        )}
        {nationalMatters && (
          <div className={s.section}>
            <label className={s.check}><input type="checkbox" checked={form.is_national} onChange={(e) => set('is_national', e.target.checked)} />
              {countryName(chosenPack)} national (some social insurance lines are for nationals only)</label>
          </div>
        )}
        <div className={s.section}>
          <h3>Allowances and deductions each month</h3>
          <div className={s.fields}>
            {money('housing_allowance', 'Housing allowance')}
            {money('transport_allowance', 'Transport allowance')}
            {money('other_allowance', 'Other allowances')}
            {money('regular_deduction', 'Regular deduction', 'For example a loan repayment')}
            <label>What the deduction is for<input maxLength={80} value={form.regular_deduction_label} onChange={(e) => set('regular_deduction_label', e.target.value)} /></label>
          </div>
        </div>
        {generic && (
          <div className={s.section}>
            <h3>Tax details for this person</h3>
            <p className="muted small" style={{ margin: 0 }}>Income tax uses these on top of the {countryName(chosenPack)} rules. Leave them blank for the standard case.</p>
            <div className={s.fields}>
              {optionDefs.map((o) => (
                o.type === 'bool' ? (
                  <label key={o.key} className={s.check}><input type="checkbox" checked={Boolean(taxOpts[o.key])} onChange={(e) => setOpt(o.key, e.target.checked)} /> {o.label}</label>
                ) : o.type === 'choice' ? (
                  <label key={o.key}>{o.label}
                    <select value={taxOpts[o.key] ?? o.default ?? ''} onChange={(e) => setOpt(o.key, e.target.value)}>
                      {(o.choices || []).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
                    </select>
                  </label>
                ) : (
                  <label key={o.key}>{o.label}<input type="number" min="0" max="20" step="1" value={taxOpts[o.key] ?? ''} onChange={(e) => setOpt(o.key, e.target.value)} /></label>
                )
              ))}
              <label>Other deductions or allowances a year<input type="number" min="0" step="0.01" value={taxOpts.extra_deduction ?? ''} onChange={(e) => setOpt('extra_deduction', e.target.value)} />
                <span className={s.fieldHint}>Taken off taxable income, for example a relief the tax office granted</span></label>
              <label>Other tax credits a year<input type="number" min="0" step="0.01" value={taxOpts.extra_credit ?? ''} onChange={(e) => setOpt('extra_credit', e.target.value)} />
                <span className={s.fieldHint}>Taken off the tax itself</span></label>
            </div>
          </div>
        )}
        {form.rule_pack_id && (
          <div className={s.section}>
            <h3>Pay and tax so far this year (from your previous payroll)</h3>
            <p className="muted small" style={{ margin: 0 }}>Only if this person was paid on another system earlier this tax year. Countries that work tax out on the year so far (UK, China, Malaysia, Thailand, Indonesia in December) start from these figures. Clear the date to remove them.</p>
            <div className={s.fields}>
              <label>Up to and including<input type="date" value={opening.as_of} onChange={(e) => setOpen('as_of', e.target.value)} />
                <span className={s.fieldHint}>The last day the old payroll covered</span></label>
              <label>Pay periods paid<input type="number" min="0" max="53" step="1" value={opening.periods} onChange={(e) => setOpen('periods', e.target.value)} /></label>
              <label>Gross pay<input type="number" min="0" step="0.01" value={opening.gross} onChange={(e) => setOpen('gross', e.target.value)} /></label>
              <label>Income tax withheld<input type="number" step="0.01" value={opening.tax} onChange={(e) => setOpen('tax', e.target.value)} /></label>
              <label>Employee contributions<input type="number" min="0" step="0.01" value={opening.social} onChange={(e) => setOpen('social', e.target.value)} /></label>
              <label>Note<input maxLength={200} value={opening.note} onChange={(e) => setOpen('note', e.target.value)} placeholder="For example: P45 from old payroll" /></label>
            </div>
          </div>
        )}
        {country === 'GB' && (
          <div className={s.section}>
            <h3>HMRC</h3>
            <div className={s.fields}>
              <label>Tax code<input maxLength={12} placeholder="1257L" value={form.tax_code} onChange={(e) => set('tax_code', e.target.value.toUpperCase())} /></label>
              <label>Gender (as HMRC records it)
                <select value={taxOpts.gb_gender ?? ''} onChange={(e) => setOpt('gb_gender', e.target.value)}>
                  <option value="">Not given</option><option value="F">F</option><option value="M">M</option>
                </select>
              </label>
              <label>Hours worked a week
                <select value={taxOpts.gb_hours_band ?? ''} onChange={(e) => setOpt('gb_hours_band', e.target.value)}>
                  <option value="">Not given</option>
                  <option value="A">A: up to 15.99</option><option value="B">B: 16 to 23.99</option><option value="C">C: 24 to 29.99</option>
                  <option value="D">D: 30 or more</option><option value="E">E: other (for example under 16 on irregular pay)</option>
                </select>
              </label>
              <label>Date of birth<input type="date" value={taxOpts.gb_birth_date ?? ''} onChange={(e) => setOpt('gb_birth_date', e.target.value)} />
                <span className={s.fieldHint}>Needed on the FPS when there is no National Insurance number</span></label>
              <label>National Insurance category letter<input maxLength={1} placeholder="A" value={taxOpts.gb_ni_letter ?? ''} onChange={(e) => setOpt('gb_ni_letter', e.target.value.toUpperCase())} /></label>
              <label>Starter declaration
                <select value={taxOpts.gb_start_dec ?? ''} onChange={(e) => setOpt('gb_start_dec', e.target.value)}>
                  <option value="">Not a new starter / not given</option>
                  <option value="A">A: first job since 6 April, no benefits or pension</option>
                  <option value="B">B: now only job, had another job or benefits since 6 April</option>
                  <option value="C">C: has another job or a pension</option>
                </select>
                <span className={s.fieldHint}>From their starter checklist (or P45). HMRC needs it on the first FPS</span></label>
              <label>Home address<textarea rows={3} maxLength={160} value={form.home_address} onChange={(e) => set('home_address', e.target.value)} placeholder={'1 High Street\nLeeds'} />
                <span className={s.fieldHint}>One line each; HMRC needs two lines for starters and people with no NI number</span></label>
              <label>Postcode<input maxLength={10} value={form.home_postcode} onChange={(e) => set('home_postcode', e.target.value.toUpperCase())} /></label>
            </div>
          </div>
        )}
        {country === 'US' && (
          <div className={s.section}>
            <h3>Form W-4</h3>
            <div className={s.fields}>
              <label>Filing status
                <select value={form.filing_status} onChange={(e) => set('filing_status', e.target.value)}>
                  <option value="single">Single or married filing separately</option>
                  <option value="married">Married filing jointly</option>
                </select>
              </label>
              {money('extra_withholding', 'Extra withholding a month', 'W-4 step 4(c)')}
              <label>Own state tax rate (%)<input type="number" min="0" max="20" step="0.001" value={form.state_rate} onChange={(e) => set('state_rate', e.target.value)} />
                <span className={s.fieldHint}>Blank uses the pack rate</span></label>
              <label>401(k) contribution (% of pay)<input type="number" min="0" max="100" step="0.01" value={taxOpts.pretax_401k_pct ?? ''} onChange={(e) => setOpt('pretax_401k_pct', e.target.value)} />
                <span className={s.fieldHint}>Before federal and state tax; still in Social Security and Medicare wages. W-2 box 12 code D</span></label>
              <label>Health plan premium a month (section 125)<input type="number" min="0" step="0.01" value={taxOpts.pretax_health ?? ''} onChange={(e) => setOpt('pretax_health', e.target.value)} />
                <span className={s.fieldHint}>Before income tax, Social Security and Medicare. W-2 box 12 code DD</span></label>
              <label>Employer share of health cover a month<input type="number" min="0" step="0.01" value={taxOpts.employer_health ?? ''} onChange={(e) => setOpt('employer_health', e.target.value)} />
                <span className={s.fieldHint}>An employer cost, not taken from pay. Added to W-2 box 12 DD</span></label>
              <label>401(k) catch-up
                <select value={taxOpts.k401_catchup ?? ''} onChange={(e) => setOpt('k401_catchup', e.target.value)}>
                  <option value="">None (limit USD 24,500 in 2026)</option>
                  <option value="50">Age 50 or over (USD 8,000 more)</option>
                  <option value="60">Age 60 to 63 (USD 11,250 more)</option>
                </select>
              </label>
            </div>
          </div>
        )}
        <div className={s.section}>
          <h3>Identity and bank, for the payment file</h3>
          <div className={s.fields}>
            <label>{country === 'SA' ? 'National ID or Iqama number' : country === 'AE' ? 'Labour card personal number (14 digits)' : country === 'GB' ? 'National Insurance number' : 'Employee ID'}
              <input maxLength={40} value={form.national_id} onChange={(e) => set('national_id', e.target.value)}
                inputMode={country === 'AE' ? 'numeric' : undefined} placeholder={country === 'AE' ? 'From the MOHRE labour card, not the Emirates ID' : undefined} />
              {country === 'AE' && form.national_id.trim() !== '' && !/^\d{14}$/.test(form.national_id.trim()) && (
                <span className="muted small">{/^784/.test(form.national_id.replace(/\D/g, '')) ? 'This looks like an Emirates ID. The salary file needs the 14-digit labour card personal number.' : 'The UAE salary file needs exactly 14 digits.'}</span>
              )}
            </label>
            <label>Bank name<input maxLength={80} value={form.bank_name} onChange={(e) => set('bank_name', e.target.value)} /></label>
            <label>Bank code<input maxLength={20} value={form.bank_code} onChange={(e) => set('bank_code', e.target.value)} /></label>
            <label>IBAN<input maxLength={40} value={form.iban} onChange={(e) => set('iban', e.target.value.toUpperCase())} /></label>
          </div>
        </div>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function CompanyForm({ company, onSaved }: { company: any; onSaved: () => void }) {
  const [form, setForm] = useState({
    establishment_id: blank(company?.establishment_id), employer_reference: blank(company?.employer_reference),
    bank_code: blank(company?.bank_code), iban: blank(company?.iban), gratuity_on: company?.gratuity_on ?? true,
    accounts_office_ref: blank(company?.accounts_office_ref)
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('hr', 'save_payroll_company', { p_data: form });
        toast.success('Company details saved');
        setError('');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <form className="card stack" onSubmit={submit}>
      <div className={s.fields}>
        <label>Establishment or employer ID<input maxLength={40} value={form.establishment_id} onChange={(e) => setForm({ ...form, establishment_id: e.target.value })} />
          <span className={s.fieldHint}>Saudi MHRSD establishment number, or UAE MOHRE employer ID</span></label>
        <label>Employer reference<input maxLength={40} value={form.employer_reference} onChange={(e) => setForm({ ...form, employer_reference: e.target.value })} />
          <span className={s.fieldHint}>UK PAYE reference (like 123/AB45678) or US EIN</span></label>
        <label>UK Accounts Office reference<input maxLength={13} placeholder="123PA00012345" value={form.accounts_office_ref} onChange={(e) => setForm({ ...form, accounts_office_ref: e.target.value.toUpperCase() })} />
          <span className={s.fieldHint}>For the HMRC Full Payment Submission file</span></label>
        <label>Company bank code<input maxLength={20} value={form.bank_code} onChange={(e) => setForm({ ...form, bank_code: e.target.value })} /></label>
        <label>Company IBAN<input maxLength={40} value={form.iban} onChange={(e) => setForm({ ...form, iban: e.target.value.toUpperCase() })} /></label>
      </div>
      <label className={s.check}>
        <input type="checkbox" checked={form.gratuity_on} onChange={(e) => setForm({ ...form, gratuity_on: e.target.checked })} />
        Book end of service build-up in Accounting when a pay run is approved (Saudi and UAE packs)
      </label>
      <p className="muted small" style={{ margin: 0 }}>
        The first approved run books everything built up so far; after that each run books the month&apos;s change. It goes to End of Service
        Benefits (6220) and End of Service Provision (2450), which are added to your accounts if needed. See it in <Link href="/dashboard/accounting">Accounting</Link>.
      </p>
      {error && <ErrorNotice message={error} onRetry={() => window.location.reload()} />}
      <div className="form-actions"><button className="primary" disabled={busy}>Save</button></div>
    </form>
  );
}

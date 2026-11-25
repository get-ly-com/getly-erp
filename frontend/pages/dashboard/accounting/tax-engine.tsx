import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/accounting.module.css';
import AccountingNav from '@/components/AccountingNav';
import { FilterPills, PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function TaxEngine() {
  return <AppShell><Engine /></AppShell>;
}

type Jurisdiction = { id: string; code: string; name: string; level: string; country: string; region: string | null; county: string | null;
  city: string | null; postal_from: string | null; postal_to: string | null; tax_name: string; is_active: boolean; global: boolean; registered: boolean };
type Rate = { id: string; jurisdiction_id: string; jurisdiction: string; category: string; rate: number; effective_from: string;
  effective_to: string | null; note: string | null; is_starter: boolean; global: boolean };
type Category = { id: string; code: string; name: string; fallback: string; description: string | null; global: boolean };
type Exemption = { id: string; customer: string; jurisdiction: string | null; certificate_number: string; reason: string | null;
  valid_from: string; expires_on: string | null; is_active: boolean; expired: boolean };
type Registration = { id: string; jurisdiction: string; code: string; registration_number: string | null; kind: string;
  registered_from: string; registered_to: string | null };
type Customer = { id: string; name: string; is_business: boolean; vat_number: string | null; vat_number_valid: boolean; country: string | null };
type Overview = { jurisdictions: Jurisdiction[]; rates: Rate[]; categories: Category[]; exemptions: Exemption[];
  registrations: Registration[]; customers: Customer[] };
type Result = {
  date: string; reverse_charge: boolean; subtotal: number; tax_total: number; total: number; explanation: string[];
  lines: { line: number; description: string | null; category: string; amount: number; tax: number; rate: number; total: number;
    taxes: { jurisdiction: string; level: string; tax_name: string; rate: number; tax: number; reason: string }[] }[];
  jurisdictions: { jurisdiction: string; level: string; tax_name: string; taxable: number; tax: number }[];
};

type Tab = 'calculator' | 'rates' | 'jurisdictions' | 'exemptions' | 'registrations' | 'customers';
type Line = { description: string; quantity: string; unit_price: string; category: string };

function Engine() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('calculator');
  const canEdit = useAccount()?.canEdit;

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('accounting', 'tax_engine_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Tax engine" line="Works out sales tax, VAT and GST for any address: country, state, city and postal code rates, product categories, exemption certificates and EU reverse charge. Starter rates are a starting point only, check them with the tax authority." />
      <FilterPills<Tab> label="Section" value={tab} onChange={setTab} options={[
        { id: 'calculator', label: 'Calculator' }, { id: 'rates', label: 'Rates' }, { id: 'jurisdictions', label: 'Jurisdictions' },
        { id: 'exemptions', label: 'Exemptions' }, { id: 'registrations', label: 'Registrations' }, { id: 'customers', label: 'Customer VAT' }]} />
      <ErrorNotice message={error} onRetry={() => { load(); }} />
      {data && (() => {
        const lapsed = data.exemptions.filter((x) => x.is_active && x.expired);
        const soon = new Date(Date.now() + 30 * 86400000).toISOString().slice(0, 10);
        const expiring = data.exemptions.filter((x) => x.is_active && !x.expired && x.expires_on && x.expires_on <= soon);
        const unchecked = data.customers.filter((c) => c.is_business && c.vat_number && !c.vat_number_valid);
        if (!lapsed.length && !expiring.length && !unchecked.length) return null;
        return (
          <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
            <strong>Needs attention</strong>
            <ul>
              {lapsed.length > 0 && <li>{lapsed.length} exemption certificate{lapsed.length === 1 ? ' has' : 's have'} expired, so tax is charged again <button type="button" className="small ghost" onClick={() => setTab('exemptions')}>Review</button></li>}
              {expiring.length > 0 && <li>{expiring.length} exemption certificate{expiring.length === 1 ? ' expires' : 's expire'} within 30 days <button type="button" className="small ghost" onClick={() => setTab('exemptions')}>Review</button></li>}
              {unchecked.length > 0 && <li>{unchecked.length} business customer{unchecked.length === 1 ? ' has' : 's have'} a VAT number nobody has checked, so no reverse charge applies <button type="button" className="small ghost" onClick={() => setTab('customers')}>Review</button></li>}
            </ul>
          </div>
        );
      })()}
      {!data ? <SkeletonTable rows={6} columns={5} /> : (
        <>
          {tab === 'calculator' && <Calculator data={data} />}
          {tab === 'rates' && <Rates data={data} canEdit={!!canEdit} onSaved={load} />}
          {tab === 'jurisdictions' && <Jurisdictions data={data} canEdit={!!canEdit} onSaved={load} />}
          {tab === 'exemptions' && <Exemptions data={data} canEdit={!!canEdit} onSaved={load} />}
          {tab === 'registrations' && <Registrations data={data} canEdit={!!canEdit} onSaved={load} />}
          {tab === 'customers' && <Customers data={data} canEdit={!!canEdit} onSaved={load} />}
        </>
      )}
    </div>
  );
}

const blankLine = (): Line => ({ description: '', quantity: '1', unit_price: '', category: 'standard' });

function Calculator({ data }: { data: Overview }) {
  const [from, setFrom] = useState({ country: '' });
  const [to, setTo] = useState({ country: '', region: '', county: '', city: '', postal_code: '', vat_number: '', is_business: false });
  const [customer, setCustomer] = useState('');
  const [date, setDate] = useState(today());
  const [lines, setLines] = useState<Line[]>([blankLine()]);
  const [result, setResult] = useState<Result | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const setLine = (i: number, field: keyof Line, value: string) => setLines(lines.map((l, j) => (j === i ? { ...l, [field]: value } : l)));

  const calculate = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const shipTo: Record<string, unknown> = { country: to.country, region: to.region, county: to.county, city: to.city, postal_code: to.postal_code };
        if (to.vat_number.trim()) shipTo.vat_number = to.vat_number.trim();
        if (to.is_business) shipTo.is_business = true;
        setResult(await rpc<Result>('accounting', 'calculate_tax', {
          p_ship_from: from, p_ship_to: shipTo, p_customer: customer || null, p_date: date,
          p_lines: lines.map((l) => ({ description: l.description, quantity: Number(l.quantity || 1), unit_price: Number(l.unit_price || 0), category: l.category }))
        }));
        setError('');
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <>
      <form className="card" onSubmit={calculate}>
        <h2>Test a sale</h2>
        <div className="form-grid">
          <label>Ship from country<input placeholder="DE" maxLength={2} value={from.country} onChange={(e) => setFrom({ country: e.target.value.toUpperCase() })} /></label>
          <label>Ship to country<input required placeholder="FR" maxLength={2} value={to.country} onChange={(e) => setTo({ ...to, country: e.target.value.toUpperCase() })} /></label>
          <label>State / region<input placeholder="CA" value={to.region} onChange={(e) => setTo({ ...to, region: e.target.value })} /></label>
          <label>County<input value={to.county} onChange={(e) => setTo({ ...to, county: e.target.value })} /></label>
          <label>City<input value={to.city} onChange={(e) => setTo({ ...to, city: e.target.value })} /></label>
          <label>Postal code<input value={to.postal_code} onChange={(e) => setTo({ ...to, postal_code: e.target.value })} /></label>
          <label>Customer
            <select value={customer} onChange={(e) => setCustomer(e.target.value)}>
              <option value="">None (one-off)</option>
              {data.customers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
          </label>
          <label>Customer VAT number<input value={to.vat_number} onChange={(e) => setTo({ ...to, vat_number: e.target.value })} /></label>
          <label className="checkbox"><input type="checkbox" checked={to.is_business} onChange={(e) => setTo({ ...to, is_business: e.target.checked })} /> Business customer</label>
          <label>Date<input type="date" value={date} onChange={(e) => setDate(e.target.value)} /></label>
        </div>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Description</th><th className="num">Qty</th><th className="num">Unit price</th><th>Tax category</th><th /></tr></thead>
            <tbody>
              {lines.map((l, i) => (
                <tr key={i}>
                  <td><input value={l.description} onChange={(e) => setLine(i, 'description', e.target.value)} /></td>
                  <td className="num"><input type="number" step="any" value={l.quantity} onChange={(e) => setLine(i, 'quantity', e.target.value)} /></td>
                  <td className="num"><input type="number" step="any" required value={l.unit_price} onChange={(e) => setLine(i, 'unit_price', e.target.value)} /></td>
                  <td>
                    <select value={l.category} onChange={(e) => setLine(i, 'category', e.target.value)}>
                      {data.categories.map((c) => <option key={c.id} value={c.code}>{c.name}</option>)}
                    </select>
                  </td>
                  <td>{lines.length > 1 && <button type="button" className="small" onClick={() => setLines(lines.filter((_, j) => j !== i))} aria-label={`Remove line ${i + 1}`}>Remove</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button type="button" onClick={() => setLines([...lines, blankLine()])}>Add line</button>
          <button className="primary" disabled={busy}>Calculate tax</button>
        </div>
      </form>

      {result && (
        <div className="card table-wrap">
          <h2>Result {result.reverse_charge && <span className="muted">(reverse charge)</span>}</h2>
          <table>
            <thead><tr><th>Line</th><th>Category</th><th className="num">Amount</th><th>Breakdown</th><th className="num">Tax</th><th className="num">Total</th></tr></thead>
            <tbody>
              {result.lines.map((l) => (
                <tr key={l.line}>
                  <td className="wrap">{l.description || `Line ${l.line}`}</td>
                  <td>{l.category}</td>
                  <td className="num">{money(l.amount)}</td>
                  <td className="wrap">{l.taxes.length === 0 ? <span className="muted">No tax</span> : l.taxes.map((t, k) => (
                    <div key={k}>{t.jurisdiction} {t.tax_name} {Number(t.rate)}% = {money(t.tax)} <span className="muted">({t.reason})</span></div>
                  ))}</td>
                  <td className="num">{money(l.tax)}</td>
                  <td className="num">{money(l.total)}</td>
                </tr>
              ))}
              <tr><td colSpan={2}><strong>Total</strong></td><td className="num"><strong>{money(result.subtotal)}</strong></td><td />
                <td className="num"><strong>{money(result.tax_total)}</strong></td><td className="num"><strong>{money(result.total)}</strong></td></tr>
            </tbody>
          </table>
          {result.jurisdictions.length > 0 && (
            <table>
              <thead><tr><th>Jurisdiction</th><th>Level</th><th className="num">Taxable</th><th className="num">Tax</th></tr></thead>
              <tbody>{result.jurisdictions.map((j) => (
                <tr key={j.jurisdiction}><td>{j.jurisdiction} ({j.tax_name})</td><td>{j.level}</td><td className="num">{money(j.taxable)}</td><td className="num">{money(j.tax)}</td></tr>
              ))}</tbody>
            </table>
          )}
          <h3>How this was worked out</h3>
          <ul>{result.explanation.map((e, i) => <li key={i}>{e}</li>)}</ul>
        </div>
      )}
    </>
  );
}

function useSave(onSaved: () => void) {
  const { busy, run } = useSubmit();
  const save = (kind: string, payload: Record<string, unknown>, message: string) => run(async () => {
    try {
      await rpc('accounting', 'tax_engine_save', { p_kind: kind, p_data: payload });
      toast.success(message);
      await onSaved();
      return true;
    } catch (err: any) {
      toast.error(err.message);
      return false;
    }
  });
  const remove = (kind: string, id: string) => run(async () => {
    if (!(await confirmDialog(`Remove this ${kind}? This can't be undone.`))) return;
    try {
      await rpc('accounting', 'tax_engine_delete', { p_kind: kind, p_id: id });
      toast.success('Removed');
      await onSaved();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  return { busy, save, remove };
}

function JurisdictionSelect({ data, value, onChange, allowAll }: { data: Overview; value: string; onChange: (v: string) => void; allowAll?: boolean }) {
  return (
    <select required={!allowAll} value={value} onChange={(e) => onChange(e.target.value)}>
      <option value="">{allowAll ? 'All jurisdictions' : 'Choose…'}</option>
      {data.jurisdictions.map((j) => <option key={j.id} value={j.id}>{j.code} · {j.name}</option>)}
    </select>
  );
}

function Rates({ data, canEdit, onSaved }: { data: Overview; canEdit: boolean; onSaved: () => void }) {
  const [filter, setFilter] = useState('');
  const [form, setForm] = useState({ jurisdiction_id: '', category: 'standard', rate: '', effective_from: today(), note: '' });
  const { busy, save, remove } = useSave(onSaved);
  const shown = useMemo(() => data.rates.filter((r) => !filter || r.jurisdiction.toLowerCase().startsWith(filter.toLowerCase())), [data.rates, filter]);

  return (
    <>
      {canEdit && (
        <form className="card" onSubmit={async (e) => { e.preventDefault(); if (await save('rate', form, 'Rate added')) setForm({ ...form, rate: '', note: '' }); }}>
          <h2>Add a rate</h2>
          <p className="muted">Your own rate replaces the starter rate for the same jurisdiction and category from its start date.</p>
          <div className="form-grid">
            <label>Jurisdiction<JurisdictionSelect data={data} value={form.jurisdiction_id} onChange={(v) => setForm({ ...form, jurisdiction_id: v })} /></label>
            <label>Category
              <select value={form.category} onChange={(e) => setForm({ ...form, category: e.target.value })}>
                {data.categories.map((c) => <option key={c.id} value={c.code}>{c.name}</option>)}
              </select>
            </label>
            <label>Rate (%)<input required type="number" min="0" max="100" step="0.001" value={form.rate} onChange={(e) => setForm({ ...form, rate: e.target.value })} /></label>
            <label>Effective from<input type="date" value={form.effective_from} onChange={(e) => setForm({ ...form, effective_from: e.target.value })} /></label>
            <label>Note<input value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button className="primary" disabled={busy}>Add rate</button></div>
        </form>
      )}
      <div className="card table-wrap">
        <label>Filter by code<input placeholder="US, DE…" value={filter} onChange={(e) => setFilter(e.target.value)} /></label>
        <p className="sr-only" role="status" aria-live="polite">{`${shown.length} ${shown.length === 1 ? 'rate' : 'rates'}`}</p>
        <table>
          <thead><tr><th>Jurisdiction</th><th>Category</th><th className="num">Rate</th><th>From</th><th>To</th><th>Source</th><th /></tr></thead>
          <tbody>
            {shown.map((r) => (
              <tr key={r.id}>
                <td>{r.jurisdiction}</td><td>{r.category}</td><td className="num">{Number(r.rate)}%</td>
                <td>{formatDate(r.effective_from)}</td><td>{r.effective_to ? formatDate(r.effective_to) : '—'}</td>
                <td className="muted">{r.global ? (r.is_starter ? 'Starter rate, verify' : 'Shared') : (r.note || 'Yours')}</td>
                <td>{canEdit && !r.global && <button className="small" disabled={busy} onClick={() => remove('rate', r.id)}>Remove</button>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <div className="card table-wrap">
        <h2>Product tax categories</h2>
        <table>
          <thead><tr><th>Name</th><th>Code</th><th>When no rate is set</th><th>About</th></tr></thead>
          <tbody>{data.categories.map((c) => (
            <tr key={c.id}><td>{c.name}</td><td>{c.code}</td>
              <td>{c.fallback === 'standard' ? 'Use standard rate' : c.fallback === 'zero' ? 'Zero rated' : 'Exempt'}</td>
              <td className="wrap muted">{c.description}</td></tr>
          ))}</tbody>
        </table>
        {canEdit && <CategoryForm busy={busy} save={save} />}
      </div>
    </>
  );
}

function CategoryForm({ busy, save }: { busy: boolean; save: (k: string, p: Record<string, unknown>, m: string) => Promise<boolean | undefined> }) {
  const [form, setForm] = useState({ name: '', fallback: 'standard', description: '' });
  return (
    <form onSubmit={async (e) => { e.preventDefault(); if (await save('category', form, 'Category added')) setForm({ name: '', fallback: 'standard', description: '' }); }}>
      <div className="form-grid">
        <label>New category<input required value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
        <label>When no rate is set
          <select value={form.fallback} onChange={(e) => setForm({ ...form, fallback: e.target.value })}>
            <option value="standard">Use standard rate</option><option value="zero">Zero rated</option><option value="exempt">Exempt</option>
          </select>
        </label>
        <label>About<input value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} /></label>
      </div>
      <div className="form-actions"><button disabled={busy}>Add category</button></div>
    </form>
  );
}

function Jurisdictions({ data, canEdit, onSaved }: { data: Overview; canEdit: boolean; onSaved: () => void }) {
  const blank = { code: '', name: '', level: 'city', country: '', region: '', county: '', city: '', postal_from: '', postal_to: '', tax_name: 'Sales tax' };
  const [form, setForm] = useState(blank);
  const { busy, save, remove } = useSave(onSaved);
  const set = (f: keyof typeof blank, v: string) => setForm({ ...form, [f]: v });
  return (
    <>
      {canEdit && (
        <form className="card" onSubmit={async (e) => { e.preventDefault(); if (await save('jurisdiction', form, 'Jurisdiction added')) setForm(blank); }}>
          <h2>Add a jurisdiction</h2>
          <p className="muted">A jurisdiction applies when every address field you fill in matches the ship-to address. Use postal ranges for special districts.</p>
          <div className="form-grid">
            <label>Code<input required placeholder="US-CA-LA" value={form.code} onChange={(e) => set('code', e.target.value)} /></label>
            <label>Name<input required value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
            <label>Level
              <select value={form.level} onChange={(e) => set('level', e.target.value)}>
                {['country', 'state', 'county', 'city', 'special'].map((l) => <option key={l} value={l}>{l}</option>)}
              </select>
            </label>
            <label>Country<input required maxLength={2} value={form.country} onChange={(e) => set('country', e.target.value.toUpperCase())} /></label>
            <label>State / region<input value={form.region} onChange={(e) => set('region', e.target.value)} /></label>
            <label>County<input value={form.county} onChange={(e) => set('county', e.target.value)} /></label>
            <label>City<input value={form.city} onChange={(e) => set('city', e.target.value)} /></label>
            <label>Postal from<input value={form.postal_from} onChange={(e) => set('postal_from', e.target.value)} /></label>
            <label>Postal to<input value={form.postal_to} onChange={(e) => set('postal_to', e.target.value)} /></label>
            <label>Tax name<input value={form.tax_name} onChange={(e) => set('tax_name', e.target.value)} /></label>
          </div>
          <div className="form-actions"><button className="primary" disabled={busy}>Add jurisdiction</button></div>
        </form>
      )}
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Code</th><th>Name</th><th>Level</th><th>Area</th><th>Tax</th><th>Registered</th><th /></tr></thead>
          <tbody>{data.jurisdictions.map((j) => (
            <tr key={j.id}>
              <td>{j.code}</td><td>{j.name}</td><td>{j.level}</td>
              <td className="wrap muted">{[j.country, j.region, j.county, j.city, j.postal_from && `${j.postal_from}–${j.postal_to}`].filter(Boolean).join(' · ')}</td>
              <td>{j.tax_name}</td><td>{j.registered ? 'Yes' : ''}</td>
              <td>{canEdit && !j.global && <button className="small" disabled={busy} onClick={() => remove('jurisdiction', j.id)}>Remove</button>}</td>
            </tr>
          ))}</tbody>
        </table>
      </div>
    </>
  );
}

function Exemptions({ data, canEdit, onSaved }: { data: Overview; canEdit: boolean; onSaved: () => void }) {
  const blank = { customer_id: '', jurisdiction_id: '', certificate_number: '', reason: '', valid_from: today(), expires_on: '' };
  const [form, setForm] = useState(blank);
  const { busy, save, remove } = useSave(onSaved);
  return (
    <>
      {canEdit && (
        <form className="card" onSubmit={async (e) => { e.preventDefault(); if (await save('exemption', form, 'Exemption certificate saved')) setForm(blank); }}>
          <h2>Add an exemption certificate</h2>
          <div className="form-grid">
            <label>Customer
              <select required value={form.customer_id} onChange={(e) => setForm({ ...form, customer_id: e.target.value })}>
                <option value="">Choose…</option>
                {data.customers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              </select>
            </label>
            <label>Jurisdiction<JurisdictionSelect allowAll data={data} value={form.jurisdiction_id} onChange={(v) => setForm({ ...form, jurisdiction_id: v })} /></label>
            <label>Certificate number<input required value={form.certificate_number} onChange={(e) => setForm({ ...form, certificate_number: e.target.value })} /></label>
            <label>Reason<input placeholder="Resale, charity…" value={form.reason} onChange={(e) => setForm({ ...form, reason: e.target.value })} /></label>
            <label>Valid from<input type="date" value={form.valid_from} onChange={(e) => setForm({ ...form, valid_from: e.target.value })} /></label>
            <label>Expires<input type="date" value={form.expires_on} onChange={(e) => setForm({ ...form, expires_on: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button className="primary" disabled={busy}>Save certificate</button></div>
        </form>
      )}
      <div className="card table-wrap">
        {data.exemptions.length === 0 ? <EmptyState compact icon="invoice" title="No exemption certificates yet" line="Add a customer's certificate to stop charging them tax." /> : (
          <table>
            <thead><tr><th>Customer</th><th>Certificate</th><th>Jurisdiction</th><th>Reason</th><th>Valid</th><th>Status</th><th /></tr></thead>
            <tbody>{data.exemptions.map((x) => (
              <tr key={x.id}>
                <td>{x.customer}</td><td>{x.certificate_number}</td><td>{x.jurisdiction || 'All'}</td><td className="muted">{x.reason}</td>
                <td>{formatDate(x.valid_from)} – {x.expires_on ? formatDate(x.expires_on) : 'no expiry'}</td>
                <td>{x.expired ? 'Expired' : x.is_active ? 'Active' : 'Inactive'}</td>
                <td>{canEdit && <button className="small" disabled={busy} onClick={() => remove('exemption', x.id)}>Remove</button>}</td>
              </tr>
            ))}</tbody>
          </table>
        )}
      </div>
    </>
  );
}

function Registrations({ data, canEdit, onSaved }: { data: Overview; canEdit: boolean; onSaved: () => void }) {
  const blank = { jurisdiction_id: '', registration_number: '', kind: 'registered', registered_from: today() };
  const [form, setForm] = useState(blank);
  const { busy, save, remove } = useSave(onSaved);
  return (
    <>
      <div className="card">
        <p>Once you add any registration, tax is only charged in jurisdictions where you are registered or have nexus. With none, every matching jurisdiction is charged.</p>
        {canEdit && (
          <form onSubmit={async (e) => { e.preventDefault(); if (await save('registration', form, 'Registration saved')) setForm(blank); }}>
            <div className="form-grid">
              <label>Jurisdiction<JurisdictionSelect data={data} value={form.jurisdiction_id} onChange={(v) => setForm({ ...form, jurisdiction_id: v })} /></label>
              <label>Registration number<input value={form.registration_number} onChange={(e) => setForm({ ...form, registration_number: e.target.value })} /></label>
              <label>Type
                <select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}>
                  <option value="registered">Registered</option><option value="nexus">Nexus (must collect)</option>
                </select>
              </label>
              <label>From<input type="date" value={form.registered_from} onChange={(e) => setForm({ ...form, registered_from: e.target.value })} /></label>
            </div>
            <div className="form-actions"><button className="primary" disabled={busy}>Save registration</button></div>
          </form>
        )}
      </div>
      <div className="card table-wrap">
        {data.registrations.length === 0 ? <EmptyState compact icon="invoice" title="No registrations yet" line="Add the places where you are registered to collect tax." /> : (
          <table>
            <thead><tr><th>Jurisdiction</th><th>Number</th><th>Type</th><th>From</th><th>To</th><th /></tr></thead>
            <tbody>{data.registrations.map((g) => (
              <tr key={g.id}>
                <td>{g.code} · {g.jurisdiction}</td><td>{g.registration_number || '—'}</td><td>{g.kind}</td>
                <td>{formatDate(g.registered_from)}</td><td>{g.registered_to ? formatDate(g.registered_to) : '—'}</td>
                <td>{canEdit && <button className="small" disabled={busy} onClick={() => remove('registration', g.id)}>Remove</button>}</td>
              </tr>
            ))}</tbody>
          </table>
        )}
      </div>
    </>
  );
}

function Customers({ data, canEdit, onSaved }: { data: Overview; canEdit: boolean; onSaved: () => void }) {
  const { busy, save } = useSave(onSaved);
  const [edit, setEdit] = useState<Customer | null>(null);
  return (
    <div className="card table-wrap">
      <p className="muted">For EU cross-border sales, a business customer with a checked VAT number gets reverse charge (no VAT on the invoice).</p>
      <table>
        <thead><tr><th>Customer</th><th>Business</th><th>VAT number</th><th>Checked</th><th>Country</th><th /></tr></thead>
        <tbody>{data.customers.map((c) => edit?.id === c.id ? (
          <tr key={c.id}>
            <td>{c.name}</td>
            <td><input type="checkbox" checked={edit.is_business} onChange={(e) => setEdit({ ...edit, is_business: e.target.checked })} /></td>
            <td><input value={edit.vat_number || ''} onChange={(e) => setEdit({ ...edit, vat_number: e.target.value })} /></td>
            <td><input type="checkbox" checked={edit.vat_number_valid} onChange={(e) => setEdit({ ...edit, vat_number_valid: e.target.checked })} /></td>
            <td><input maxLength={2} value={edit.country || ''} onChange={(e) => setEdit({ ...edit, country: e.target.value.toUpperCase() })} /></td>
            <td><div className="row-actions">
              <button className="small primary" disabled={busy} onClick={async () => {
                if (await save('customer', { customer_id: edit.id, is_business: edit.is_business, vat_number: edit.vat_number, vat_number_valid: edit.vat_number_valid, country: edit.country }, 'Customer tax details saved')) setEdit(null);
              }}>Save</button>
              <button className="small" onClick={() => setEdit(null)}>Cancel</button>
            </div></td>
          </tr>
        ) : (
          <tr key={c.id}>
            <td>{c.name}</td><td>{c.is_business ? 'Yes' : 'No'}</td><td>{c.vat_number || '—'}</td><td>{c.vat_number ? (c.vat_number_valid ? 'Yes' : 'Not checked') : '—'}</td><td>{c.country || ''}</td>
            <td>{canEdit && <button className="small" onClick={() => setEdit(c)} aria-label={`Edit ${c.name}`}>Edit</button>}</td>
          </tr>
        ))}</tbody>
      </table>
    </div>
  );
}

import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { AeData, build, check, CREDIT_REASONS, EMIRATES, fromData, REG_TYPES, trnOk } from '@/lib/pintae';
import useSubmit from '@/lib/useSubmit';
import e from '@/styles/einvoice.module.css';

// UAE e-invoicing tab on the E-invoicing page (migration 1031): readiness check, the dates that apply, the company's
// UAE details, customer gaps, PINT AE files for recent invoices, and sending through the accredited service provider.

type Profile = Record<string, any> & { phase: string; asp: string | null; asp_environment: string; asp_participant: string | null };
type Customer = { id: string; name: string; address: string | null; tax_number: string | null; trn: string | null; endpoint: string | null;
  street: string | null; city: string | null; country: string | null; treatment: string | null; emirate: string | null; region: string | null;
  legal_id: string | null; legal_type: string | null; legal_authority: string | null; passport_country: string | null; invoices: number };
type Submission = { id: string; kind: string; ref_id: string; number: string; asp: string; environment: string; status: string;
  provider_ref: string | null; error: string | null; attempts: number; created_at: string; updated_at: string };
type Inbound = { id: string; asp: string; supplier_name: string | null; supplier_trn: string | null; number: string | null; issue_date: string | null;
  currency: string | null; total: number | null; received_at: string };
type Overview = { role: string | null; base_currency: string; profile: Profile | null; branding: { legal_name: string | null; registration_number: string | null };
  pack: { phases?: { who: string; live: string; appoint_asp_by?: string }[]; penalties?: string[] } | null;
  customers: Customer[]; submissions: Submission[]; inbound: Inbound[] };
type Provider = { id: string; name: string; configured: boolean; env: string[]; docs: string };

const PHASES: { id: string; label: string; asp?: string; live?: string }[] = [
  { id: 'large', label: 'Revenue of AED 50 million or more', asp: '2026-10-30', live: '2027-01-01' },
  { id: 'other', label: 'Revenue below AED 50 million', asp: '2027-03-31', live: '2027-07-01' },
  { id: 'government', label: 'Government entity', asp: '2027-03-31', live: '2027-10-01' },
  { id: 'voluntary', label: 'Joining early (voluntary, from 1 July 2026)' },
  { id: 'b2c_only', label: 'Only sell to consumers (not in scope yet)' },
  { id: 'unknown', label: 'Not sure yet' }
];
const ASP_LABEL: Record<string, string> = { flick: 'Flick Network', avalara: 'Avalara', demo: 'Demo' };
const BADGE: Record<string, string> = { accepted: 'paid', submitted: 'sent', queued: 'draft', rejected: 'failed', failed: 'failed' };
const daysTo = (iso: string) => Math.ceil((new Date(`${iso}T00:00:00+04:00`).getTime() - Date.now()) / 864e5);

export default function UaeEinvoicing({ canEdit, isManager }: { canEdit: boolean; isManager: boolean }) {
  const [data, setData] = useState<Overview | null>(null);
  const [batch, setBatch] = useState<AeData[] | null>(null);
  const [providers, setProviders] = useState<Provider[]>([]);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(false);
  const [buyer, setBuyer] = useState<Customer | null>(null);
  const [busyId, setBusyId] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      const [o, b] = await Promise.all([rpc<Overview>('einvoice', 'uae_overview'), rpc<AeData[]>('einvoice', 'uae_batch')]);
      setData(o); setBatch(b); setError('');
      setEditing((v) => v || !o.profile);
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); api.post('/api/einvoice/uae', { action: 'providers' }).then((r) => setProviders(r.providers || [])).catch(() => setProviders([])); }, [load]);

  // Every recent document run through the same PINT AE checks the XML must pass
  const results = useMemo(() => (batch || []).map((d) => {
    try { const doc = fromData(d); return { d, doc, check: check(doc) }; } catch (err: any) {
      return { d, doc: null, check: { ok: false, missing: [{ who: 'document' as const, field: 'error', label: err.message }], warnings: [] } };
    }
  }), [batch]);

  if (error) return <section className="card"><ErrorNotice message={error} /><button onClick={load}>Try again</button></section>;
  if (!data || !batch) return <div className="stack"><SkeletonStats count={4} /><SkeletonTable rows={4} columns={5} /></div>;

  const p = data.profile;
  const phase = PHASES.find((x) => x.id === (p?.phase || 'unknown'))!;
  const failing = results.filter((r) => !r.check.ok);
  const reasons = new Map<string, number>();
  for (const r of failing) for (const m of r.check.missing) { const k = m.who === 'line' ? m.label.replace(/^Line \d+: /, 'A line needs ') : m.label; reasons.set(k, (reasons.get(k) || 0) + 1); }
  const topReasons = Array.from(reasons.entries()).sort((a, b) => b[1] - a[1]).slice(0, 6);
  const custGaps = data.customers.filter((c) => (c.country || 'AE') === 'AE' && (!c.endpoint && !trnOk(c.trn) || !c.emirate || !c.city || !(c.street || c.address)));
  const provider = providers.find((x) => x.id === p?.asp);

  const items: [boolean, string, string][] = [
    [!!p && trnOk(p.trn) || (!!p && p.vat_registered === false && !!p.tin), 'Your TRN', p?.trn ? `TRN ${p.trn}` : 'Add your 15-digit TRN (or your 10-digit TIN if you are not VAT registered)'],
    [!!p?.peppol_id, 'Your Peppol ID', p?.peppol_id ? p.peppol_id : 'Made from your TRN: 0235 followed by its first 10 digits'],
    [!!p?.legal_id && !!p?.legal_type && (p.legal_type !== 'TL' || !!p.legal_authority), 'Your trade licence', p?.legal_id ? `${REG_TYPES.find((r) => r.id === p.legal_type)?.label || 'Registration'} ${p.legal_id}` : 'Licence number, type and the issuing authority'],
    [!!p?.emirate && !!p?.street && !!p?.city, 'Your address and emirate', p?.emirate ? `${p.street || ''}, ${p.city || ''}, ${EMIRATES.find((x) => x.id === p.emirate)?.label}` : 'Street, city and emirate'],
    [!!p?.asp && !!p?.asp_participant, 'Accredited service provider', p?.asp ? `${ASP_LABEL[p.asp]}${p.asp_participant ? '' : ': add your participant id'}` : 'Choose the provider that sends your invoices'],
    [!!provider?.configured, 'Provider connected to Get-ly', provider ? (provider.configured ? `${provider.name} is connected` : `Waiting for Get-ly’s contract with ${provider.name}`) : 'Choose a provider first'],
    [custGaps.length === 0, 'Customer details', custGaps.length ? `${custGaps.length} UAE customer${custGaps.length === 1 ? '' : 's'} missing a Peppol ID or TRN, emirate or address` : 'Every UAE customer has what the format needs'],
    [results.length > 0 && failing.length === 0, 'Recent invoices', results.length === 0 ? 'No invoices or credit notes in the last 90 days to test' : `${results.length - failing.length} of ${results.length} would pass the UAE checks today`]
  ];
  const ready = items.filter((i) => i[0]).length;

  const download = (r: (typeof results)[number]) => {
    if (!r.doc) return;
    const { xml, filename } = build(r.doc);
    const url = URL.createObjectURL(new Blob([xml], { type: 'application/xml' }));
    const a = document.createElement('a'); a.href = url; a.download = filename; a.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  };
  const send = async (r: (typeof results)[number]) => {
    setBusyId(r.d.id);
    try {
      const tenant = await currentTenantId();
      const out = await api.post('/api/einvoice/uae', { tenant, action: 'send', kind: r.d.kind, ref: r.d.id });
      if (out.sent) toast.success('Sent to your service provider', { detail: `${r.d.number}: ${out.submission?.status}` });
      else toast.success('Ready and queued', { detail: out.submission?.error || 'It will be sent once the provider is connected.' });
      await load();
    } catch (err: any) { toast.error('Not sent', { detail: err.message }); } finally { setBusyId(null); }
  };
  const refresh = async (s: Submission) => {
    setBusyId(s.id);
    try { const tenant = await currentTenantId(); await api.post('/api/einvoice/uae', { tenant, action: 'refresh', submission: s.id }); await load(); }
    catch (err: any) { toast.error('Could not check the status', { detail: err.message }); } finally { setBusyId(null); }
  };
  const fetchInbound = async () => {
    setBusyId('inbound');
    try { const tenant = await currentTenantId(); const r = await api.post('/api/einvoice/uae', { tenant, action: 'inbound' });
      toast.success('Checked for supplier e-invoices', { detail: `${r.added} new of ${r.received}` }); await load(); }
    catch (err: any) { toast.error('Could not fetch supplier e-invoices', { detail: err.message }); } finally { setBusyId(null); }
  };
  const setReason = async (id: string, code: string) => {
    try { await rpc('einvoice', 'uae_save_credit_reason', { p_credit: id, p_code: code }); await load(); }
    catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  };

  return (
    <div className="stack">
      <section className="card">
        <h3 className={e.title}>UAE e-invoicing readiness <span className="muted small">{ready} of {items.length} ready. Invoices go as PINT AE XML through an accredited service provider over Peppol, which also reports them to the FTA.</span></h3>
        <ul className={e.checks}>
          {items.map(([ok, label, line]) => (
            <li key={label}><span className={`badge ${ok ? 'active' : 'pending'}`}>{ok ? 'Ready' : 'To do'}</span><strong>{label}</strong><span className="muted">{line}</span></li>
          ))}
        </ul>
        {topReasons.length > 0 && (
          <div className={e.sub}>
            <p className="small"><strong>{failing.length} of {results.length}</strong> recent documents would be rejected today. Most common gaps:</p>
            <ul className="small">{topReasons.map(([k, n]) => <li key={k}>{k} <span className="muted">({n})</span></li>)}</ul>
          </div>
        )}
      </section>

      <section className="card">
        <h3 className={e.title}>Dates for your company <span className="muted small">Ministerial Decision 244 of 2025 as amended by Decision 66 of 2026</span></h3>
        <p><strong>{phase.label}</strong></p>
        {phase.asp && phase.live ? (
          <ul className={e.checks}>
            <li><span className={`badge ${daysTo(phase.asp) < 0 ? 'failed' : 'pending'}`}>{daysTo(phase.asp) < 0 ? 'Passed' : `${daysTo(phase.asp)} days`}</span>Appoint an accredited service provider by <strong>{formatDate(phase.asp)}</strong></li>
            <li><span className="badge pending">{daysTo(phase.live) < 0 ? 'Live' : `${daysTo(phase.live)} days`}</span>Send every B2B and B2G invoice as an e-invoice from <strong>{formatDate(phase.live)}</strong></li>
          </ul>
        ) : <p className="muted small">{p?.phase === 'voluntary' ? 'You can start now. Voluntary users follow the same rules but are not fined.' : p?.phase === 'b2c_only' ? 'Sales to consumers are outside the mandate until a later decision.' : 'Choose your group in the company details below to see your dates.'}</p>}
        <p className="muted small">Invoices must be issued within 14 business days. Penalties (Cabinet Decision 173 of 2026): {(data.pack?.penalties || []).join('; ') || 'see the Ministry of Finance e-invoicing page'}.</p>
      </section>

      <section className="card">
        <h3 className={e.title}>Company details for UAE e-invoices {!editing && isManager && <button className="small ghost" onClick={() => setEditing(true)}>Edit</button>}</h3>
        {editing && isManager ? <ProfileForm overview={data} providers={providers} onDone={() => { setEditing(false); load(); }} onCancel={p ? () => setEditing(false) : undefined} />
          : p ? <p className="small">{p.legal_name || data.branding.legal_name} · TRN {p.trn || 'not set'} · {p.peppol_id || 'no Peppol ID'} · {EMIRATES.find((x) => x.id === p.emirate)?.label || 'no emirate'} · {p.asp ? `${ASP_LABEL[p.asp]} (${p.asp_environment})` : 'no provider'}</p>
          : <p className="muted small">A manager needs to add the company’s UAE details.</p>}
      </section>

      <section className="card table-wrap">
        <h3 className={e.title}>Customers <span className="muted small">Customers invoiced in the last year. UAE customers need a Peppol ID (or TRN), emirate and address.</span></h3>
        {data.customers.length === 0 ? <p className="muted small">No customers invoiced in the last year.</p> : (
          <table>
            <thead><tr><th>Customer</th><th>TRN</th><th>Peppol ID</th><th>Emirate</th><th>Legal registration</th><th className="num">Invoices</th><th /></tr></thead>
            <tbody>{data.customers.slice(0, 100).map((c) => (
              <tr key={c.id}>
                <td>{c.name}{(c.country || 'AE') !== 'AE' && <span className="muted small"> · {c.country}</span>}</td>
                <td>{c.trn || <span className="muted">Missing</span>}</td>
                <td>{c.endpoint || (trnOk(c.trn) ? <span className="muted">From TRN</span> : <span className="muted">Missing</span>)}</td>
                <td>{EMIRATES.find((x) => x.id === c.emirate)?.label || ((c.country || 'AE') === 'AE' ? <span className="muted">Missing</span> : c.region || '')}</td>
                <td>{c.legal_id ? `${c.legal_type || ''} ${c.legal_id}` : <span className="muted">Not set</span>}</td>
                <td className="num">{c.invoices}</td>
                <td>{canEdit && <button className="small ghost" onClick={() => setBuyer(c)}>Edit</button>}</td>
              </tr>))}
            </tbody>
          </table>
        )}
      </section>

      <section className="card table-wrap">
        <h3 className={e.title}>Recent invoices as PINT AE <span className="muted small">Last 90 days. Download the XML, or send it through your provider.</span></h3>
        {results.length === 0 ? <p className="muted small">No invoices or credit notes in the last 90 days.</p> : (
          <table>
            <thead><tr><th>Document</th><th>Date</th><th>Customer</th><th>Check</th><th /></tr></thead>
            <tbody>{results.slice(0, 50).map((r) => (
              <tr key={r.d.id}>
                <td>{r.d.kind === 'credit_note' ? 'Credit note ' : ''}{r.d.number}</td>
                <td>{formatDate(r.d.issue_date)}</td>
                <td>{r.d.buyer?.name}</td>
                <td>{r.check.ok ? <span className="badge active">Passes</span>
                  : <span title={r.check.missing.map((m) => m.label).join('\n')}><span className="badge failed">{r.check.missing.length} to fix</span> <span className="muted small">{r.check.missing[0]?.label}</span></span>}
                  {r.d.kind === 'credit_note' && canEdit && (
                    <select aria-label="Why the credit note is issued" value={r.d.credit?.reason_code || ''} onChange={(ev) => setReason(r.d.id, ev.target.value)}>
                      <option value="">Reason…</option>{CREDIT_REASONS.map((c) => <option key={c.code} value={c.code}>{c.text}</option>)}
                    </select>)}
                </td>
                <td className="row-actions">
                  <button className="small ghost" disabled={!r.doc} onClick={() => download(r)}>XML</button>
                  {isManager && <button className="small" disabled={!r.check.ok || busyId === r.d.id} onClick={() => send(r)}>Send</button>}
                </td>
              </tr>))}
            </tbody>
          </table>
        )}
      </section>

      <section className="card table-wrap">
        <h3 className={e.title}>Sent through your provider</h3>
        {data.submissions.length === 0 ? <p className="muted small">Nothing sent yet.</p> : (
          <table>
            <thead><tr><th>Document</th><th>Provider</th><th>Status</th><th>Note</th><th>Updated</th><th /></tr></thead>
            <tbody>{data.submissions.map((s) => (
              <tr key={s.id}>
                <td>{s.number}</td><td>{ASP_LABEL[s.asp] || s.asp} <span className="muted small">{s.environment}</span></td>
                <td><span className={`badge ${BADGE[s.status] || 'draft'}`}>{s.status}</span></td>
                <td className="small">{s.error || s.provider_ref || ''}</td><td>{formatDate(s.updated_at)}</td>
                <td>{s.provider_ref && <button className="small ghost" disabled={busyId === s.id} onClick={() => refresh(s)}>Check status</button>}</td>
              </tr>))}
            </tbody>
          </table>
        )}
      </section>

      <section className="card table-wrap">
        <h3 className={e.title}>Received from suppliers {isManager && <button className="small ghost" disabled={busyId === 'inbound'} onClick={fetchInbound}>Check now</button>}</h3>
        {data.inbound.length === 0 ? <p className="muted small">No supplier e-invoices received yet.</p> : (
          <table>
            <thead><tr><th>Supplier</th><th>TRN</th><th>Number</th><th>Date</th><th className="num">Total</th></tr></thead>
            <tbody>{data.inbound.map((d) => (
              <tr key={d.id}><td>{d.supplier_name}</td><td>{d.supplier_trn}</td><td>{d.number}</td><td>{d.issue_date ? formatDate(d.issue_date) : ''}</td>
                <td className="num">{d.total != null ? `${d.currency || ''} ${Number(d.total).toFixed(2)}` : ''}</td></tr>))}
            </tbody>
          </table>
        )}
      </section>

      {buyer && <BuyerForm customer={buyer} onClose={() => setBuyer(null)} onSaved={load} />}
    </div>
  );
}

function ProfileForm({ overview, providers, onDone, onCancel }: { overview: Overview; providers: Provider[]; onDone: () => void; onCancel?: () => void }) {
  const p = overview.profile || ({} as Profile);
  const keys = ['legal_name', 'trading_name', 'trn', 'tin', 'peppol_id', 'legal_id', 'legal_type', 'legal_authority', 'passport_country', 'emirate', 'street', 'city',
    'postal_code', 'contact_name', 'phone', 'email', 'iban', 'account_name', 'payment_terms', 'phase', 'default_item_type', 'default_hs_code', 'default_sac_code',
    'asp', 'asp_environment', 'asp_participant'];
  const [form, setForm] = useState<Record<string, string>>(() => {
    const f: Record<string, string> = {};
    for (const k of keys) f[k] = p[k] == null ? '' : String(p[k]);
    if (!f.legal_name) f.legal_name = overview.branding.legal_name || '';
    if (!f.legal_id) f.legal_id = overview.branding.registration_number || '';
    if (!f.phase) f.phase = 'unknown';
    if (!f.default_item_type) f.default_item_type = 'S';
    if (!f.asp_environment) f.asp_environment = 'sandbox';
    return f;
  });
  const [vatRegistered, setVatRegistered] = useState(p.vat_registered !== false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((f) => ({ ...f, [k]: v }));
  const submit = (ev: FormEvent) => {
    ev.preventDefault();
    run(async () => {
      try {
        await rpc('einvoice', 'uae_save_profile', { p_data: { ...form, vat_registered: vatRegistered } });
        toast.success('Saved', { detail: 'Your UAE e-invoicing details are saved' });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  const text = (k: string, label: string, hint?: string, extra: Record<string, any> = {}) => (
    <label>{label}<input value={form[k]} maxLength={200} onChange={(ev) => set(k, ev.target.value)} {...extra} />{hint && <span className="muted small">{hint}</span>}</label>
  );
  return (
    <form onSubmit={submit}>
      <div className="form-grid">
        <label>Your group<select value={form.phase} onChange={(ev) => set('phase', ev.target.value)}>{PHASES.map((x) => <option key={x.id} value={x.id}>{x.label}</option>)}</select>
          <span className="muted small">Revenue means gross income in your latest accounting period</span></label>
        {text('legal_name', 'Legal name', undefined, { required: true })}
        {text('trading_name', 'Trading name')}
        <label className="checkbox"><input type="checkbox" checked={vatRegistered} onChange={(ev) => setVatRegistered(ev.target.checked)} /> VAT registered</label>
        {text('trn', 'TRN', '15 digits, starts with 1 and ends with 03', { inputMode: 'numeric' })}
        {!vatRegistered && text('tin', 'TIN', '10 digits, from EmaraTax', { inputMode: 'numeric' })}
        {text('peppol_id', 'Peppol ID', 'Leave empty to use 0235 and the first 10 digits of your TRN')}
        {text('legal_id', 'Trade licence number', undefined, { required: true })}
        <label>Kind of registration<select value={form.legal_type} required onChange={(ev) => set('legal_type', ev.target.value)}>
          <option value="">Choose</option>{REG_TYPES.map((r) => <option key={r.id} value={r.id}>{r.label}</option>)}</select></label>
        {form.legal_type === 'TL' && text('legal_authority', 'Issuing authority', 'For example Dubai Department of Economy and Tourism', { required: true })}
        {form.legal_type === 'PAS' && text('passport_country', 'Passport country', 'Two letters, like IN', { maxLength: 2 })}
        <label>Emirate<select value={form.emirate} required onChange={(ev) => set('emirate', ev.target.value)}>
          <option value="">Choose</option>{EMIRATES.map((x) => <option key={x.id} value={x.id}>{x.label}</option>)}</select></label>
        {text('street', 'Street address', undefined, { required: true })}
        {text('city', 'City', undefined, { required: true })}
        {text('postal_code', 'P.O. box')}
        {text('contact_name', 'Contact person')}
        {text('phone', 'Phone')}
        {text('email', 'Email', undefined, { type: 'email' })}
        {text('iban', 'IBAN', 'Shown so customers can pay by bank transfer')}
        {text('account_name', 'Account name')}
        <label>Most of what you sell<select value={form.default_item_type} onChange={(ev) => set('default_item_type', ev.target.value)}>
          <option value="S">Services</option><option value="G">Goods</option><option value="B">Both</option></select>
          <span className="muted small">Used when a line doesn’t say. Goods need an HS code.</span></label>
        {form.default_item_type !== 'S' && text('default_hs_code', 'Default HS code', 'Customs code for your goods, for example 72142000')}
        {form.default_item_type !== 'G' && text('default_sac_code', 'Default service code (SAC)', 'Optional for now')}
        <label>Service provider<select value={form.asp} onChange={(ev) => set('asp', ev.target.value)}>
          <option value="">Choose later</option>{providers.map((x) => <option key={x.id} value={x.id}>{x.name}{x.configured ? '' : ' (not connected yet)'}</option>)}</select>
          <span className="muted small">Both are on the Ministry of Finance list of accredited providers</span></label>
        {form.asp && text('asp_participant', 'Participant id at the provider', 'The provider gives this when it onboards your company')}
        {form.asp && <label>Provider environment<select value={form.asp_environment} onChange={(ev) => set('asp_environment', ev.target.value)}>
          <option value="sandbox">Sandbox (tests only)</option><option value="production">Production</option></select></label>}
      </div>
      {error && <ErrorNotice message={error} />}
      <div className="form-actions">
        <button className="primary" disabled={busy}>Save</button>
        {onCancel && <button type="button" onClick={onCancel}>Cancel</button>}
      </div>
    </form>
  );
}

function BuyerForm({ customer, onClose, onSaved }: { customer: Customer; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState<Record<string, string>>({
    country: customer.country || 'AE', trn: customer.trn || '', endpoint: customer.endpoint || '', street: customer.street || customer.address || '',
    city: customer.city || '', emirate: customer.emirate || '', region: customer.region || '', legal_id: customer.legal_id || '',
    legal_type: customer.legal_type || '', legal_authority: customer.legal_authority || '', passport_country: customer.passport_country || '', treatment: customer.treatment || 'domestic'
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((f) => ({ ...f, [k]: v }));
  const ae = form.country.toUpperCase() === 'AE';
  const submit = (ev: FormEvent) => {
    ev.preventDefault();
    run(async () => {
      try {
        await rpc('einvoice', 'uae_save_buyer', { p_customer: customer.id, p_data: form });
        toast.success('Saved', { detail: `${customer.name} is ready for UAE e-invoices` });
        onSaved(); onClose();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`UAE e-invoice details for ${customer.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Country<input required maxLength={2} value={form.country} onChange={(ev) => set('country', ev.target.value.toUpperCase())} /><span className="muted small">Two letters, like AE</span></label>
          <label>TRN<input maxLength={20} inputMode="numeric" value={form.trn} onChange={(ev) => set('trn', ev.target.value)} /></label>
          <label>Peppol ID<input maxLength={60} value={form.endpoint} onChange={(ev) => set('endpoint', ev.target.value)} />
            <span className="muted small">{ae ? 'Leave empty to use 0235 and the first 10 digits of the TRN' : 'Their Peppol ID, or 0235:9900000099 for an export customer without one'}</span></label>
          <label>Street<input maxLength={200} value={form.street} onChange={(ev) => set('street', ev.target.value)} /></label>
          <label>City<input maxLength={200} value={form.city} onChange={(ev) => set('city', ev.target.value)} /></label>
          {ae ? <label>Emirate<select value={form.emirate} onChange={(ev) => set('emirate', ev.target.value)}><option value="">Choose</option>{EMIRATES.map((x) => <option key={x.id} value={x.id}>{x.label}</option>)}</select></label>
            : <label>State or region<input maxLength={100} value={form.region} onChange={(ev) => set('region', ev.target.value)} /></label>}
          <label>Legal registration number<input maxLength={60} value={form.legal_id} onChange={(ev) => set('legal_id', ev.target.value)} /></label>
          <label>Kind of registration<select value={form.legal_type} onChange={(ev) => set('legal_type', ev.target.value)}><option value="">Choose</option>{REG_TYPES.map((r) => <option key={r.id} value={r.id}>{r.label}</option>)}</select></label>
          {form.legal_type === 'TL' && <label>Issuing authority<input maxLength={200} value={form.legal_authority} onChange={(ev) => set('legal_authority', ev.target.value)} /></label>}
          {form.legal_type === 'PAS' && <label>Passport country<input maxLength={2} value={form.passport_country} onChange={(ev) => set('passport_country', ev.target.value.toUpperCase())} /></label>}
          <label>VAT<select value={form.treatment} onChange={(ev) => set('treatment', ev.target.value)}>
            <option value="domestic">Standard</option><option value="reverse_charge">Reverse charge (customer accounts for VAT)</option><option value="export">Export (zero rated)</option></select></label>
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

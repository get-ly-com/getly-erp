import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { build, cfOk, check, fromData, ItData, NATURE, PAYMENT_METHODS, pivaOk, RECEIPTS, recipientOk, REGIMES } from '@/lib/fatturapa';
import useSubmit from '@/lib/useSubmit';
import e from '@/styles/einvoice.module.css';

// Italy tab on the E-invoicing page (migration 1070): readiness check, the company's Italian details, customers' SDI
// codes, natura codes for tax rates without VAT, FatturaPA files for recent invoices and sending through the SDI
// intermediary with its receipts.

type Profile = Record<string, any> & { provider: string | null; environment: string };
type Customer = { id: string; name: string; address: string | null; tax_number: string | null; vat_number: string | null; street: string | null; city: string | null;
  postal_code: string | null; country: string | null; treatment: string | null; recipient_code: string | null; pec: string | null; codice_fiscale: string | null;
  first_name: string | null; last_name: string | null; civic: string | null; province: string | null; split_payment: boolean; reverse_natura: string | null; invoices: number };
type SdiDoc = { id: string; kind: string; ref_id: string; number: string; doc_type: string; provider: string; environment: string; progressive: string; status: string;
  sdi_id: string | null; provider_ref: string | null; receipts: { type: string; at?: string; message?: string }[]; error: string | null; created_at: string; updated_at: string };
type Rate = { id: string; name: string; rate: number; natura: string | null; rif_norm: string | null; category: string | null };
type Overview = { profile: Profile | null; eu_seller: Record<string, any> | null; branding: { legal_name: string | null; registration_number: string | null; tax_number: string | null };
  pack: Record<string, any> | null; secrets: Record<string, Record<string, boolean>>; tax_rates: Rate[]; customers: Customer[]; documents: SdiDoc[] };
type Provider = { id: string; name: string; docs: string; kinds: { id: string; label: string }[] };

const STATUS: Record<string, { label: string; badge: string }> = {
  queued: { label: 'Ready, not sent', badge: 'draft' }, sent: { label: 'With SDI', badge: 'sent' }, delivered: { label: 'Delivered', badge: 'paid' },
  not_delivered: { label: 'In customer’s tax area', badge: 'sent' }, rejected: { label: 'Rejected (NS)', badge: 'failed' }, accepted: { label: 'Accepted', badge: 'paid' },
  refused: { label: 'Refused', badge: 'failed' }, failed: { label: 'Not sent', badge: 'failed' }
};

export default function ItalyEinvoicing({ canEdit, isManager }: { canEdit: boolean; isManager: boolean }) {
  const [data, setData] = useState<Overview | null>(null);
  const [batch, setBatch] = useState<(ItData & { error?: string })[] | null>(null);
  const [providers, setProviders] = useState<Provider[]>([]);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(false);
  const [buyer, setBuyer] = useState<Customer | null>(null);
  const [creds, setCreds] = useState(false);
  const [busyId, setBusyId] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      const [o, b] = await Promise.all([rpc<Overview>('einvoice', 'it_overview'), rpc<(ItData & { error?: string })[]>('einvoice', 'it_batch')]);
      setData(o); setBatch(b); setError('');
      setEditing((v) => v || !o.profile);
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); api.post('/api/einvoice/italy', { action: 'providers' }).then((r) => setProviders(r.providers || [])).catch(() => setProviders([])); }, [load]);

  const results = useMemo(() => (batch || []).map((d) => {
    if (d.error) return { d, doc: null, check: { ok: false, missing: [{ who: 'document' as const, field: 'error', label: d.error }], warnings: [] as string[] } };
    try { const doc = fromData(d); return { d, doc, check: check(doc) }; } catch (err: any) {
      return { d, doc: null, check: { ok: false, missing: [{ who: 'document' as const, field: 'error', label: err.message }], warnings: [] as string[] } };
    }
  }), [batch]);

  if (error) return <section className="card"><ErrorNotice message={error} /><button onClick={load}>Try again</button></section>;
  if (!data || !batch) return <div className="stack"><SkeletonStats count={4} /><SkeletonTable rows={4} columns={5} /></div>;

  const p = data.profile;
  const failing = results.filter((r) => !r.check.ok);
  const reasons = new Map<string, number>();
  for (const r of failing) for (const m of r.check.missing) { const k = m.label.replace(/^Line \d+: /, 'A line: '); reasons.set(k, (reasons.get(k) || 0) + 1); }
  const topReasons = Array.from(reasons.entries()).sort((a, b) => b[1] - a[1]).slice(0, 6);
  const itCustomers = data.customers.filter((c) => (c.country || 'IT') === 'IT');
  const custGaps = itCustomers.filter((c) => !recipientOk(c.recipient_code) && !c.pec || (!c.vat_number && !c.codice_fiscale) || !c.postal_code || !(c.street || c.address));
  const zeroRates = data.tax_rates.filter((r) => Number(r.rate) === 0);
  const ratesMissing = zeroRates.filter((r) => !r.natura);
  const provider = providers.find((x) => x.id === p?.provider);
  const saved = p ? data.secrets?.[p.environment] || {} : {};
  const credsOk = !!provider && provider.kinds.filter((k) => k.id !== 'webhook_secret').every((k) => saved[k.id]);

  const items: [boolean, string, string][] = [
    [!!p && pivaOk(p.vat_id), 'Partita IVA', p?.vat_id ? `IT${p.vat_id}${pivaOk(p.vat_id) ? '' : ' (check digit does not match)'}` : 'Your 11-digit VAT number'],
    [!!p && (!p.codice_fiscale || cfOk(p.codice_fiscale)) && !!p.regime, 'Codice fiscale and tax regime', p ? `${p.codice_fiscale || 'Same as partita IVA'} · ${p.regime}` : 'Codice fiscale and regime fiscale (RF01 for most companies)'],
    [!!p?.street && /^\d{5}$/.test(p?.cap || '') && !!p?.city && !!p?.province, 'Registered address', p?.city ? `${p.street || ''} ${p.civic || ''}, ${p.cap || ''} ${p.city} (${p.province || '?'})` : 'Street, CAP, comune and province'],
    [!!p?.rea_number || !!p?.first_name, 'REA registration', p?.rea_number ? `REA ${p.rea_office}-${p.rea_number}` : 'Companies show their chamber of commerce (REA) number'],
    [ratesMissing.length === 0, 'Natura codes for tax rates without VAT', zeroRates.length === 0 ? 'No zero-rate taxes set up' : ratesMissing.length ? `${ratesMissing.length} of ${zeroRates.length} zero-rate taxes need a natura code` : 'Every zero-rate tax has a natura code'],
    [custGaps.length === 0, 'Customer SDI details', custGaps.length ? `${custGaps.length} Italian customer${custGaps.length === 1 ? '' : 's'} missing a recipient code or PEC, VAT or tax code, or CAP` : 'Every Italian customer can be reached through SDI'],
    [!!p?.provider, 'SDI intermediary', provider ? `${provider.name} (${p?.environment})` : 'Choose the accredited intermediary that sends to SDI'],
    [credsOk, 'Intermediary login saved', provider ? (credsOk ? `${p?.environment} login saved in the vault` : `Add your ${provider.name} ${p?.environment} login`) : 'Choose an intermediary first'],
    [results.length > 0 && failing.length === 0, 'Recent invoices', results.length === 0 ? 'No invoices or credit notes in the last 90 days to test' : `${results.length - failing.length} of ${results.length} would pass the SDI checks today`]
  ];
  const ready = items.filter((i) => i[0]).length;

  const download = (r: (typeof results)[number]) => {
    if (!r.doc) return;
    const { xml, filename } = build(r.doc);
    const url = URL.createObjectURL(new Blob([xml], { type: 'application/xml' }));
    const a = document.createElement('a'); a.href = url; a.download = filename; a.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  };
  const call = async (body: Record<string, unknown>) => api.post('/api/einvoice/italy', { tenant: await currentTenantId(), ...body });
  const send = async (r: (typeof results)[number]) => {
    setBusyId(r.d.id);
    try {
      const out = await call({ action: 'send', kind: r.d.kind, ref: r.d.id });
      if (out.sent) toast.success('Sent to SDI', { detail: `${r.d.number}: ${STATUS[out.document?.status]?.label || out.document?.status}` });
      else toast.success('Ready and queued', { detail: out.document?.error || 'It will be sent once the intermediary login is saved.' });
      await load();
    } catch (err: any) { toast.error('Not sent', { detail: err.message }); } finally { setBusyId(null); }
  };
  const refresh = async (s: SdiDoc) => {
    setBusyId(s.id);
    try { await call({ action: 'refresh', document: s.id }); await load(); }
    catch (err: any) { toast.error('Could not check SDI', { detail: err.message }); } finally { setBusyId(null); }
  };
  const setNatura = async (rate: Rate, natura: string) => {
    try { await rpc('einvoice', 'it_save_natura', { p_tax_rate: rate.id, p_natura: natura, p_rif_norm: null }); await load(); }
    catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  };

  return (
    <div className="stack">
      <section className="card">
        <h3 className={e.title}>Italy e-invoicing readiness <span className="muted small">{ready} of {items.length} ready. Every invoice to an Italian business or consumer goes as FatturaPA XML through the Sistema di Interscambio (SDI), mandatory since 1 January 2019.</span></h3>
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
        <p className="muted small">Issue the e-invoice within 12 days of the sale (or by the 15th of next month for a deferred invoice). An invoice rejected by SDI (NS) counts as never issued: fix it and send it again within 5 days with the same number and date. Invoices with more than EUR 77.47 without VAT carry a EUR 2.00 virtual stamp, paid quarterly.</p>
      </section>

      <section className="card">
        <h3 className={e.title}>Company details for FatturaPA {!editing && isManager && <button className="small ghost" onClick={() => setEditing(true)}>Edit</button>}
          {!editing && isManager && p?.provider && <button className="small ghost" onClick={() => setCreds(true)}>Intermediary login</button>}</h3>
        {editing && isManager ? <ProfileForm overview={data} providers={providers} onDone={() => { setEditing(false); load(); }} onCancel={p ? () => setEditing(false) : undefined} />
          : p ? <p className="small">{p.legal_name || `${p.first_name || ''} ${p.last_name || ''}`} · P.IVA IT{p.vat_id || '?'} · {p.regime} · {p.city || 'no address'} · {provider ? `${provider.name} (${p.environment})` : 'no intermediary'}{p.receive_code ? ` · receives on ${p.receive_code}` : ''}</p>
          : <p className="muted small">A manager needs to add the company’s Italian details.</p>}
      </section>

      {zeroRates.length > 0 && (
        <section className="card table-wrap">
          <h3 className={e.title}>Natura codes <span className="muted small">Every line without VAT must say why. The code comes from its tax rate; reverse charge, intra-EU and export customers get theirs automatically.</span></h3>
          <table>
            <thead><tr><th>Tax rate</th><th>Natura</th></tr></thead>
            <tbody>{zeroRates.map((r) => (
              <tr key={r.id}><td>{r.name} <span className="muted small">{Number(r.rate)}%</span></td>
                <td>{isManager ? (
                  <select aria-label={`Natura for ${r.name}`} value={r.natura || ''} onChange={(ev) => setNatura(r, ev.target.value)}>
                    <option value="">Automatic from the customer</option>{NATURE.map((n) => <option key={n.code} value={n.code}>{n.code} {n.label}</option>)}
                  </select>) : (r.natura || <span className="muted">Automatic</span>)}</td></tr>))}
            </tbody>
          </table>
        </section>
      )}

      <section className="card table-wrap">
        <h3 className={e.title}>Customers <span className="muted small">Customers invoiced in the last year. Italian customers need a recipient code (or PEC), a partita IVA or codice fiscale, and a CAP.</span></h3>
        {data.customers.length === 0 ? <p className="muted small">No customers invoiced in the last year.</p> : (
          <table>
            <thead><tr><th>Customer</th><th>Recipient code</th><th>P.IVA / codice fiscale</th><th>Address</th><th>VAT</th><th className="num">Invoices</th><th /></tr></thead>
            <tbody>{data.customers.slice(0, 100).map((c) => {
              const it = (c.country || 'IT') === 'IT';
              return (
                <tr key={c.id}>
                  <td>{c.name}{!it && <span className="muted small"> · {c.country}</span>}</td>
                  <td>{!it ? <span className="muted">XXXXXXX (abroad)</span> : c.recipient_code || (c.pec ? <span className="small">PEC {c.pec}</span> : <span className="muted">Missing</span>)}</td>
                  <td>{c.vat_number || c.codice_fiscale || <span className="muted">Missing</span>}</td>
                  <td>{c.postal_code ? `${c.postal_code} ${c.city || ''} ${c.province ? `(${c.province})` : ''}` : <span className="muted">No CAP</span>}</td>
                  <td className="small">{c.split_payment ? 'Split payment' : c.treatment === 'reverse_charge' ? `Reverse charge ${c.reverse_natura || 'N6.9'}` : c.treatment === 'intra_eu' ? 'Intra-EU' : c.treatment === 'export' ? 'Export' : 'Standard'}</td>
                  <td className="num">{c.invoices}</td>
                  <td>{canEdit && <button className="small ghost" onClick={() => setBuyer(c)}>Edit</button>}</td>
                </tr>);
            })}
            </tbody>
          </table>
        )}
      </section>

      <section className="card table-wrap">
        <h3 className={e.title}>Recent invoices as FatturaPA <span className="muted small">Last 90 days. Download the XML (FPR12), or send it to SDI through your intermediary.</span></h3>
        {results.length === 0 ? <p className="muted small">No invoices or credit notes in the last 90 days.</p> : (
          <table>
            <thead><tr><th>Document</th><th>Date</th><th>Customer</th><th>Check</th><th>SDI</th><th /></tr></thead>
            <tbody>{results.slice(0, 50).map((r) => (
              <tr key={r.d.id}>
                <td>{r.doc?.type || (r.d.kind === 'credit_note' ? 'TD04' : 'TD01')} {r.d.number}{r.doc?.bollo && <span className="muted small"> · bollo</span>}</td>
                <td>{r.d.issue_date ? formatDate(r.d.issue_date) : ''}</td>
                <td>{r.d.buyer?.name}</td>
                <td>{r.check.ok ? <span className="badge active">Passes</span>
                  : <span title={r.check.missing.map((m) => m.label).join('\n')}><span className="badge failed">{r.check.missing.length} to fix</span> <span className="muted small">{r.check.missing[0]?.label}</span></span>}</td>
                <td>{(r.d as any).sdi ? <span className={`badge ${STATUS[(r.d as any).sdi.status]?.badge || 'draft'}`}>{STATUS[(r.d as any).sdi.status]?.label || (r.d as any).sdi.status}</span> : <span className="muted small">Not sent</span>}</td>
                <td className="row-actions">
                  <button className="small ghost" disabled={!r.doc} onClick={() => download(r)}>XML</button>
                  {isManager && <button className="small" disabled={!r.check.ok || busyId === r.d.id || ['sent', 'delivered', 'not_delivered', 'accepted'].includes((r.d as any).sdi?.status)} onClick={() => send(r)}>Send</button>}
                </td>
              </tr>))}
            </tbody>
          </table>
        )}
      </section>

      <section className="card table-wrap">
        <h3 className={e.title}>Sent to SDI <span className="muted small">RC delivered · MC valid but waiting in the customer’s tax area · NS rejected</span></h3>
        {data.documents.length === 0 ? <p className="muted small">Nothing sent yet.</p> : (
          <table>
            <thead><tr><th>Document</th><th>File</th><th>Status</th><th>Receipts</th><th>Updated</th><th /></tr></thead>
            <tbody>{data.documents.map((s) => (
              <tr key={s.id}>
                <td>{s.doc_type} {s.number} <span className="muted small">{s.provider} · {s.environment}</span></td>
                <td className="small">{s.progressive}{s.sdi_id ? ` · SDI ${s.sdi_id}` : ''}</td>
                <td><span className={`badge ${STATUS[s.status]?.badge || 'draft'}`}>{STATUS[s.status]?.label || s.status}</span></td>
                <td className="small">{s.receipts.length ? s.receipts.map((x) => <span key={`${x.type}${x.at}`} title={RECEIPTS[x.type]?.label}>{x.type}{x.message ? `: ${x.message}` : ''} </span>) : (s.error || '')}</td>
                <td>{formatDate(s.updated_at)}</td>
                <td>{s.provider_ref && isManager && <button className="small ghost" disabled={busyId === s.id} onClick={() => refresh(s)}>Check SDI</button>}</td>
              </tr>))}
            </tbody>
          </table>
        )}
      </section>

      {buyer && <BuyerForm customer={buyer} onClose={() => setBuyer(null)} onSaved={load} />}
      {creds && provider && p && <CredentialsForm provider={provider} environment={p.environment} saved={saved} onClose={() => setCreds(false)} onSaved={load} />}
    </div>
  );
}

function ProfileForm({ overview, providers, onDone, onCancel }: { overview: Overview; providers: Provider[]; onDone: () => void; onCancel?: () => void }) {
  const p = overview.profile || ({} as Profile);
  const eu = overview.eu_seller || {};
  const keys = ['legal_name', 'first_name', 'last_name', 'vat_id', 'codice_fiscale', 'regime', 'street', 'civic', 'cap', 'city', 'province', 'rea_office', 'rea_number',
    'share_capital', 'sole_shareholder', 'liquidation', 'phone', 'email', 'iban', 'bic', 'bank_name', 'payment_method', 'esigibilita', 'default_natura', 'bollo_mode',
    'provider', 'environment', 'receive_code'];
  const [form, setForm] = useState<Record<string, string>>(() => {
    const f: Record<string, string> = {};
    for (const k of keys) f[k] = p[k] == null ? '' : String(p[k]);
    if (!f.legal_name) f.legal_name = eu.legal_name || overview.branding.legal_name || '';
    if (!f.vat_id) f.vat_id = String(eu.vat_id || overview.branding.tax_number || '').replace(/^IT/i, '');
    if (!f.street) f.street = eu.street || '';
    if (!f.cap) f.cap = eu.postal_code || '';
    if (!f.city) f.city = eu.city || '';
    if (!f.email) f.email = eu.email || '';
    if (!f.phone) f.phone = eu.phone || '';
    if (!f.iban) f.iban = eu.iban || '';
    for (const [k, v] of [['regime', 'RF01'], ['liquidation', 'LN'], ['payment_method', 'MP05'], ['esigibilita', 'I'], ['bollo_mode', 'auto'], ['environment', 'sandbox']]) if (!f[k]) f[k] = v;
    return f;
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((f) => ({ ...f, [k]: v }));
  const submit = (ev: FormEvent) => {
    ev.preventDefault();
    run(async () => {
      try {
        await rpc('einvoice', 'it_save_profile', { p_data: form });
        toast.success('Saved', { detail: 'Your Italian e-invoicing details are saved' });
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
        {text('legal_name', 'Company name (denominazione)', 'Leave empty for a sole trader and fill first and last name')}
        {!form.legal_name && text('first_name', 'First name')}
        {!form.legal_name && text('last_name', 'Last name')}
        {text('vat_id', 'Partita IVA', '11 digits', { required: true, inputMode: 'numeric' })}
        {text('codice_fiscale', 'Codice fiscale', 'Leave empty if it is the same as the partita IVA')}
        <label>Regime fiscale<select value={form.regime} onChange={(ev) => set('regime', ev.target.value)}>{REGIMES.map((r) => <option key={r.code} value={r.code}>{r.code} {r.label}</option>)}</select></label>
        {text('street', 'Street', undefined, { required: true })}
        {text('civic', 'Number')}
        {text('cap', 'CAP', '5 digits', { required: true, inputMode: 'numeric', maxLength: 5 })}
        {text('city', 'Comune', undefined, { required: true })}
        {text('province', 'Province', 'Two letters, like MI', { required: true, maxLength: 2 })}
        {text('rea_office', 'REA office', 'Province of the chamber of commerce, like MI', { maxLength: 2 })}
        {text('rea_number', 'REA number')}
        {text('share_capital', 'Share capital paid in (EUR)', undefined, { inputMode: 'decimal' })}
        <label>Shareholders<select value={form.sole_shareholder} onChange={(ev) => set('sole_shareholder', ev.target.value)}>
          <option value="">Not stated</option><option value="SU">Single shareholder (socio unico)</option><option value="SM">Several shareholders</option></select></label>
        <label>In liquidation<select value={form.liquidation} onChange={(ev) => set('liquidation', ev.target.value)}><option value="LN">No</option><option value="LS">Yes</option></select></label>
        {text('phone', 'Phone')}
        {text('email', 'Email', undefined, { type: 'email' })}
        <label>How customers pay<select value={form.payment_method} onChange={(ev) => set('payment_method', ev.target.value)}>{PAYMENT_METHODS.map((m) => <option key={m.code} value={m.code}>{m.label}</option>)}</select></label>
        {text('iban', 'IBAN')}
        {text('bic', 'BIC')}
        {text('bank_name', 'Bank name')}
        <label>When VAT is due<select value={form.esigibilita} onChange={(ev) => set('esigibilita', ev.target.value)}>
          <option value="I">On the invoice date (immediata)</option><option value="D">When paid (IVA per cassa, differita)</option></select>
          <span className="muted small">Split payment is set per customer</span></label>
        <label>Natura for other zero-rate lines<select value={form.default_natura} onChange={(ev) => set('default_natura', ev.target.value)}>
          <option value="">Ask each time</option>{NATURE.map((n) => <option key={n.code} value={n.code}>{n.code} {n.label}</option>)}</select></label>
        <label>Stamp duty (bollo)<select value={form.bollo_mode} onChange={(ev) => set('bollo_mode', ev.target.value)}>
          <option value="auto">Add the EUR 2 virtual stamp when due</option><option value="never">Never (I am sure it never applies)</option></select></label>
        <label>SDI intermediary<select value={form.provider} onChange={(ev) => set('provider', ev.target.value)}>
          <option value="">Choose later</option>{providers.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></label>
        {form.provider && <label>Intermediary environment<select value={form.environment} onChange={(ev) => set('environment', ev.target.value)}>
          <option value="sandbox">Sandbox (tests only, nothing reaches SDI)</option><option value="production">Production</option></select></label>}
        {text('receive_code', 'Your recipient code for supplier invoices', 'The 7-character code you registered on the tax portal, usually your intermediary’s', { maxLength: 7 })}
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
    country: customer.country || 'IT', vat_number: customer.vat_number || '', codice_fiscale: customer.codice_fiscale || '', recipient_code: customer.recipient_code || '',
    pec: customer.pec || '', street: customer.street || customer.address || '', civic: customer.civic || '', postal_code: customer.postal_code || '', city: customer.city || '',
    province: customer.province || '', first_name: customer.first_name || '', last_name: customer.last_name || '', treatment: customer.treatment || 'domestic',
    reverse_natura: customer.reverse_natura || ''
  });
  const [split, setSplit] = useState(customer.split_payment);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((f) => ({ ...f, [k]: v }));
  const it = form.country.toUpperCase() === 'IT';
  const submit = (ev: FormEvent) => {
    ev.preventDefault();
    run(async () => {
      try {
        await rpc('einvoice', 'it_save_buyer', { p_customer: customer.id, p_data: { ...form, split_payment: split } });
        toast.success('Saved', { detail: `${customer.name} is ready for FatturaPA` });
        onSaved(); onClose();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`SDI details for ${customer.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Country<input required maxLength={2} value={form.country} onChange={(ev) => set('country', ev.target.value.toUpperCase())} /><span className="muted small">Two letters, like IT</span></label>
          {it && <label>Recipient code (codice destinatario)<input maxLength={7} value={form.recipient_code} onChange={(ev) => set('recipient_code', ev.target.value.toUpperCase())} />
            <span className="muted small">7 characters. Use 0000000 if they gave you a PEC or nothing</span></label>}
          {it && <label>PEC<input type="email" maxLength={200} value={form.pec} onChange={(ev) => set('pec', ev.target.value)} /></label>}
          <label>{it ? 'Partita IVA' : 'VAT number'}<input maxLength={30} value={form.vat_number} onChange={(ev) => set('vat_number', ev.target.value)} /></label>
          {it && <label>Codice fiscale<input maxLength={16} value={form.codice_fiscale} onChange={(ev) => set('codice_fiscale', ev.target.value.toUpperCase())} /><span className="muted small">Needed for private customers</span></label>}
          {it && !form.vat_number && <label>First name<input maxLength={60} value={form.first_name} onChange={(ev) => set('first_name', ev.target.value)} /></label>}
          {it && !form.vat_number && <label>Last name<input maxLength={60} value={form.last_name} onChange={(ev) => set('last_name', ev.target.value)} /></label>}
          <label>Street<input maxLength={60} value={form.street} onChange={(ev) => set('street', ev.target.value)} /></label>
          <label>Number<input maxLength={8} value={form.civic} onChange={(ev) => set('civic', ev.target.value)} /></label>
          <label>{it ? 'CAP' : 'Postal code'}<input maxLength={10} value={form.postal_code} onChange={(ev) => set('postal_code', ev.target.value)} /></label>
          <label>{it ? 'Comune' : 'City'}<input maxLength={60} value={form.city} onChange={(ev) => set('city', ev.target.value)} /></label>
          {it && <label>Province<input maxLength={2} value={form.province} onChange={(ev) => set('province', ev.target.value.toUpperCase())} /></label>}
          <label>VAT<select value={form.treatment} onChange={(ev) => set('treatment', ev.target.value)}>
            <option value="domestic">Standard</option><option value="reverse_charge">Reverse charge</option>
            <option value="intra_eu">Intra-EU supply of goods (N3.2)</option><option value="export">Export (N3.1)</option></select></label>
          {it && form.treatment === 'reverse_charge' && <label>Kind of reverse charge<select value={form.reverse_natura} onChange={(ev) => set('reverse_natura', ev.target.value)}>
            <option value="">N6.9 Other cases</option>{NATURE.filter((n) => n.code.startsWith('N6')).map((n) => <option key={n.code} value={n.code}>{n.code} {n.label}</option>)}</select></label>}
          {it && <label className="checkbox"><input type="checkbox" checked={split} onChange={(ev) => setSplit(ev.target.checked)} /> Split payment (public bodies and listed companies pay the VAT to the state)</label>}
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

// Credentials go to the API route and into Vault; the page only learns whether each one is saved
export function CredentialsForm({ provider, environment, saved, onClose, onSaved, country = 'IT' }: {
  provider: Provider; environment: string; saved: Record<string, boolean>; onClose: () => void; onSaved: () => void; country?: 'IT' | 'FR';
}) {
  const [values, setValues] = useState<Record<string, string>>({});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (ev: FormEvent) => {
    ev.preventDefault();
    run(async () => {
      try {
        const tenant = await currentTenantId();
        for (const k of provider.kinds) {
          if (!values[k.id]) continue;
          await api.post(`/api/einvoice/${country === 'IT' ? 'italy' : 'france'}`, { tenant, action: 'credential', environment, kind: k.id, value: values[k.id] });
        }
        toast.success('Saved in the vault', { detail: `${provider.name} ${environment} login` });
        onSaved(); onClose();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`${provider.name} ${environment} login`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">Stored encrypted in the vault and only used by the server to send your invoices. <a href={provider.docs} target="_blank" rel="noreferrer">Provider documentation</a></p>
        <div className="form-grid">
          {provider.kinds.map((k) => (
            <label key={k.id}>{k.label}<input type={/password|secret|key/.test(k.id) ? 'password' : 'text'} autoComplete="off" value={values[k.id] || ''}
              placeholder={saved[k.id] ? 'Saved. Type to replace' : ''} onChange={(ev) => setValues((v) => ({ ...v, [k.id]: ev.target.value }))} /></label>
          ))}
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

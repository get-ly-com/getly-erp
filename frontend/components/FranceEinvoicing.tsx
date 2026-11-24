import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { CredentialsForm } from '@/components/ItalyEinvoicing';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { build, check, FR_DATES, frVatOk, fromData, issueDate, LIFECYCLE, SIZES, sirenOk, siretOk, type FrData, type FrFormat, type FrSize } from '@/lib/frenchEinvoice';
import useSubmit from '@/lib/useSubmit';
import e from '@/styles/einvoice.module.css';

// France tab on the E-invoicing page (migration 1071): readiness for the reform, the company's French details,
// customers' SIREN and electronic addresses, Factur-X / UBL files for recent invoices, sending through the
// registered platform and the lifecycle statuses it reports.

type Profile = Record<string, any> & { pdp: string | null; environment: string; format: FrFormat; size: FrSize };
type Customer = { id: string; name: string; address: string | null; tax_number: string | null; email: string | null; vat_number: string | null; street: string | null;
  city: string | null; postal_code: string | null; country: string | null; treatment: string | null; siren: string | null; siret: string | null;
  electronic_address: string | null; delivery_street: string | null; delivery_city: string | null; delivery_postal_code: string | null;
  delivery_country: string | null; is_consumer: boolean; invoices: number };
type Flow = { id: string; kind: string; ref_id: string; number: string; pdp: string; environment: string; format: string; status: string; status_code: string | null;
  provider_ref: string | null; lifecycle: { code: string; status: string; at?: string; message?: string }[]; error: string | null; created_at: string; updated_at: string };
type Overview = { profile: Profile | null; eu_seller: Record<string, any> | null; branding: { legal_name: string | null; registration_number: string | null; tax_number: string | null };
  pack: Record<string, any> | null; secrets: Record<string, Record<string, boolean>>; customers: Customer[]; flows: Flow[]; inbound: Record<string, any>[] };
type Provider = { id: string; name: string; docs: string; kinds: { id: string; label: string }[] };

const BAD = new Set(['rejected', 'refused', 'failed', 'disputed', 'suspended']);
const GOOD = new Set(['approved', 'completed', 'paid', 'payment_sent']);
const statusLabel = (st: string, code?: string | null) => (code && LIFECYCLE[code]?.label) || ({ queued: 'Ready, not sent', failed: 'Not sent' } as Record<string, string>)[st] || st.replace(/_/g, ' ');
const badge = (st: string) => (BAD.has(st) ? 'failed' : GOOD.has(st) ? 'paid' : st === 'queued' ? 'draft' : 'sent');

export default function FranceEinvoicing({ canEdit, isManager }: { canEdit: boolean; isManager: boolean }) {
  const [data, setData] = useState<Overview | null>(null);
  const [batch, setBatch] = useState<(FrData & { error?: string })[] | null>(null);
  const [providers, setProviders] = useState<Provider[]>([]);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(false);
  const [buyer, setBuyer] = useState<Customer | null>(null);
  const [creds, setCreds] = useState(false);
  const [busyId, setBusyId] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      const [o, b] = await Promise.all([rpc<Overview>('einvoice', 'fr_overview'), rpc<(FrData & { error?: string })[]>('einvoice', 'fr_batch')]);
      setData(o); setBatch(b); setError('');
      setEditing((v) => v || !o.profile);
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); api.post('/api/einvoice/france', { action: 'providers' }).then((r) => setProviders(r.providers || [])).catch(() => setProviders([])); }, [load]);

  const format: FrFormat = data?.profile?.format === 'ubl' ? 'ubl' : 'cii';
  const results = useMemo(() => (batch || []).map((d) => {
    if (d.error) return { d, doc: null, check: { ok: false, reporting: false, missing: [{ who: 'document' as const, field: 'error', label: d.error }], warnings: [] as string[] } };
    try { const doc = fromData(d); return { d, doc, check: check(doc, format) }; } catch (err: any) {
      return { d, doc: null, check: { ok: false, reporting: false, missing: [{ who: 'document' as const, field: 'error', label: err.message }], warnings: [] as string[] } };
    }
  }), [batch, format]);

  if (error) return <section className="card"><ErrorNotice message={error} /><button onClick={load}>Try again</button></section>;
  if (!data || !batch) return <div className="stack"><SkeletonStats count={4} /><SkeletonTable rows={4} columns={5} /></div>;

  const p = data.profile;
  const vat = String(data.eu_seller?.vat_id || data.branding.tax_number || '');
  const b2b = results.filter((r) => !r.doc?.buyer.consumer);
  const failing = b2b.filter((r) => !r.check.ok);
  const reasons = new Map<string, number>();
  for (const r of failing) for (const m of r.check.missing) { const k = m.label.replace(/^Line \d+: /, 'A line: '); reasons.set(k, (reasons.get(k) || 0) + 1); }
  const topReasons = Array.from(reasons.entries()).sort((a, b) => b[1] - a[1]).slice(0, 6);
  const frCustomers = data.customers.filter((c) => (c.country || 'FR') === 'FR' && !c.is_consumer);
  const custGaps = frCustomers.filter((c) => !sirenOk(c.siren) || !c.postal_code || !(c.street || c.address));
  const provider = providers.find((x) => x.id === p?.pdp);
  const saved = p ? data.secrets?.[p.environment] || {} : {};
  const credsOk = !!provider && provider.kinds.every((k) => saved[k.id]);
  const issueFrom = p ? issueDate(p.size) : null;

  const items: [boolean, string, string][] = [
    [!!p && sirenOk(p.siren) && (!p.siret || siretOk(p.siret)), 'SIREN and SIRET', p?.siren ? `SIREN ${p.siren}${p.siret ? ` · SIRET ${p.siret}` : ''}${sirenOk(p.siren) ? '' : ' (check digit does not match)'}` : 'Your 9-digit SIREN, and the SIRET of the establishment that invoices'],
    [frVatOk(vat), 'French VAT number', vat ? `${vat}${frVatOk(vat) ? '' : ' (key does not match)'}` : 'Add it under E-invoicing › Setup (seller details)'],
    [!!p?.legal_form && !!p?.rcs_city, 'Legal mentions', p?.legal_form ? `${p.legal_form}${p.share_capital ? `, capital ${Number(p.share_capital).toLocaleString('fr-FR')} €` : ''}${p.rcs_city ? `, RCS ${p.rcs_city}` : ''}` : 'Legal form, share capital and RCS city'],
    [!!p && p.size !== 'unknown', 'Company size and dates', p && p.size !== 'unknown' ? `Receive from ${formatDate(FR_DATES.receive)} · issue from ${issueFrom ? formatDate(issueFrom) : '?'}` : 'Your size decides when you must start issuing e-invoices'],
    [custGaps.length === 0, 'Customer SIREN and addresses', custGaps.length ? `${custGaps.length} French business customer${custGaps.length === 1 ? '' : 's'} missing a valid SIREN or a full address` : 'Every French business customer can be reached'],
    [!!p?.pdp, 'Registered platform', provider ? `${provider.name} (${p?.environment})` : 'Choose the plateforme agréée that sends and receives your invoices'],
    [credsOk, 'Platform login saved', provider ? (credsOk ? `${p?.environment} login saved in the vault` : `Add your ${provider.name} ${p?.environment} login`) : 'Choose a platform first'],
    [b2b.length > 0 && failing.length === 0, 'Recent invoices', b2b.length === 0 ? 'No business invoices or credit notes in the last 90 days to test' : `${b2b.length - failing.length} of ${b2b.length} would pass the French checks today`]
  ];
  const ready = items.filter((i) => i[0]).length;

  const download = (r: (typeof results)[number]) => {
    if (!r.doc) return;
    const { xml, filename } = build(r.doc, format);
    const url = URL.createObjectURL(new Blob([xml], { type: 'application/xml' }));
    const a = document.createElement('a'); a.href = url; a.download = filename; a.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  };
  const call = async (body: Record<string, unknown>) => api.post('/api/einvoice/france', { tenant: await currentTenantId(), ...body });
  const send = async (r: (typeof results)[number]) => {
    setBusyId(r.d.id);
    try {
      const out = await call({ action: 'send', kind: r.d.kind, ref: r.d.id });
      if (out.sent) toast.success('Sent to your platform', { detail: `${r.d.number}: ${statusLabel(out.flow?.status, out.flow?.status_code)}` });
      else toast.success('Ready and queued', { detail: out.flow?.error || 'It will be sent once the platform login is saved.' });
      await load();
    } catch (err: any) { toast.error('Not sent', { detail: err.message }); } finally { setBusyId(null); }
  };
  const refresh = async (f: Flow) => {
    setBusyId(f.id);
    try { await call({ action: 'refresh', flow: f.id }); await load(); }
    catch (err: any) { toast.error('Could not check the platform', { detail: err.message }); } finally { setBusyId(null); }
  };

  return (
    <div className="stack">
      <section className="card">
        <h3 className={e.title}>France e-invoicing readiness <span className="muted small">{ready} of {items.length} ready. From {formatDate(FR_DATES.receive)} every VAT-registered company in France must be able to receive e-invoices through a registered platform; large and mid-sized companies must also issue them from that date, and small companies and micro-businesses from {formatDate(FR_DATES.issueSmall)}.</span></h3>
        <ul className={e.checks}>
          {items.map(([ok, label, line]) => (
            <li key={label}><span className={`badge ${ok ? 'active' : 'pending'}`}>{ok ? 'Ready' : 'To do'}</span><strong>{label}</strong><span className="muted">{line}</span></li>
          ))}
        </ul>
        {topReasons.length > 0 && (
          <div className={e.sub}>
            <p className="small"><strong>{failing.length} of {b2b.length}</strong> recent business documents would be rejected today. Most common gaps:</p>
            <ul className="small">{topReasons.map(([k, n]) => <li key={k}>{k} <span className="muted">({n})</span></li>)}</ul>
          </div>
        )}
        <p className="muted small">Sales to private customers and to customers abroad are not e-invoiced: they are reported to the tax authority through your platform (e-reporting). Lifecycle statuses 200 (submitted), 210 (refused), 212 (paid) and 213 (rejected) also go to the tax authority.</p>
      </section>

      <section className="card">
        <h3 className={e.title}>Company details for French e-invoices {!editing && isManager && <button className="small ghost" onClick={() => setEditing(true)}>Edit</button>}
          {!editing && isManager && p?.pdp && <button className="small ghost" onClick={() => setCreds(true)}>Platform login</button>}</h3>
        {editing && isManager ? <ProfileForm overview={data} providers={providers} onDone={() => { setEditing(false); load(); }} onCancel={p ? () => setEditing(false) : undefined} />
          : p ? <p className="small">SIREN {p.siren || '?'}{p.siret ? ` · SIRET ${p.siret}` : ''} · {p.legal_form || 'no legal form'} · {SIZES.find((x) => x.id === p.size)?.label} · {p.format === 'ubl' ? 'UBL' : 'Factur-X / CII'} · {provider ? `${provider.name} (${p.environment})` : 'no platform'}</p>
          : <p className="muted small">A manager needs to add the company’s French details.</p>}
      </section>

      <section className="card table-wrap">
        <h3 className={e.title}>Customers <span className="muted small">Customers invoiced in the last year. French business customers need a SIREN and a full billing address; their electronic address is made from the SIREN unless they gave you another.</span></h3>
        {data.customers.length === 0 ? <p className="muted small">No customers invoiced in the last year.</p> : (
          <table>
            <thead><tr><th>Customer</th><th>SIREN</th><th>Electronic address</th><th>Address</th><th>Kind</th><th className="num">Invoices</th><th /></tr></thead>
            <tbody>{data.customers.slice(0, 100).map((c) => {
              const fr = (c.country || 'FR') === 'FR';
              return (
                <tr key={c.id}>
                  <td>{c.name}{!fr && <span className="muted small"> · {c.country}</span>}</td>
                  <td>{c.is_consumer || !fr ? <span className="muted">Not needed</span> : c.siren ? `${c.siren}${sirenOk(c.siren) ? '' : ' (invalid)'}` : <span className="muted">Missing</span>}</td>
                  <td className="small">{c.electronic_address || (sirenOk(c.siren) ? <span className="muted">0225:{c.siren}</span> : '')}</td>
                  <td>{c.postal_code ? `${c.postal_code} ${c.city || ''}` : <span className="muted">No postcode</span>}</td>
                  <td className="small">{c.is_consumer ? 'Private (e-reporting)' : !fr ? 'Abroad (e-reporting)' : 'Business'}</td>
                  <td className="num">{c.invoices}</td>
                  <td>{canEdit && <button className="small ghost" onClick={() => setBuyer(c)}>Edit</button>}</td>
                </tr>);
            })}
            </tbody>
          </table>
        )}
      </section>

      <section className="card table-wrap">
        <h3 className={e.title}>Recent invoices as {format === 'ubl' ? 'UBL' : 'Factur-X / CII'} <span className="muted small">Last 90 days. Download the XML, or send it through your platform.</span></h3>
        {results.length === 0 ? <p className="muted small">No invoices or credit notes in the last 90 days.</p> : (
          <table>
            <thead><tr><th>Document</th><th>Date</th><th>Customer</th><th>Check</th><th>Platform</th><th /></tr></thead>
            <tbody>{results.slice(0, 50).map((r) => {
              const consumer = !!r.doc?.buyer.consumer;
              const flow = r.d.flow;
              return (
                <tr key={r.d.id}>
                  <td>{r.d.kind === 'credit_note' ? 'Credit note' : 'Invoice'} {r.d.number}{r.doc && <span className="muted small"> · {r.doc.process}</span>}</td>
                  <td>{r.d.issue_date ? formatDate(r.d.issue_date) : ''}</td>
                  <td>{r.d.buyer?.name}</td>
                  <td>{consumer ? <span className="badge pending">E-reporting</span> : r.check.ok ? <span className="badge active">Passes</span>
                    : <span title={r.check.missing.map((m) => m.label).join('\n')}><span className="badge failed">{r.check.missing.length} to fix</span> <span className="muted small">{r.check.missing[0]?.label}</span></span>}</td>
                  <td>{flow ? <span className={`badge ${badge(flow.status)}`}>{statusLabel(flow.status, flow.status_code)}</span> : <span className="muted small">Not sent</span>}</td>
                  <td className="row-actions">
                    <button className="small ghost" disabled={!r.doc} onClick={() => download(r)}>XML</button>
                    {isManager && !consumer && <button className="small" disabled={!r.check.ok || busyId === r.d.id || (!!flow && !['queued', 'failed', 'rejected'].includes(flow.status))} onClick={() => send(r)}>Send</button>}
                  </td>
                </tr>);
            })}
            </tbody>
          </table>
        )}
      </section>

      <section className="card table-wrap">
        <h3 className={e.title}>Sent through your platform <span className="muted small">Each status the platform reports, from 200 (submitted) to 212 (paid)</span></h3>
        {data.flows.length === 0 ? <p className="muted small">Nothing sent yet.</p> : (
          <table>
            <thead><tr><th>Document</th><th>Status</th><th>History</th><th>Updated</th><th /></tr></thead>
            <tbody>{data.flows.map((f) => (
              <tr key={f.id}>
                <td>{f.number} <span className="muted small">{f.pdp} · {f.environment} · {f.format === 'ubl' ? 'UBL' : 'CII'}</span></td>
                <td><span className={`badge ${badge(f.status)}`}>{statusLabel(f.status, f.status_code)}</span></td>
                <td className="small">{f.lifecycle.length ? f.lifecycle.map((x) => <span key={`${x.code}${x.at}`} title={LIFECYCLE[x.code]?.label}>{x.code}{x.message ? `: ${x.message}` : ''} </span>) : (f.error || '')}</td>
                <td>{formatDate(f.updated_at)}</td>
                <td>{f.provider_ref && isManager && <button className="small ghost" disabled={busyId === f.id} onClick={() => refresh(f)}>Check status</button>}</td>
              </tr>))}
            </tbody>
          </table>
        )}
      </section>

      {buyer && <BuyerForm customer={buyer} onClose={() => setBuyer(null)} onSaved={load} />}
      {creds && provider && p && <CredentialsForm country="FR" provider={provider} environment={p.environment} saved={saved} onClose={() => setCreds(false)} onSaved={load} />}
    </div>
  );
}

function ProfileForm({ overview, providers, onDone, onCancel }: { overview: Overview; providers: Provider[]; onDone: () => void; onCancel?: () => void }) {
  const p = overview.profile || ({} as Profile);
  const keys = ['siren', 'siret', 'legal_form', 'share_capital', 'rcs_city', 'default_category', 'size', 'electronic_address', 'late_penalty', 'early_discount', 'pdp', 'environment', 'format'];
  const [form, setForm] = useState<Record<string, string>>(() => {
    const f: Record<string, string> = {};
    for (const k of keys) f[k] = p[k] == null ? '' : String(p[k]);
    if (!f.siren) { const v = String(overview.eu_seller?.vat_id || overview.branding.tax_number || '').replace(/\s/g, ''); if (/^FR..\d{9}$/i.test(v)) f.siren = v.slice(-9); }
    for (const [k, v] of [['default_category', 'services'], ['size', 'unknown'], ['environment', 'sandbox'], ['format', 'cii']]) if (!f[k]) f[k] = v;
    return f;
  });
  const [debits, setDebits] = useState(!!p.vat_on_debits);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((f) => ({ ...f, [k]: v }));
  const submit = (ev: FormEvent) => {
    ev.preventDefault();
    run(async () => {
      try {
        await rpc('einvoice', 'fr_save_profile', { p_data: { ...form, vat_on_debits: debits } });
        toast.success('Saved', { detail: 'Your French e-invoicing details are saved' });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  const text = (k: string, label: string, hint?: string, extra: Record<string, any> = {}) => (
    <label>{label}<input value={form[k]} maxLength={300} onChange={(ev) => set(k, ev.target.value)} {...extra} />{hint && <span className="muted small">{hint}</span>}</label>
  );
  return (
    <form onSubmit={submit}>
      <div className="form-grid">
        {text('siren', 'SIREN', '9 digits', { required: true, inputMode: 'numeric', maxLength: 11 })}
        {text('siret', 'SIRET of the invoicing establishment', '14 digits, starting with the SIREN', { inputMode: 'numeric', maxLength: 17 })}
        {text('legal_form', 'Legal form', 'For example SAS, SARL, SA, EI')}
        {text('share_capital', 'Share capital (EUR)', undefined, { inputMode: 'decimal' })}
        {text('rcs_city', 'RCS city', 'The commercial court registry, like Paris')}
        <label>Company size<select value={form.size} onChange={(ev) => set('size', ev.target.value)}>{SIZES.map((x) => <option key={x.id} value={x.id}>{x.label}</option>)}</select>
          <span className="muted small">Decides when you must start issuing e-invoices</span></label>
        <label>What you usually sell<select value={form.default_category} onChange={(ev) => set('default_category', ev.target.value)}>
          <option value="services">Services</option><option value="goods">Goods</option><option value="mixed">Goods and services</option></select></label>
        <label className="checkbox"><input type="checkbox" checked={debits} onChange={(ev) => setDebits(ev.target.checked)} /> VAT on debits (option pour le paiement de la TVA d’après les débits)</label>
        {text('electronic_address', 'Your electronic address', 'Leave empty to use 0225:your SIREN from the directory')}
        {text('late_penalty', 'Late-payment penalty wording', 'Leave empty for the standard wording (three times the legal interest rate)')}
        {text('early_discount', 'Early-payment discount wording', 'Leave empty for “no discount for early payment”')}
        <label>File format<select value={form.format} onChange={(ev) => set('format', ev.target.value)}>
          <option value="cii">Factur-X / CII (recommended)</option><option value="ubl">UBL</option></select></label>
        <label>Registered platform<select value={form.pdp} onChange={(ev) => set('pdp', ev.target.value)}>
          <option value="">Choose later</option>{providers.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></label>
        {form.pdp && <label>Platform environment<select value={form.environment} onChange={(ev) => set('environment', ev.target.value)}>
          <option value="sandbox">Sandbox (tests only, nothing reaches customers)</option><option value="production">Production</option></select></label>}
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
    country: customer.country || 'FR', vat_number: customer.vat_number || '', siren: customer.siren || '', siret: customer.siret || '',
    electronic_address: customer.electronic_address || '', street: customer.street || customer.address || '', postal_code: customer.postal_code || '', city: customer.city || '',
    treatment: customer.treatment || 'domestic', delivery_street: customer.delivery_street || '', delivery_city: customer.delivery_city || '',
    delivery_postal_code: customer.delivery_postal_code || '', delivery_country: customer.delivery_country || ''
  });
  const [consumer, setConsumer] = useState(customer.is_consumer);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((f) => ({ ...f, [k]: v }));
  const fr = form.country.toUpperCase() === 'FR';
  const submit = (ev: FormEvent) => {
    ev.preventDefault();
    run(async () => {
      try {
        await rpc('einvoice', 'fr_save_buyer', { p_customer: customer.id, p_data: { ...form, is_consumer: consumer } });
        toast.success('Saved', { detail: `${customer.name} is ready for French e-invoices` });
        onSaved(); onClose();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`French e-invoice details for ${customer.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Country<input required maxLength={2} value={form.country} onChange={(ev) => set('country', ev.target.value.toUpperCase())} /><span className="muted small">Two letters, like FR</span></label>
          <label className="checkbox"><input type="checkbox" checked={consumer} onChange={(ev) => setConsumer(ev.target.checked)} /> Private customer (no e-invoice; the sale goes into e-reporting)</label>
          {fr && !consumer && <label>SIREN<input inputMode="numeric" maxLength={11} value={form.siren} onChange={(ev) => set('siren', ev.target.value)} /></label>}
          {fr && !consumer && <label>SIRET (optional)<input inputMode="numeric" maxLength={17} value={form.siret} onChange={(ev) => set('siret', ev.target.value)} /></label>}
          {!consumer && <label>VAT number<input maxLength={30} value={form.vat_number} onChange={(ev) => set('vat_number', ev.target.value.toUpperCase())} /></label>}
          {fr && !consumer && <label>Electronic address (optional)<input maxLength={120} value={form.electronic_address} onChange={(ev) => set('electronic_address', ev.target.value)} />
            <span className="muted small">Leave empty to use 0225:SIREN from the directory</span></label>}
          <label>Street<input maxLength={100} value={form.street} onChange={(ev) => set('street', ev.target.value)} /></label>
          <label>Postcode<input maxLength={10} value={form.postal_code} onChange={(ev) => set('postal_code', ev.target.value)} /></label>
          <label>City<input maxLength={60} value={form.city} onChange={(ev) => set('city', ev.target.value)} /></label>
          {!consumer && <label>VAT<select value={form.treatment} onChange={(ev) => set('treatment', ev.target.value)}>
            <option value="domestic">Standard</option><option value="reverse_charge">Reverse charge (autoliquidation)</option>
            <option value="intra_eu">Intra-EU supply</option><option value="export">Export</option></select></label>}
          <label>Delivery street (if different)<input maxLength={100} value={form.delivery_street} onChange={(ev) => set('delivery_street', ev.target.value)} /></label>
          <label>Delivery postcode<input maxLength={10} value={form.delivery_postal_code} onChange={(ev) => set('delivery_postal_code', ev.target.value)} /></label>
          <label>Delivery city<input maxLength={60} value={form.delivery_city} onChange={(ev) => set('delivery_city', ev.target.value)} /></label>
          <label>Delivery country<input maxLength={2} value={form.delivery_country} onChange={(ev) => set('delivery_country', ev.target.value.toUpperCase())} /></label>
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

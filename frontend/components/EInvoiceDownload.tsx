import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { build, check, CATEGORY_LABEL, fromData, FORMATS, totals, type EnData, type EnFormat, type EnGap } from '@/lib/en16931';
import useSubmit from '@/lib/useSubmit';

// "Download e-invoice" for an invoice or credit note (migration 990): XRechnung, ZUGFeRD / Factur-X XML or Peppol BIS.
// It checks what each format needs first and asks only for what is missing, then builds the XML in the browser.
// "Email as XRechnung" sends it through the same invoice email queue as "Email invoice" (Germany allows e-invoices by
// email between businesses). Sending over the Peppol network itself needs an access point (E-invoicing gateway).

type Kind = 'invoice' | 'credit_note';

const SELLER_FIELDS: { k: string; label: string; hint?: string }[] = [
  { k: 'legal_name', label: 'Registered company name' },
  { k: 'trading_name', label: 'Trading name (if different)' },
  { k: 'street', label: 'Street and number' },
  { k: 'postal_code', label: 'Postal code' },
  { k: 'city', label: 'City' },
  { k: 'country', label: 'Country code', hint: 'Two letters, like DE or BE' },
  { k: 'vat_id', label: 'VAT number', hint: 'With country letters, like DE123456789' },
  { k: 'tax_number', label: 'Tax number (Steuernummer)', hint: 'Germany: only if you have no VAT number' },
  { k: 'legal_id', label: 'Company registration number', hint: 'Handelsregister or Belgian enterprise number' },
  { k: 'endpoint_id', label: 'Your Peppol ID', hint: 'Like 0208:0123456789 or 9930:DE123456789' },
  { k: 'contact_name', label: 'Contact person' },
  { k: 'phone', label: 'Contact phone' },
  { k: 'email', label: 'Contact email' },
  { k: 'iban', label: 'IBAN', hint: 'Where customers pay you' },
  { k: 'bic', label: 'BIC (optional)' },
  { k: 'account_name', label: 'Account holder (optional)' },
  { k: 'payment_terms', label: 'Payment terms (optional)', hint: 'Shown on every e-invoice, like "30 days net"' }
];
// eu_data names the company name "name"; the saved settings call it legal_name
const sellerKey = (field: string) => (field === 'name' ? 'legal_name' : field);

const BUYER_FIELDS: { k: string; label: string; hint?: string }[] = [
  { k: 'country', label: 'Customer country code', hint: 'Two letters, like DE or BE' },
  { k: 'street', label: 'Customer street and number' },
  { k: 'postal_code', label: 'Customer postal code' },
  { k: 'city', label: 'Customer city' },
  { k: 'vat_id', label: 'Customer VAT number', hint: 'Like BE0123456749' },
  { k: 'email', label: 'Customer email (for invoices)' },
  { k: 'endpoint_id', label: 'Customer Peppol ID', hint: 'Like 0208:0123456749. Ask your customer or look it up in the Peppol directory' },
  { k: 'buyer_reference', label: 'Buyer reference or Leitweg-ID', hint: 'German public buyers give you a Leitweg-ID, like 04011000-12345-34' }
];

const TREATMENTS = [
  { v: '', label: 'Normal: use the tax rates on the invoice' },
  { v: 'reverse_charge', label: 'Reverse charge (customer pays the VAT)' },
  { v: 'intra_eu', label: 'Intra-EU supply of goods (0%)' },
  { v: 'export', label: 'Export outside the EU (0%)' }
];

const pickFormat = (d: EnData): EnFormat => {
  const s = d.seller.country, b = d.buyer.country;
  if (s === 'DE' && (b === 'DE' || !b)) return 'xrechnung';
  if (d.buyer.endpoint_id || s === 'BE' || b === 'BE') return 'peppol';
  return s === 'FR' ? 'zugferd' : 'xrechnung';
};

const saveFile = (xml: string, filename: string) => {
  const url = URL.createObjectURL(new Blob([xml], { type: 'application/xml' }));
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
};

export default function EInvoiceDownload({ kind, refId, label, className, canEmail = true }: {
  kind: Kind; refId: string; label?: string; className?: string; canEmail?: boolean;
}) {
  const [open, setOpen] = useState(false);
  return (
    <>
      <button type="button" className={className} onClick={() => setOpen(true)}>{label || 'Download e-invoice'}</button>
      {open && <EInvoiceDialog kind={kind} refId={refId} canEmail={canEmail} onClose={() => setOpen(false)} />}
    </>
  );
}

function EInvoiceDialog({ kind, refId, canEmail, onClose }: { kind: Kind; refId: string; canEmail: boolean; onClose: () => void }) {
  const [data, setData] = useState<EnData | null>(null);
  const [error, setError] = useState('');
  const [format, setFormat] = useState<EnFormat | null>(null);
  const [order, setOrder] = useState('');
  const [fix, setFix] = useState<{ seller: Record<string, string>; buyer: Record<string, string> }>({ seller: {}, buyer: {} });
  const [editBuyer, setEditBuyer] = useState(false);
  const [emailing, setEmailing] = useState(false);
  const [to, setTo] = useState('');
  const [note, setNote] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(() => rpc<EnData>('einvoice', 'eu_data', { p_kind: kind, p_ref: refId })
    .then((d) => { setData(d); setFormat((f) => f || pickFormat(d)); setTo((t) => t || d.buyer.email || ''); setError(''); })
    .catch((err) => setError(err.message)), [kind, refId]);
  useEffect(() => { load(); }, [load]);

  const doc = useMemo(() => (data ? fromData(data, { order_reference: order }) : null), [data, order]);
  const result = useMemo(() => (doc && format ? check(doc, format) : null), [doc, format]);
  const sum = useMemo(() => (doc ? totals(doc) : null), [doc]);
  const gaps = result?.missing || [];
  const sellerGaps = gaps.filter((g) => g.who === 'seller');
  const buyerGaps = gaps.filter((g) => g.who === 'buyer');
  const buyerShown = editBuyer ? BUYER_FIELDS.map((f) => f.k) : buyerGaps.map((g) => g.field);
  const value = (who: 'seller' | 'buyer', k: string) => {
    if (fix[who][k] !== undefined) return fix[who][k];
    const src: any = who === 'seller' ? data?.seller : data?.buyer;
    return String((who === 'seller' && k === 'legal_name' ? src?.name : src?.[k]) ?? '');
  };
  const set = (who: 'seller' | 'buyer', k: string, v: string) => setFix((f) => ({ ...f, [who]: { ...f[who], [k]: v } }));

  const saveFixes = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        if (Object.keys(fix.seller).length) {
          // Keep what is already known (saved or from the company's branding) and add the new answers
          const saved = (await rpc<Record<string, string> | null>('einvoice', 'eu_seller_get')) || {};
          const known: Record<string, string> = {};
          for (const f of SELLER_FIELDS) known[f.k] = value('seller', f.k);
          await rpc('einvoice', 'eu_save_seller', { p_data: { ...known, ...Object.fromEntries(Object.entries(saved).filter(([, v]) => v != null)), ...fix.seller } });
        }
        if (Object.keys(fix.buyer).length) {
          if (!data?.customer_id) throw new Error('This invoice has no customer record. Pick a customer on the invoice first.');
          const payload: Record<string, string> = { ...fix.buyer };
          if (!payload.country) payload.country = value('buyer', 'country');
          await rpc('einvoice', 'eu_save_buyer', { p_customer: data.customer_id, p_data: payload });
        }
        setFix({ seller: {}, buyer: {} });
        setEditBuyer(false);
        await load();
        toast.success('Details saved');
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const download = () => {
    if (!doc || !format) return;
    const { xml, filename } = build(doc, format);
    saveFile(xml, filename);
    toast.success(`${filename} downloaded`, { detail: format === 'peppol' ? 'To send it over Peppol you need an access point. Turn one on in E-invoicing gateway.' : undefined });
  };

  const email = (event: FormEvent) => {
    event.preventDefault();
    if (!doc || !format) return;
    return run(async () => {
      try {
        const { xml } = build(doc, format);
        const res = await rpc<{ to: string; file: string }>('einvoice', 'eu_email', { p_kind: kind, p_ref: refId, p_format: format, p_xml: xml, p_to: to || null, p_message: note || null });
        toast.success('E-invoice queued', { detail: `${res.file} goes to ${res.to} within 5 minutes.` });
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const noun = kind === 'credit_note' ? 'credit note' : 'invoice';
  const treatment = value('buyer', 'vat_treatment');

  return (
    <Modal title={`Download e-${noun}`} onClose={onClose}>
      {!data && !error && <SkeletonText lines={6} />}
      {!data && error && <ErrorNotice title="The e-invoice could not be prepared" message={error} onRetry={() => { setError(''); load(); }} />}
      {data && doc && format && result && sum && (
        <div className="stack">
          <fieldset>
            <legend>Format</legend>
            {FORMATS.map((f) => (
              <label key={f.id} style={{ display: 'block', marginBottom: 6 }}>
                <input type="radio" name="einvoice-format" checked={format === f.id} onChange={() => { setFormat(f.id); setEmailing(false); }} /> <strong>{f.label}</strong>
                <span className="muted small"> {f.detail}</span>
              </label>
            ))}
          </fieldset>

          <p className="muted small" style={{ margin: 0 }}>
            {data.number}: {sum.groups.map((g) => `${CATEGORY_LABEL[g.category]}${g.category === 'S' ? ` ${g.rate}%` : ''}`).join(', ') || 'no lines'}.
            Total {sum.gross.toFixed(2)} {doc.currency}{kind === 'invoice' ? `, supply date ${doc.delivery_date}` : ''}.
          </p>

          {result.warnings.map((w) => <p key={w} className="notice" role="note" style={{ margin: 0 }}>{w}</p>)}

          {(gaps.length > 0 || editBuyer) && (
            <form onSubmit={saveFixes}>
              {gaps.length > 0 && <>
                <p style={{ marginTop: 0 }}><strong>{gaps.length === 1 ? 'One thing is' : `${gaps.length} things are`} missing before this file is valid:</strong></p>
                <ul>{gaps.map((g: EnGap) => <li key={`${g.who}.${g.field}`}>{g.label}</li>)}</ul>
              </>}
              {sellerGaps.length > 0 && (
                <>
                  <p className="small muted">Your company (saved once, used on every e-invoice. Managers and owners can save these.)</p>
                  <div className="form-grid">
                    {SELLER_FIELDS.filter((f) => sellerGaps.some((g) => sellerKey(g.field) === f.k)).map((f) => (
                      <label key={f.k}>{f.label}{f.hint && <span className="muted small"> {f.hint}</span>}
                        <input value={value('seller', f.k)} onChange={(e) => set('seller', f.k, e.target.value)} />
                      </label>
                    ))}
                  </div>
                </>
              )}
              {buyerShown.length > 0 && (
                <>
                  <p className="small muted">{data.buyer.name || 'The customer'} (saved on the customer for next time)</p>
                  <div className="form-grid">
                    {BUYER_FIELDS.filter((f) => buyerShown.includes(f.k)).map((f) => (
                      <label key={f.k}>{f.label}{f.hint && <span className="muted small"> {f.hint}</span>}
                        <input value={value('buyer', f.k)} onChange={(e) => set('buyer', f.k, e.target.value)} />
                      </label>
                    ))}
                    {editBuyer && (
                      <label>How VAT applies to this customer
                        <select value={treatment} onChange={(e) => set('buyer', 'vat_treatment', e.target.value)}>
                          {TREATMENTS.map((t) => <option key={t.v} value={t.v}>{t.label}</option>)}
                        </select>
                      </label>
                    )}
                  </div>
                </>
              )}
              <div className="form-actions">
                <button className="primary" disabled={busy || (!Object.keys(fix.seller).length && !Object.keys(fix.buyer).length)}>Save and check again</button>
                {editBuyer && <button type="button" onClick={() => { setEditBuyer(false); setFix((f) => ({ ...f, buyer: {} })); }}>Cancel</button>}
              </div>
            </form>
          )}

          {!editBuyer && <p className="small" style={{ margin: 0 }}><button type="button" className="link" onClick={() => setEditBuyer(true)}>Change the customer’s e-invoice details</button> (address, VAT number, Peppol ID, reverse charge)</p>}

          <label>Customer’s purchase order number (optional)
            <input value={order} maxLength={100} onChange={(e) => setOrder(e.target.value)} />
          </label>

          <ErrorNotice message={error} />

          {emailing ? (
            <form onSubmit={email}>
              <label>Send to<input type="email" required value={to} onChange={(e) => setTo(e.target.value)} placeholder="invoices@customer.de" /></label>
              <label style={{ marginTop: 12 }}>Your note (optional, replaces the opening line)<textarea rows={2} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} /></label>
              <p className="muted small">The usual {noun} email goes out with the {FORMATS.find((f) => f.id === format)!.label} file attached.</p>
              <div className="form-actions">
                <button className="primary" disabled={busy || !result.ok || !to.trim()}>Send</button>
                <button type="button" onClick={() => setEmailing(false)}>Back</button>
              </div>
            </form>
          ) : (
            <div className="form-actions">
              <button className="primary" disabled={!result.ok} onClick={download}>Download {FORMATS.find((f) => f.id === format)!.label}</button>
              {canEmail && format === 'xrechnung' && <button disabled={!result.ok} onClick={() => setEmailing(true)}>Email as XRechnung</button>}
              <button type="button" onClick={onClose}>Close</button>
            </div>
          )}
          {format === 'peppol' && <p className="muted small" style={{ margin: 0 }}>Belgium requires Peppol between businesses since 1 January 2026. This file is ready for any Peppol access point; sending it over the network needs one (E-invoicing gateway).</p>}
          {format === 'zugferd' && <p className="muted small" style={{ margin: 0 }}>This is the structured XML on its own (EN 16931 profile), which counts as an e-invoice. A combined PDF with the XML inside is not made yet.</p>}
        </div>
      )}
    </Modal>
  );
}

// The company's EU e-invoice details, for the E-invoicing gateway page
export function EuSellerForm({ manager }: { manager: boolean }) {
  const [form, setForm] = useState<Record<string, string> | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => {
    rpc<Record<string, string | null> | null>('einvoice', 'eu_seller_get')
      .then((r) => setForm(Object.fromEntries(SELLER_FIELDS.map((f) => [f.k, String(r?.[f.k] ?? '')]))))
      .catch((err) => { setError(err.message); setForm({}); });
  }, []);
  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('einvoice', 'eu_save_seller', { p_data: form });
        setError('');
        toast.success('E-invoice details saved');
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  if (!form) return <SkeletonText lines={4} />;
  return (
    <form onSubmit={save}>
      <div className="form-grid">
        {SELLER_FIELDS.map((f) => (
          <label key={f.k}>{f.label}{f.hint && <span className="muted small"> {f.hint}</span>}
            <input value={form[f.k] || ''} disabled={!manager} onChange={(e) => setForm({ ...form, [f.k]: e.target.value })} />
          </label>
        ))}
      </div>
      <ErrorNotice message={error} />
      {manager ? <div className="form-actions"><button className="primary" disabled={busy}>Save details</button></div>
        : <p className="muted small">Ask an owner, admin or manager to change these.</p>}
    </form>
  );
}

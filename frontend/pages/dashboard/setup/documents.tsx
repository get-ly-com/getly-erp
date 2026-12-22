// Setup > Documents: the letterhead on every invoice, credit note, quote, contract, purchase order, receipt and payslip,
// and the cover and closing pages of quotes and contracts.
// accounting.document_branding / save_document_branding / reset_document_branding (migrations 870 and 9220).
// Logos go to the public doc-logos bucket at <tenant>/<random>.<ext>; only owners and admins can upload.
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import BrandedDocument, { Branding, COVER_KINDS, DEFAULT_OPTIONS, DOC_KINDS, DocKind, DocOptions, clearBrandingCache, logoUrl } from '@/components/BrandedDocument';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { formatDate, money, today } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function DocumentsSetup() {
  return <AppShell><DocumentsApp /></AppShell>;
}

const LOGO_TYPES: Record<string, string> = { 'image/png': 'png', 'image/jpeg': 'jpg', 'image/webp': 'webp' };
const TEXT_FIELDS = ['legal_name', 'address', 'tax_label', 'tax_number', 'registration_number', 'phone', 'email', 'website',
  'bank_details', 'payment_terms', 'footer_note'] as const;

const removeLogo = (path: string | null | undefined) => {
  if (path) getSupabase().storage.from('doc-logos').remove([path]).catch(() => undefined);
};

function DocumentsApp() {
  const account = useAccount();
  const [saved, setSaved] = useState<Branding | null>(null);
  const [draft, setDraft] = useState<Branding | null>(null);
  const [kind, setKind] = useState<DocKind>('invoice');
  const [error, setError] = useState('');
  const [uploading, setUploading] = useState(false);
  const [dirty, setDirty] = useState(false);
  const { busy, run } = useSubmit();

  const load = () => rpc<Branding>('accounting', 'document_branding', {})
    .then((b) => { setSaved(b); setDraft(b); setDirty(false); setError(''); })
    .catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const canEdit = Boolean(saved?.can_edit ?? account?.isManager);
  const set = (field: keyof Branding, value: any) => { setDraft((d) => (d ? { ...d, [field]: value } : d)); setDirty(true); };
  const setOpt = (field: keyof DocOptions, value: any) => {
    setDraft((d) => (d ? { ...d, options: { ...d.options, [kind]: { ...DEFAULT_OPTIONS[kind], ...d.options?.[kind], [field]: value } } } : d));
    setDirty(true);
  };

  const upload = async (file: File | undefined) => {
    if (!file || !draft) return;
    const ext = LOGO_TYPES[file.type];
    if (!ext) { toast.error('Use a PNG, JPG or WebP image'); return; }
    if (file.size > 1024 * 1024) { toast.error('Keep the logo under 1 MB'); return; }
    setUploading(true);
    try {
      const tenant = await currentTenantId();
      const path = `${tenant}/${crypto.randomUUID()}.${ext}`;
      const { error: err } = await getSupabase().storage.from('doc-logos').upload(path, file, { contentType: file.type });
      if (err) throw err;
      // A logo uploaded earlier in this visit but never saved is not needed any more
      if (draft.logo_path && draft.logo_path !== saved?.logo_path) removeLogo(draft.logo_path);
      set('logo_path', path);
    } catch (err: any) {
      toast.error('Could not upload the logo', { detail: err.message });
    } finally {
      setUploading(false);
    }
  };

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!draft) return;
    return run(async () => {
      try {
        const payload: Record<string, any> = { accent_color: draft.accent_color, paper: draft.paper, logo_path: draft.logo_path, options: draft.options };
        TEXT_FIELDS.forEach((field) => { payload[field] = draft[field] ?? ''; });
        const next = await rpc<Branding>('accounting', 'save_document_branding', { p_data: payload });
        if (saved?.logo_path && saved.logo_path !== next.logo_path) removeLogo(saved.logo_path);
        clearBrandingCache();
        setSaved(next); setDraft(next); setDirty(false);
        // Before migration 9220 the database keeps the letterhead but not the newer documents and pages
        if (!next.options?.contract) toast.info('Letterhead saved, but not every setting', { detail: 'Credit note, contract, cover and closing page settings can’t be saved yet.' });
        else toast.success('Documents updated', { detail: 'Everything you print now uses this letterhead.' });
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const reset = () => run(async () => {
    if (!(await confirmDialog('Go back to the plain letterhead? Your logo, addresses, bank details and document options will be removed.'))) return;
    try {
      const res = await rpc<{ removed_logo: string | null; branding: Branding }>('accounting', 'reset_document_branding', {});
      removeLogo(res.removed_logo);
      if (draft?.logo_path && draft.logo_path !== res.removed_logo) removeLogo(draft.logo_path);
      clearBrandingCache();
      setSaved(res.branding); setDraft(res.branding); setDirty(false);
      toast.success('Letterhead reset');
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (!draft) {
    return (
      <div className="stack">
        <div className="page-head"><div><h1>Documents</h1></div></div>
        {error ? <ErrorNotice message={error} onRetry={() => { load(); }} /> : <div className="card"><SkeletonText lines={8} /></div>}
      </div>
    );
  }

  const opt = { ...DEFAULT_OPTIONS[kind], ...draft.options?.[kind] };
  const field = (name: (typeof TEXT_FIELDS)[number], label: string, props: { rows?: number; max: number; placeholder?: string; type?: string }) => (
    <label>{label}
      {props.rows
        ? <textarea rows={props.rows} maxLength={props.max} placeholder={props.placeholder} value={(draft[name] as string) || ''} disabled={!canEdit} onChange={(e) => set(name, e.target.value)} />
        : <input type={props.type || 'text'} maxLength={props.max} placeholder={props.placeholder} value={(draft[name] as string) || ''} disabled={!canEdit} onChange={(e) => set(name, e.target.value)} />}
    </label>
  );

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Documents</h1>
          <p className="muted">The letterhead on your invoices, credit notes, quotes, contracts, purchase orders, receipts and payslips. Print any of them, or choose Save as PDF in the print window for an A4 PDF.</p>
        </div>
        {canEdit && (
          <div className="row-actions">
            {saved?.saved && <button type="button" className="danger" disabled={busy} onClick={reset}>Reset to plain</button>}
            <button type="submit" form="documents-form" className="primary" disabled={busy || !dirty}>{busy ? 'Saving…' : 'Save'}</button>
          </div>
        )}
      </div>

      <ErrorNotice message={error} />
      {!canEdit && <p className="muted">Only owners and admins can change the letterhead. You can see how it looks.</p>}
      {!saved?.saved && <p className="muted">Nothing saved yet. The fields below are filled from your company and e-invoicing details where we have them.</p>}

      <div style={{ display: 'grid', gap: 16, gridTemplateColumns: 'repeat(auto-fit, minmax(min(100%, 420px), 1fr))', alignItems: 'start' }}>
        <form id="documents-form" className="stack" onSubmit={save}>
          <section className="card stack">
            <h2>Logo and colour</h2>
            <div className="row-actions" style={{ alignItems: 'center' }}>
              {draft.logo_path
                ? <img src={logoUrl(draft.logo_path)} alt="Your logo" style={{ maxHeight: 56, maxWidth: 180, objectFit: 'contain' }} />
                : <span className="muted">No logo yet</span>}
              {canEdit && (
                <>
                  <label className="button small" style={{ cursor: 'pointer' }}>
                    {uploading ? 'Uploading…' : draft.logo_path ? 'Change logo' : 'Upload logo'}
                    <input type="file" accept="image/png,image/jpeg,image/webp" className="sr-only" disabled={uploading} onChange={(e) => { upload(e.target.files?.[0]); e.target.value = ''; }} />
                  </label>
                  {draft.logo_path && <button type="button" className="small" onClick={() => set('logo_path', null)}>Remove</button>}
                </>
              )}
            </div>
            <p className="muted small">PNG, JPG or WebP, under 1 MB. A wide logo on a white or clear background prints best. The logo file can be opened by anyone with its link, as it goes on documents you send out.</p>
            <div className="form-grid">
              <label>Accent colour
                <span className="row-actions" style={{ alignItems: 'center' }}>
                  <input type="color" aria-label="Accent colour" value={draft.accent_color} disabled={!canEdit} onChange={(e) => set('accent_color', e.target.value)} style={{ width: 48, padding: 2 }} />
                  <input aria-label="Accent colour code" maxLength={7} value={draft.accent_color} disabled={!canEdit} onChange={(e) => set('accent_color', e.target.value.toLowerCase())} style={{ maxWidth: 110 }} />
                </span>
              </label>
              <label>Paper size
                <select value={draft.paper} disabled={!canEdit} onChange={(e) => set('paper', e.target.value)}>
                  <option value="A4">A4</option>
                  <option value="Letter">US Letter</option>
                </select>
              </label>
            </div>
          </section>

          <section className="card stack">
            <h2>Seller details</h2>
            <div className="form-grid">
              {field('legal_name', 'Legal name', { max: 200 })}
              {field('registration_number', 'Registration number', { max: 60, placeholder: 'Company or trade licence number' })}
              {field('tax_label', 'Tax number label', { max: 40, placeholder: 'VAT number, TRN, GSTIN, NTN' })}
              {field('tax_number', 'Tax number', { max: 50 })}
              {field('phone', 'Phone', { max: 40, type: 'tel' })}
              {field('email', 'Email', { max: 200, type: 'email' })}
              {field('website', 'Website', { max: 200 })}
            </div>
            {field('address', 'Address', { rows: 3, max: 500 })}
          </section>

          <section className="card stack">
            <h2>Payment details</h2>
            {field('bank_details', 'Bank details', { rows: 3, max: 600, placeholder: 'Bank name, account name, IBAN, SWIFT' })}
            {field('payment_terms', 'Payment terms', { rows: 2, max: 600, placeholder: 'For example: payment due within 30 days of the invoice date' })}
            {field('footer_note', 'Footer note', { rows: 2, max: 400, placeholder: 'For example: thank you for your business' })}
          </section>

          <section className="card stack">
            <h2>Each document</h2>
            <Segmented label="Document" size="sm" value={kind} onChange={setKind} options={DOC_KINDS} />
            <div className="form-grid">
              <label>Title<input maxLength={40} value={opt.title} disabled={!canEdit} onChange={(e) => setOpt('title', e.target.value)} /></label>
            </div>
            <div className="stack" style={{ gap: 6 }}>
              <label className="check"><input type="checkbox" checked={opt.show_logo} disabled={!canEdit} onChange={(e) => setOpt('show_logo', e.target.checked)} /> Show the logo</label>
              <label className="check"><input type="checkbox" checked={opt.show_tax_number} disabled={!canEdit} onChange={(e) => setOpt('show_tax_number', e.target.checked)} /> Show tax and registration numbers</label>
              <label className="check"><input type="checkbox" checked={opt.show_bank} disabled={!canEdit} onChange={(e) => setOpt('show_bank', e.target.checked)} /> Show bank details</label>
              <label className="check"><input type="checkbox" checked={opt.show_terms} disabled={!canEdit} onChange={(e) => setOpt('show_terms', e.target.checked)} /> Show payment terms</label>
            </div>
            <label>Note on every {DOC_KINDS.find((k) => k.value === kind)?.label.toLowerCase()}
              <textarea rows={2} maxLength={400} value={opt.note} disabled={!canEdit} onChange={(e) => setOpt('note', e.target.value)} />
            </label>
            {COVER_KINDS.includes(kind) && <CoverFields kind={kind} options={opt} disabled={!canEdit} onChange={setOpt} />}
          </section>
        </form>

        <section className="stack" aria-label="Preview" style={{ position: 'sticky', top: 16 }}>
          <div className="row-actions" style={{ justifyContent: 'space-between' }}>
            <h2 style={{ margin: 0 }}>Preview</h2>
            <span className="muted small">Sample {DOC_KINDS.find((k) => k.value === kind)?.label.toLowerCase()}, not saved until you press Save</span>
          </div>
          <Preview brand={draft} kind={kind} />
        </section>
      </div>
    </div>
  );
}

// The page before and the page after a quote or contract
function CoverFields({ kind, options, disabled, onChange }: { kind: DocKind; options: DocOptions; disabled: boolean; onChange: (field: keyof DocOptions, value: any) => void }) {
  const noun = kind === 'quote' ? 'quote' : 'contract';
  const page = (part: 'cover' | 'closing', label: string, heading: string, text: string) => (
    <div className="stack" style={{ gap: 8 }}>
      <label className="check"><input type="checkbox" checked={Boolean(options[part])} disabled={disabled} onChange={(e) => onChange(part, e.target.checked)} /> {label}</label>
      {options[part] && (
        <>
          <label>Heading<input maxLength={80} placeholder={heading} value={options[`${part}_title`] || ''} disabled={disabled} onChange={(e) => onChange(`${part}_title`, e.target.value)} /></label>
          <label>Text<textarea rows={4} maxLength={1500} placeholder={text} value={options[`${part}_text`] || ''} disabled={disabled} onChange={(e) => onChange(`${part}_text`, e.target.value)} /></label>
        </>
      )}
    </div>
  );
  return (
    <>
      <h3 style={{ margin: 0 }}>Cover and closing pages</h3>
      <p className="muted small" style={{ margin: 0 }}>Printed with every {noun} and added to the PDF when you send it for signature. The cover also shows the customer, number and date.</p>
      {page('cover', `Start every ${noun} with a cover page`, kind === 'quote' ? 'Quote' : 'The contract’s own title', 'For example: a short introduction to your company')}
      {page('closing', `End every ${noun} with a closing page`, 'Thank you', 'For example: what happens next and who to call')}
    </>
  );
}

// Sample content so the letterhead can be judged on each document type
function Preview({ brand, kind }: { brand: Branding; kind: DocKind }) {
  const cur = 'AED';
  const lines = [
    { description: 'Consulting, March', quantity: 10, price: 450 },
    { description: 'Travel and site visit', quantity: 1, price: 600 }
  ];
  const sub = lines.reduce((sum, l) => sum + l.quantity * l.price, 0);
  const tax = Math.round(sub * 0.05 * 100) / 100;
  const table = (
    <>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Description</th><th className="num">Quantity</th><th className="num">Price</th><th className="num">Amount</th></tr></thead>
          <tbody>
            {lines.map((l) => (
              <tr key={l.description}><td className="wrap">{l.description}</td><td className="num">{l.quantity}</td><td className="num">{money(l.price, cur)}</td><td className="num">{money(l.quantity * l.price, cur)}</td></tr>
            ))}
          </tbody>
        </table>
      </div>
      <div className="document-totals">
        <div><span>Subtotal</span><span>{money(sub, cur)}</span></div>
        <div><span>Tax 5%</span><span>{money(tax, cur)}</span></div>
        <div className="due"><span>{kind === 'quote' || kind === 'purchase_order' ? 'Total' : 'Balance due'}</span><span>{money(sub + tax, cur)}</span></div>
      </div>
    </>
  );

  if (kind === 'payslip') {
    return (
      <BrandedDocument kind="payslip" brand={brand} number="Sara Khan, E-0042" meta={[['Pay date', formatDate(today())], ['Period', 'This month']]}>
        <div className="document-totals" style={{ maxWidth: 'none' }}>
          <div><span>Salary</span><span>{money(12000, cur)}</span></div>
          <div><span>Deductions</span><span>{money(-450, cur)}</span></div>
          <div className="due"><span>Take-home pay</span><span>{money(11550, cur)}</span></div>
        </div>
      </BrandedDocument>
    );
  }
  if (kind === 'receipt') {
    return (
      <BrandedDocument kind="receipt" brand={brand} number="RCT-0007" meta={[['Date', formatDate(today())]]}
        parties={[{ label: 'Received from', lines: ['Gulf Retail Trading', 'Tax number 100987654300003'] }]}>
        <div className="document-totals">
          <div><span>Invoice INV-0012</span><span>{money(5355, cur)}</span></div>
          <div className="due"><span>Amount received</span><span>{money(5355, cur)}</span></div>
        </div>
        <p>Thank you for your payment.</p>
      </BrandedDocument>
    );
  }
  if (kind === 'contract') {
    return (
      <BrandedDocument kind="contract" brand={brand} number="C-0014" meta={[['Starts', formatDate(today())]]} showCovers
        parties={[{ label: 'With', lines: ['Gulf Retail Trading'] }]} coverTitle="Cleaning services agreement" preparedFor="Gulf Retail Trading" coverDetails={`C-0014  ·  ${formatDate(today())}`}>
        <p style={{ margin: 0 }}>1. Services. The supplier provides the services described in Schedule 1.</p>
        <p style={{ margin: 0 }}>2. Payment. The customer pays each invoice within 30 days.</p>
      </BrandedDocument>
    );
  }
  if (kind === 'credit_note') {
    return (
      <BrandedDocument kind="credit_note" brand={brand} number="CN-0004" meta={[['Date', formatDate(today())], ['Invoice', 'INV-0012']]}
        parties={[{ label: 'Credit to', lines: ['Gulf Retail Trading', 'Tax number 100987654300003'] }]}>
        <p style={{ margin: 0 }}>Site visit cancelled</p>
        <div className="document-totals">
          <div><span>Subtotal</span><span>{money(600, cur)}</span></div>
          <div><span>Tax</span><span>{money(30, cur)}</span></div>
          <div className="due"><span>Total credit</span><span>{money(630, cur)}</span></div>
        </div>
      </BrandedDocument>
    );
  }
  const party = kind === 'purchase_order'
    ? { label: 'Supplier', lines: ['Cedar Furniture LLC', 'Industrial Area 3, Sharjah', 'orders@cedar.example'] }
    : { label: kind === 'quote' ? 'For' : 'Bill to', lines: ['Gulf Retail Trading', 'Office 4, Al Wasl Road, Dubai', 'accounts@gulfretail.example'] };
  const number = kind === 'invoice' ? 'INV-0012' : kind === 'quote' ? 'QUO-0031' : 'PO-0108';
  return (
    <BrandedDocument kind={kind} brand={brand} number={number} parties={[party]} showCovers preparedFor={party.lines[0]} coverDetails={`${number}  ·  ${formatDate(today())}`}
      meta={[['Date', formatDate(today())], [kind === 'invoice' ? 'Due' : kind === 'quote' ? 'Valid until' : 'Deliver by', formatDate(today())]]}>
      {table}
    </BrandedDocument>
  );
}

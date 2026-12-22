import { CSSProperties, ReactNode, useEffect, useState } from 'react';
import DocumentCoverPage, { type CoverOptions } from '@/components/DocumentCovers';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/document.module.css';

// One letterhead for every printed document: invoice, credit note, quote, contract, purchase order, receipt and payslip.
// The company sets it up at /dashboard/setup/documents (accounting.document_branding, migrations 870 and 9220).
// "Print or save as PDF" uses the browser's own PDF printer: the page CSS sets A4 (or Letter), hides the app around
// the document and keeps colours, so the saved PDF has real, selectable text and needs no extra library.

export type DocKind = 'invoice' | 'credit_note' | 'quote' | 'contract' | 'purchase_order' | 'receipt' | 'payslip' | 'stock';
export type DocOptions = { title: string; show_logo: boolean; show_tax_number: boolean; show_bank: boolean; show_terms: boolean; note: string } & CoverOptions;
export type Branding = {
  saved: boolean;
  company: string;
  legal_name: string;
  address: string | null;
  tax_label: string;
  tax_number: string | null;
  registration_number: string | null;
  phone: string | null;
  email: string | null;
  website: string | null;
  bank_details: string | null;
  payment_terms: string | null;
  footer_note: string | null;
  accent_color: string;
  logo_path: string | null;
  paper: 'A4' | 'Letter';
  options: Record<DocKind, DocOptions>;
  can_edit?: boolean;
};

export const DOC_KINDS: { value: DocKind; label: string }[] = [
  { value: 'invoice', label: 'Invoice' },
  { value: 'credit_note', label: 'Credit note' },
  { value: 'quote', label: 'Quote' },
  { value: 'contract', label: 'Contract' },
  { value: 'purchase_order', label: 'Purchase order' },
  { value: 'receipt', label: 'Receipt' },
  { value: 'payslip', label: 'Payslip' }
];

// Documents that can have a cover and a closing page
export const COVER_KINDS: DocKind[] = ['quote', 'contract'];
const NO_COVERS = { cover: false, cover_title: '', cover_text: '', closing: false, closing_title: '', closing_text: '' };

export const DEFAULT_OPTIONS: Record<DocKind, DocOptions> = {
  invoice: { title: 'Invoice', show_logo: true, show_tax_number: true, show_bank: true, show_terms: true, note: '' },
  credit_note: { title: 'Credit note', show_logo: true, show_tax_number: true, show_bank: false, show_terms: false, note: '' },
  quote: { title: 'Quote', show_logo: true, show_tax_number: true, show_bank: false, show_terms: true, note: '', ...NO_COVERS },
  contract: { title: 'Contract', show_logo: true, show_tax_number: true, show_bank: false, show_terms: false, note: '', ...NO_COVERS },
  purchase_order: { title: 'Purchase order', show_logo: true, show_tax_number: true, show_bank: false, show_terms: true, note: '' },
  receipt: { title: 'Payment receipt', show_logo: true, show_tax_number: true, show_bank: false, show_terms: false, note: '' },
  payslip: { title: 'Payslip', show_logo: true, show_tax_number: false, show_bank: false, show_terms: false, note: '' },
  // Delivery notes, goods received notes, transfers and stock changes. Not in DOC_KINDS: they have no options of their own in Setup
  stock: { title: 'Stock document', show_logo: true, show_tax_number: true, show_bank: false, show_terms: false, note: '' }
};

export const logoUrl = (path: string | null | undefined) =>
  path ? getSupabase().storage.from('doc-logos').getPublicUrl(path).data.publicUrl : '';

// One request per company per visit; the settings page clears it after a save
let cache: { tenant: string; promise: Promise<Branding | null> } | null = null;
export const clearBrandingCache = () => { cache = null; };

export function useDocumentBranding(): Branding | null {
  const [brand, setBrand] = useState<Branding | null>(null);
  useEffect(() => {
    let live = true;
    currentTenantId().then((tenant) => {
      if (!cache || cache.tenant !== tenant) {
        cache = { tenant, promise: rpc<Branding>('accounting', 'document_branding', {}).catch(() => { cache = null; return null; }) };
      }
      return cache.promise;
    }).then((b) => { if (live) setBrand(b); }).catch(() => undefined);
    return () => { live = false; };
  }, []);
  return brand;
}

const optionsFor = (brand: Branding | null, kind: DocKind): DocOptions => ({ ...DEFAULT_OPTIONS[kind], ...(brand?.options?.[kind] || {}) });

const contactLine = (brand: Branding | null) => [brand?.phone, brand?.email, brand?.website].filter(Boolean).join('  ·  ');

// Sets the paper size and margins for printing. Rendered once per document page.
export function DocumentPrintStyle({ paper }: { paper?: string }) {
  const size = paper === 'Letter' ? 'letter' : 'A4';
  return <style>{`@page { size: ${size}; margin: 14mm 14mm 16mm; }`}</style>;
}

// Logo, legal name, address, tax and registration numbers, contact line
export function DocumentSeller({ brand, kind, fallbackName, compact }: { brand: Branding | null; kind: DocKind; fallbackName?: string; compact?: boolean }) {
  const opt = optionsFor(brand, kind);
  const name = brand?.legal_name || fallbackName || '';
  const logo = opt.show_logo ? logoUrl(brand?.logo_path) : '';
  const contact = contactLine(brand);
  return (
    <div className={`${s.seller} ${compact ? s.compact : ''}`}>
      {logo && <img className={s.logo} src={logo} alt={`${name} logo`} />}
      <div className={s.sellerText}>
        <div className={s.sellerName}>{name}</div>
        {brand?.address && <div className={s.lines}>{brand.address}</div>}
        {opt.show_tax_number && brand?.tax_number && <div>{brand.tax_label || 'Tax number'} {brand.tax_number}</div>}
        {opt.show_tax_number && brand?.registration_number && <div>Registration {brand.registration_number}</div>}
        {contact && <div>{contact}</div>}
      </div>
    </div>
  );
}

// Payment terms, bank details, the document note, any extra (a QR code) and the footer note
export function DocumentFooter({ brand, kind, extra, className }: { brand: Branding | null; kind: DocKind; extra?: ReactNode; className?: string }) {
  const opt = optionsFor(brand, kind);
  const terms = opt.show_terms ? brand?.payment_terms : '';
  const bank = opt.show_bank ? brand?.bank_details : '';
  if (!terms && !bank && !opt.note && !extra && !brand?.footer_note) return null;
  return (
    <footer className={`${s.foot} ${className || ''}`}>
      {(terms || bank || opt.note || extra) && (
        <div className={s.footGrid}>
          {terms && <section><h3>{kind === 'purchase_order' ? 'Terms' : 'Payment terms'}</h3><p className={s.lines}>{terms}</p></section>}
          {bank && <section><h3>Bank details</h3><p className={s.lines}>{bank}</p></section>}
          {opt.note && <section><h3>Note</h3><p className={s.lines}>{opt.note}</p></section>}
          {extra && <section className={s.extra}>{extra}</section>}
        </div>
      )}
      {brand?.footer_note && <p className={s.footNote}>{brand.footer_note}</p>}
    </footer>
  );
}

export type Party = { label: string; lines: ReactNode[] };

// The whole document: letterhead and title, parties, the page's own body, then the footer.
// Quotes and contracts also print their cover and closing pages; coverTitle and coverDetails fill in the cover.
export default function BrandedDocument({ kind, brand, fallbackName, title, number, status, meta, parties, extra, children, className, coverTitle, coverDetails, preparedFor, showCovers }: {
  kind: DocKind;
  brand: Branding | null;
  fallbackName?: string;
  title?: string;
  number?: ReactNode;
  status?: ReactNode;
  meta?: [string, ReactNode][];
  parties?: Party[];
  extra?: ReactNode;
  children: ReactNode;
  className?: string;
  coverTitle?: string;
  coverDetails?: string;
  preparedFor?: string | null;
  showCovers?: boolean;
}) {
  const opt = optionsFor(brand, kind);
  const accent = brand?.accent_color || '#1f2937';
  const coverPage = (part: 'cover' | 'closing') => COVER_KINDS.includes(kind) && (
    <DocumentCoverPage part={part} options={opt} accent={accent} paper={brand?.paper} onScreen={showCovers}
      company={brand?.legal_name || fallbackName || ''} logo={opt.show_logo ? logoUrl(brand?.logo_path) : ''} contact={contactLine(brand)}
      title={coverTitle || title || opt.title} preparedFor={preparedFor} details={coverDetails} />
  );
  return (
    <>
    {coverPage('cover')}
    <article className={`card ${s.doc} ${className || ''}`} style={{ '--doc-accent': accent } as CSSProperties} aria-label={title || opt.title}>
      <DocumentPrintStyle paper={brand?.paper} />
      <header className={s.head}>
        <DocumentSeller brand={brand} kind={kind} fallbackName={fallbackName} />
        <div className={s.titleBlock}>
          <div className={s.title}>{title || opt.title} {status}</div>
          {number && <div className={s.number}>{number}</div>}
          {meta && meta.length > 0 && (
            <dl className={s.meta}>
              {meta.filter(([, value]) => value !== null && value !== undefined && value !== '').map(([label, value]) => (
                <div key={label}><dt>{label}</dt><dd>{value}</dd></div>
              ))}
            </dl>
          )}
        </div>
      </header>
      {parties && parties.length > 0 && (
        <div className={s.parties}>
          {parties.map((party) => (
            <div key={party.label}>
              <div className={s.partyLabel}>{party.label}</div>
              {party.lines.filter(Boolean).map((line, n) => <div key={n} className={n === 0 ? s.partyName : s.lines}>{line}</div>)}
            </div>
          ))}
        </div>
      )}
      <div className={s.body}>{children}</div>
      <DocumentFooter brand={brand} kind={kind} extra={extra} />
    </article>
    {coverPage('closing')}
    </>
  );
}

// Labels and lists shared by the e-invoicing and tax return pages (browser safe, no secrets).

export const CATEGORIES: { id: string; label: string; short: string; purchasesOnly?: boolean; zero?: boolean }[] = [
  { id: 'S', label: 'Standard rate', short: 'Standard' },
  { id: 'Z', label: 'Zero-rated (in the country)', short: 'Zero-rated', zero: true },
  { id: 'ZX', label: 'Zero-rated export', short: 'Export', zero: true },
  { id: 'ZC', label: 'Zero-rated healthcare or education for citizens', short: 'Citizen relief', zero: true },
  { id: 'E', label: 'Exempt', short: 'Exempt', zero: true },
  { id: 'O', label: 'Out of scope (not reported)', short: 'Out of scope', zero: true },
  { id: 'IMP', label: 'Imports, VAT paid at customs (purchases only)', short: 'Imports', purchasesOnly: true },
  { id: 'RCM', label: 'Reverse charge (purchases only)', short: 'Reverse charge', purchasesOnly: true }
];

export const categoryName = (id: string | null | undefined) => CATEGORIES.find((c) => c.id === id)?.short || 'Not set';

// ZATCA's exemption and zero-rating reason codes (XML Implementation Standard, VATEX code list)
export const EXEMPTIONS: { code: string; text: string; categories: string[] }[] = [
  { code: 'VATEX-SA-29', text: 'Financial services', categories: ['E'] },
  { code: 'VATEX-SA-29-7', text: 'Life insurance services', categories: ['E'] },
  { code: 'VATEX-SA-30', text: 'Real estate transactions', categories: ['E'] },
  { code: 'VATEX-SA-32', text: 'Export of goods', categories: ['ZX', 'Z'] },
  { code: 'VATEX-SA-33', text: 'Export of services', categories: ['ZX', 'Z'] },
  { code: 'VATEX-SA-34-1', text: 'International transport of goods', categories: ['Z', 'ZX'] },
  { code: 'VATEX-SA-34-2', text: 'International transport of passengers', categories: ['Z', 'ZX'] },
  { code: 'VATEX-SA-34-3', text: 'Services connected to international passenger transport', categories: ['Z', 'ZX'] },
  { code: 'VATEX-SA-34-4', text: 'Supply of a qualifying means of transport', categories: ['Z'] },
  { code: 'VATEX-SA-34-5', text: 'Services relating to goods or passenger transport', categories: ['Z', 'ZX'] },
  { code: 'VATEX-SA-35', text: 'Medicines and medical equipment', categories: ['Z'] },
  { code: 'VATEX-SA-36', text: 'Qualifying metals', categories: ['Z'] },
  { code: 'VATEX-SA-EDU', text: 'Private education to citizen', categories: ['ZC', 'Z'] },
  { code: 'VATEX-SA-HEA', text: 'Private healthcare to citizen', categories: ['ZC', 'Z'] },
  { code: 'VATEX-SA-MLTRY', text: 'Supply of qualified military goods', categories: ['Z'] },
  { code: 'VATEX-SA-OOS', text: 'Not subject to VAT (say why)', categories: ['O'] }
];

export const ID_SCHEMES: { id: string; label: string }[] = [
  { id: 'TIN', label: 'Tax ID (TIN, 10 digits)' },
  { id: 'CRN', label: 'Commercial registration (CR)' },
  { id: 'MOM', label: 'MOMRA licence' },
  { id: 'MLS', label: 'MHRSD licence' },
  { id: '700', label: '700 number' },
  { id: 'SAG', label: 'MISA licence' },
  { id: 'NAT', label: 'National ID' },
  { id: 'GCC', label: 'GCC ID' },
  { id: 'IQA', label: 'Iqama number' },
  { id: 'PAS', label: 'Passport' },
  { id: 'OTH', label: 'Other ID (foreign customers)' }
];

export const ENVIRONMENTS: { id: string; label: string; line: string }[] = [
  { id: 'developer', label: 'Developer sandbox', line: 'ZATCA’s open test portal. No real account needed; the one-time password is 123345. Nothing counts for tax.' },
  { id: 'simulation', label: 'Simulation', line: 'ZATCA’s test copy of Fatoora for your real VAT number. Get the one-time password from the Fatoora simulation portal.' },
  { id: 'production', label: 'Production', line: 'Live e-invoicing. Every document is legally reported to ZATCA. Get the one-time password from fatoora.zatca.gov.sa.' }
];

export type DocStatus = 'signing' | 'queued' | 'submitting' | 'cleared' | 'reported' | 'rejected' | 'failed' | 'demo';

export function docStatus(d: { status: DocStatus; next_attempt_at?: string | null; warnings?: unknown[] }): { label: string; badge: string } {
  switch (d.status) {
    case 'cleared': return { label: (d.warnings?.length ? 'Cleared, with warnings' : 'Cleared'), badge: 'approved' };
    case 'reported': return { label: (d.warnings?.length ? 'Reported, with warnings' : 'Reported'), badge: 'approved' };
    case 'rejected': return { label: 'Rejected', badge: 'rejected' };
    case 'failed': return d.next_attempt_at ? { label: 'Retrying', badge: 'pending' } : { label: 'Not sent', badge: 'failed' };
    case 'demo': return { label: 'Demo, not sent', badge: 'scheduled' };
    case 'submitting': return { label: 'Sending', badge: 'pending' };
    default: return { label: 'Waiting to send', badge: 'pending' };
  }
}

export const KIND: Record<string, string> = { '388': 'Invoice', '381': 'Credit note', '383': 'Debit note' };

import { randomUUID } from 'crypto';
import type { DocInput, DocKind, Party, Address } from './xml';

// The documents ZATCA's compliance step asks every new solution unit to pass before it gets a
// production CSID: for each invoice type the unit will issue (CSR title 1100 = both), one invoice,
// one credit note and one debit note. Source: ZATCA onboarding guide, "Compliance checks".
// Server only.

export type Seller = Party & { address: Address; vat: string };

const sampleBuyer: Party = {
  name: 'Compliance Test Buyer Co',
  vat: '399999999800003',
  address: { street: 'Prince Sultan', building: '2322', district: 'Al-Murabba', city: 'Riyadh', postal: '23333', country: 'SA' }
};

export function complianceDocs(seller: Seller, invoiceTypes: string, now: Date): { label: string; doc: DocInput }[] {
  const ksa = new Date(now.getTime() + 3 * 3600000);
  const date = ksa.toISOString().slice(0, 10);
  const time = ksa.toISOString().slice(11, 19);
  const kinds: { kind: DocKind; label: string }[] = [
    { kind: '388', label: 'invoice' },
    { kind: '381', label: 'credit note' },
    { kind: '383', label: 'debit note' }
  ];
  const flows: { simplified: boolean; label: string }[] = [];
  if (invoiceTypes[0] === '1') flows.push({ simplified: false, label: 'Standard' });
  if (invoiceTypes[1] === '1') flows.push({ simplified: true, label: 'Simplified' });
  const out: { label: string; doc: DocInput }[] = [];
  for (const f of flows) {
    for (const k of kinds) {
      out.push({
        label: `${f.label} ${k.label}`,
        doc: {
          kind: k.kind, simplified: f.simplified,
          number: `CMP-${f.simplified ? 'S' : 'T'}-${k.kind}-${Date.now().toString(36)}`,
          uuid: randomUUID(), issueDate: date, issueTime: time, supplyDate: date,
          currency: 'SAR', sarRate: 1, icv: 0, pih: '',
          billingReference: k.kind === '388' ? null : 'CMP-ORIGINAL-1',
          reason: k.kind === '381' ? 'Goods returned' : k.kind === '383' ? 'Price adjusted upwards' : null,
          paymentMeans: '10',
          seller,
          buyer: f.simplified ? { name: 'Walk-in customer' } : sampleBuyer,
          lines: [
            { name: 'Compliance test item', quantity: 2, price: 50, category: 'S', rate: 15 },
            { name: 'Zero-rated test item', quantity: 1, price: 20, category: 'Z', rate: 0, exemptionCode: 'VATEX-SA-35', exemptionReason: 'Medicines and medical equipment' }
          ]
        }
      });
    }
  }
  return out;
}

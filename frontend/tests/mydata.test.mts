import { buildInvoicesDoc, parseResponse, MdBuildError } from '../lib/einvoiceDirect/mydata.ts';
import fs from 'fs';
const out = process.argv[2];
const base = { issuerVat: '123456789', series: 'A', issueDate: '2026-11-22', paymentType: 3 } as const;
const retail = buildInvoicesDoc({ ...base, number: '101', buyer: null, lines: [{ description: 'Coffee', net: 10, rate: 24, exempt: false, goods: true }, { description: 'Service', net: 5, rate: 13, exempt: false, goods: false }] }, {});
fs.writeFileSync(out + '/md_retail.xml', retail.xml);
const b2b = buildInvoicesDoc({ ...base, number: '102', paymentType: 5, buyer: { vat: '987654321', country: 'GR' }, lines: [{ description: 'X', net: 100, rate: 24, exempt: false, goods: true }] }, { b2b_direct: true });
fs.writeFileSync(out + '/md_b2b.xml', b2b.xml);
const eu = buildInvoicesDoc({ ...base, number: '103', paymentType: 5, buyer: { vat: 'DE123456789', country: 'DE', name: 'Kunde GmbH', city: 'Berlin', postalCode: '10115' }, exemptionCategory: 14, lines: [{ description: 'Y', net: 200, rate: 0, exempt: true, goods: true }] }, { b2b_direct: true });
fs.writeFileSync(out + '/md_eu.xml', eu.xml);
let blocked = false; try { buildInvoicesDoc({ ...base, number: '104', buyer: { vat: '987654321', country: 'GR' }, lines: [{ description: 'Z', net: 1, rate: 24, exempt: false, goods: true }] }, {}); } catch (e) { blocked = e instanceof MdBuildError; }
console.log(retail.type, retail.net, retail.vat, retail.gross, b2b.type, b2b.gross, eu.type, eu.gross, 'b2b blocked by default:', blocked);
console.log(JSON.stringify(parseResponse('<ResponseDoc><response><index>1</index><invoiceUid>U1</invoiceUid><invoiceMark>400001</invoiceMark><qrUrl>https://x</qrUrl><statusCode>Success</statusCode></response></ResponseDoc>')));
console.log(JSON.stringify(parseResponse('<ResponseDoc><response><statusCode>ValidationError</statusCode><errors><error><message>Bad VAT</message><code>101</code></error></errors></response></ResponseDoc>')));

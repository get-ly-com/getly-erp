// Spain VERI*FACTU, Greece myDATA and Colombia DIAN builders (migrations 1115-1119). Runs with the normal test command
// (npm test). Signing uses the throwaway certificate in tests/fixtures (TEST ONLY, never sent anywhere). The XSD and
// independent signature checks done when these were built (lxml + cryptography) are not repeated here.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { buildAlta, buildAnulacion, envelope as vfEnvelope, parseResponse as vfParse, qrUrl, selfTest } from '../lib/einvoiceDirect/verifactu.ts';
import { buildInvoicesDoc, MdBuildError, parseResponse as mdParse } from '../lib/einvoiceDirect/mydata.ts';
import { cufeSelfTest, dianAmount } from '../lib/dian/cufe.ts';
import { buildInvoice, DianBuildError, fileName } from '../lib/dian/invoice.ts';
import { envelope as dianEnvelope, parse as dianParse, zipBase64 } from '../lib/dian/soap.ts';

const fx = (n: string) => fs.readFileSync(fileURLToPath(new URL(`./fixtures/${n}`, import.meta.url)), 'utf8');
const signer = { certPem: fx('test-only-cert.pem'), keyPem: fx('test-only-key.pem') };

// ---------------------------------------------------------------- Spain
const sys = { producerName: 'Get-ly', producerOther: { country: 'GB', idType: '04', id: 'GETLY' }, systemName: 'Get-ly', systemId: 'GL', version: '1.0', installation: 'T1' };

test('VERI*FACTU: the hash matches the AEAT worked examples', () => {
  assert.equal(selfTest(), true);
});

test('VERI*FACTU: invoices chain, cancel and build an envelope', () => {
  const a = buildAlta({ nif: '89890001K', issuerName: 'Empresa & Co', number: 'F-0001', issueDate: '2026-11-22', type: 'F1', description: 'Venta', buyer: { name: 'Cliente SL', nif: 'B12345678' }, lines: [{ rate: 21, base: 100, vat: 21 }] }, sys, null, '2026-11-22T10:00:00+01:00');
  const b = buildAlta({ nif: '89890001K', issuerName: 'Empresa', number: 'F-0002', issueDate: '2026-11-22', type: 'F2', description: 'Venta', lines: [{ rate: 10, base: 50, vat: 5 }] }, sys, a.next, '2026-11-22T10:01:00+01:00');
  const c = buildAnulacion({ nif: '89890001K', number: 'F-0002', issueDate: '2026-11-22' }, sys, b.next, '2026-11-22T10:02:00+01:00');
  assert.equal(Number(a.total), 121);
  assert.equal(Number(a.vat), 21);
  assert.match(a.huella, /^[0-9A-F]{64}$/);
  assert.ok(!a.xml.includes('<sf:RegistroAnterior>'), 'first record has no previous');
  assert.ok(b.xml.includes('<sf:RegistroAnterior>') && b.xml.includes(a.huella), 'second record chains to the first');
  assert.ok(c.xml.includes(b.huella), 'cancellation chains to the second');
  const env = vfEnvelope({ name: 'Empresa & Co', nif: '89890001K' }, [a.xml, b.xml, c.xml]);
  assert.ok(env.includes('Empresa &amp; Co'), 'names are escaped');
  assert.match(qrUrl('sandbox', '89890001K', 'F-0001', '2026-11-22', 121), /^https:\/\/prewww2\.aeat\.es\/.+nif=89890001K/);
});

test('VERI*FACTU: credit notes are R1/R5 with negative amounts', () => {
  const prev = { nif: '89890001K', number: 'F-0001', date: '22-11-2026', huella: '3C464DAF61ACB827C65FDA19F352A4E3BDC2C640E9E9FC4CC058073F38F12F60' };
  const r1 = buildAlta({ nif: '89890001K', issuerName: 'Empresa', number: 'R-0001', issueDate: '2026-11-23', type: 'R1', correctionKind: 'I', description: 'Abono', buyer: { name: 'Cliente SL', nif: 'B12345678' },
    corrected: [{ number: 'F-0001', issueDate: '2026-11-22' }], lines: [{ rate: 21, base: -40, vat: -8.4 }] }, sys, prev, '2026-11-23T10:00:00+01:00');
  const r5 = buildAlta({ nif: '89890001K', issuerName: 'Empresa', number: 'R-0002', issueDate: '2026-11-23', type: 'R5', correctionKind: 'I', description: 'Abono', buyer: null,
    corrected: [{ number: 'F-0002', issueDate: '2026-11-22' }], lines: [{ rate: 10, base: -5, vat: -0.5 }] }, sys, r1.next, '2026-11-23T10:01:00+01:00');
  assert.equal(Number(r1.total), -48.4);
  assert.equal(Number(r5.total), -5.5);
  assert.ok(r1.xml.includes('<sf:TipoFactura>R1</sf:TipoFactura>') && r1.xml.includes('F-0001'));
  assert.ok(r5.xml.includes('<sf:TipoFactura>R5</sf:TipoFactura>'));
});

test('VERI*FACTU: reads the AEAT answer', () => {
  const r: any = vfParse('<env:Body><tikR:RespuestaRegFactuSistemaFacturacion><tikR:CSV>ABC</tikR:CSV><tikR:EstadoEnvio>Correcto</tikR:EstadoEnvio><tikR:RespuestaLinea><tikR:IDFactura><tik:NumSerieFactura>F-0001</tik:NumSerieFactura></tikR:IDFactura><tikR:EstadoRegistro>Correcto</tikR:EstadoRegistro></tikR:RespuestaLinea></tikR:RespuestaRegFactuSistemaFacturacion></env:Body>');
  assert.equal(r.csv, 'ABC');
  assert.equal(r.sent, 'Correcto');
  assert.deepEqual(r.lines.map((l: any) => [l.number, l.state]), [['F-0001', 'Correcto']]);
});

// ---------------------------------------------------------------- Greece
const base = { issuerVat: '123456789', series: 'A', issueDate: '2026-11-22', paymentType: 3 } as const;

test('myDATA: picks the invoice type and totals', () => {
  const retail = buildInvoicesDoc({ ...base, number: '101', buyer: null, lines: [{ description: 'Coffee', net: 10, rate: 24, exempt: false, goods: true }, { description: 'Service', net: 5, rate: 13, exempt: false, goods: false }] }, {});
  assert.equal(retail.type, '11.1');
  assert.equal(Number(retail.gross), 18.05); // 10 + 24% and 5 + 13%
  const b2b = buildInvoicesDoc({ ...base, number: '102', paymentType: 5, buyer: { vat: '987654321', country: 'GR' }, lines: [{ description: 'X', net: 100, rate: 24, exempt: false, goods: true }] }, { b2b_direct: true });
  assert.equal(b2b.type, '1.1');
  const eu = buildInvoicesDoc({ ...base, number: '103', paymentType: 5, buyer: { vat: 'DE123456789', country: 'DE', name: 'Kunde GmbH', city: 'Berlin', postalCode: '10115' }, exemptionCategory: 14, lines: [{ description: 'Y', net: 200, rate: 0, exempt: true, goods: true }] }, { b2b_direct: true });
  assert.equal(eu.type, '1.2');
  assert.equal(Number(eu.gross), 200);
});

test('myDATA: B2B is blocked unless allowed', () => {
  assert.throws(() => buildInvoicesDoc({ ...base, number: '104', buyer: { vat: '987654321', country: 'GR' }, lines: [{ description: 'Z', net: 1, rate: 24, exempt: false, goods: true }] }, {}), MdBuildError);
});

test('myDATA: credit notes are 5.1 (business) and 11.4 (retail) and carry the MARK', () => {
  const cr = buildInvoicesDoc({ ...base, number: 'C1', paymentType: 5, buyer: { vat: '987654321', country: 'GR' }, credit: { mark: '400001234567890' }, lines: [{ description: 'Return', net: 50, rate: 24, exempt: false, goods: true }] }, { b2b_direct: true });
  const crr = buildInvoicesDoc({ ...base, number: 'C2', buyer: null, credit: { mark: '400001234567891' }, lines: [{ description: 'Return', net: 10, rate: 24, exempt: false, goods: true }] }, {});
  assert.equal(cr.type, '5.1');
  assert.equal(crr.type, '11.4');
  assert.ok(cr.xml.includes('400001234567890'));
  assert.ok(!cr.xml.includes('<counterpart><vatNumber>987654321</vatNumber><country>GR</country><branch>0</branch><name>'), 'Greek buyer has no foreign address');
});

test('myDATA: reads AADE answers', () => {
  const ok: any = mdParse('<ResponseDoc><response><index>1</index><invoiceUid>U1</invoiceUid><invoiceMark>400001</invoiceMark><qrUrl>https://x</qrUrl><statusCode>Success</statusCode></response></ResponseDoc>');
  const bad: any = mdParse('<ResponseDoc><response><statusCode>ValidationError</statusCode><errors><error><message>Bad VAT</message><code>101</code></error></errors></response></ResponseDoc>');
  assert.equal((ok[0] ?? ok).mark ?? (ok[0] ?? ok).invoiceMark, '400001');
  assert.match(JSON.stringify(bad), /Bad VAT/);
});

// ---------------------------------------------------------------- Colombia
const issuer = { nit: '900123456', dv: '7', legalName: 'Empresa Prueba S.A.S.', accountType: '1' as const, taxLevel: 'O-13', municipalityCode: '11001', city: 'Bogotá, D.C.', department: 'Bogotá', departmentCode: '11', addressLine: 'Calle 100 # 10-20', email: 'facturas@prueba.co' };
const num = { prefix: 'SETP', resolution: '18760000001', from: '990000000', to: '995000000', validFrom: '2019-01-19', validTo: '2030-01-19', technicalKey: 'fc8eac422eba16e22ffd8c6f94b3f40a6e38162c' };
const sw = { softwareId: '56f2ae4e-9812-4fad-9255-08fcfcd5ccb0', pin: '12345', providerNit: '900123456', providerDv: '7' };
const buyer = { idType: '31', id: '800199436', dv: '5', name: 'Cliente Ejemplo S.A.', accountType: '1', taxLevel: 'O-13', email: 'cliente@ejemplo.co' };

test('DIAN: CUFE matches the worked example and amounts format', () => {
  assert.equal(cufeSelfTest(), true);
  assert.equal(dianAmount(1785000), '1785000.00');
  assert.equal(dianAmount(0.1 + 0.2), '0.30');
});

test('DIAN: builds and signs an invoice, a consumer invoice and a credit note', () => {
  const a = buildInvoice({ number: '990000001', issueDate: '2026-11-22', issueTime: '10:00:00-05:00', paymentForm: '1', paymentMeans: '10',
    lines: [{ description: 'Servicio de consultoría & soporte', quantity: 2, unitPrice: 50000, net: 100000, vatRate: 19 }, { description: 'Libro', quantity: 1, unitPrice: 30000, net: 30000, vatRate: 0 }] },
    issuer, buyer as any, num, sw, '2', signer);
  assert.equal(a.id, 'SETP990000001');
  assert.equal(Number(a.totals.net), 130000);
  assert.equal(Number(a.totals.vat), 19000);
  assert.equal(Number(a.totals.gross), 149000);
  assert.match(a.cufe, /^[0-9a-f]{96}$/);
  assert.ok(/<ds:SignatureValue[^>]*>[A-Za-z0-9+/=\s]{100,}<\/ds:SignatureValue>/.test(a.xml) && a.xml.includes('<xades:SignedProperties'), 'signed with XAdES');
  assert.ok(a.xml.includes('consultoría &amp; soporte'));

  const b = buildInvoice({ number: '990000002', issueDate: '2026-11-22', issueTime: '10:05:00-05:00', paymentForm: '1', paymentMeans: '10',
    lines: [{ description: 'Producto', quantity: 3, unitPrice: 10000, net: 30000, vatRate: 19 }] }, issuer, null, num, sw, '2', signer);
  assert.equal(Number(b.totals.gross), 35700);
  assert.ok(b.xml.includes('222222222222'), 'consumer invoice uses the final-consumer id');

  const c = buildInvoice({ number: 'NC1', issueDate: '2026-11-23', issueTime: '09:00:00-05:00', paymentForm: '1', paymentMeans: '10',
    lines: [{ description: 'Devolución', quantity: 1, unitPrice: 50000, net: 50000, vatRate: 19 }] },
    issuer, buyer as any, num, sw, '2', signer, new Date(), { reference: { id: a.id, cufe: a.cufe, issueDate: '2026-11-22' }, responseCode: '1', description: '' });
  assert.ok(c.xml.includes('<CreditNote xmlns="urn:oasis:names:specification:ubl:schema:xsd:CreditNote-2"'));
  assert.ok(c.xml.includes('CUDE-SHA384') && c.xml.includes(a.cufe), 'CUDE, linked to the invoice CUFE');
  assert.ok(!c.xml.includes('InvoiceControl'), 'credit notes do not use the invoice range');
  assert.equal(fileName('fv', '900123456', 2026, 1), 'fv09001234560002600000001.xml');
});

test('DIAN: refuses an invoice number outside the authorised range', () => {
  assert.throws(() => buildInvoice({ number: '1', issueDate: '2026-11-22', issueTime: '10:00:00-05:00', paymentForm: '1', paymentMeans: '10',
    lines: [{ description: 'X', quantity: 1, unitPrice: 1, net: 1, vatRate: 19 }] }, issuer, null, num, sw, '2', signer), DianBuildError);
});

test('DIAN: SOAP envelope and answer', () => {
  const env = dianEnvelope('2', 'SendTestSetAsync', [['fileName', 'z.zip'], ['contentFile', zipBase64('a.xml', '<a/>')], ['testSetId', '4de36cb4-9973-4ea4-a156-34e909aa24dc']], signer);
  assert.ok(env.includes('wsse:BinarySecurityToken') && env.includes('<wsa:Action>http://wcf.dian.colombia/IWcfDianCustomerServices/SendTestSetAsync</wsa:Action>'));
  const zip = Buffer.from(zipBase64('a.xml', '<a/>'), 'base64');
  assert.equal(zip.readUInt32LE(0), 0x04034b50, 'zip local file header');
  const r = dianParse('<s:Envelope><s:Body><GetStatusResponse><GetStatusResult xmlns:b="x"><b:ErrorMessage xmlns:c="y"><c:string>Regla: FAJ43b, Rechazo: nombre</c:string></b:ErrorMessage><b:IsValid>false</b:IsValid><b:StatusCode>99</b:StatusCode><b:StatusDescription>Validación contiene errores</b:StatusDescription><b:XmlDocumentKey>abc</b:XmlDocumentKey></GetStatusResult></GetStatusResponse></s:Body></s:Envelope>');
  assert.equal(r.valid, false);
  assert.equal(r.statusCode, '99');
  assert.deepEqual(r.errors, ['Regla: FAJ43b, Rechazo: nombre']);
  assert.equal(r.documentKey, 'abc');
});

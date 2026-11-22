import fs from 'fs';
import { buildInvoice, fileName } from '../lib/dian/invoice.ts';
import { cufeSelfTest } from '../lib/dian/cufe.ts';
const d = process.argv[2];
cufeSelfTest();
const signer = { certPem: fs.readFileSync(d + '/cert.pem', 'utf8'), keyPem: fs.readFileSync(d + '/key.pem', 'utf8') };
const issuer = { nit: '900123456', dv: '7', legalName: 'Empresa Prueba S.A.S.', accountType: '1' as const, taxLevel: 'O-13', municipalityCode: '11001', city: 'Bogotá, D.C.', department: 'Bogotá', departmentCode: '11', addressLine: 'Calle 100 # 10-20', email: 'facturas@prueba.co' };
const num = { prefix: 'SETP', resolution: '18760000001', from: '990000000', to: '995000000', validFrom: '2019-01-19', validTo: '2030-01-19', technicalKey: 'fc8eac422eba16e22ffd8c6f94b3f40a6e38162c' };
const sw = { softwareId: '56f2ae4e-9812-4fad-9255-08fcfcd5ccb0', pin: '12345', providerNit: '900123456', providerDv: '7' };
const a = buildInvoice({ number: '990000001', issueDate: '2026-11-22', issueTime: '10:00:00-05:00', paymentForm: '1', paymentMeans: '10',
  lines: [{ description: 'Servicio de consultoría & soporte', quantity: 2, unitPrice: 50000, net: 100000, vatRate: 19 }, { description: 'Libro', quantity: 1, unitPrice: 30000, net: 30000, vatRate: 0 }] },
  issuer, { idType: '31', id: '800199436', dv: '5', name: 'Cliente Ejemplo S.A.', accountType: '1', taxLevel: 'O-13', email: 'cliente@ejemplo.co' }, num, sw, '2', signer);
fs.writeFileSync(d + '/fv_b2b.xml', a.xml);
const b = buildInvoice({ number: '990000002', issueDate: '2026-11-22', issueTime: '10:05:00-05:00', paymentForm: '1', paymentMeans: '10',
  lines: [{ description: 'Producto', quantity: 3, unitPrice: 10000, net: 30000, vatRate: 19 }] }, issuer, null, num, sw, '2', signer);
fs.writeFileSync(d + '/fv_cf.xml', b.xml);
console.log(a.id, a.totals.net, a.totals.vat, a.totals.gross, a.cufe.length, b.totals.gross, fileName('fv', '900123456', 2026, 1), fileName('z', '900123456', 2026, 1));
const c = buildInvoice({ number: 'NC1', issueDate: '2026-11-23', issueTime: '09:00:00-05:00', paymentForm: '1', paymentMeans: '10',
  lines: [{ description: 'Devolución', quantity: 1, unitPrice: 50000, net: 50000, vatRate: 19 }] },
  issuer, { idType: '31', id: '800199436', dv: '5', name: 'Cliente Ejemplo S.A.', accountType: '1', taxLevel: 'O-13' }, num, sw, '2', signer, new Date(),
  { reference: { id: a.id, cufe: a.cufe, issueDate: '2026-11-22' }, responseCode: '1', description: '' });
fs.writeFileSync(d + '/nc.xml', c.xml);
console.log('credit', c.id, c.totals.gross, c.cufe.length, c.xml.includes('<CreditNote xmlns="urn:oasis:names:specification:ubl:schema:xsd:CreditNote-2"'), c.xml.includes('CUDE-SHA384'), !c.xml.includes('InvoiceControl'));

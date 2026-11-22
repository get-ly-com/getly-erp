import fs from 'fs';
import { buildAlta, envelope } from '../lib/einvoiceDirect/verifactu.ts';
const sys = { producerName: 'Get-ly', producerOther: { country: 'GB', idType: '04', id: 'GETLY' }, systemName: 'Get-ly', systemId: 'GL', version: '1.0', installation: 'T1' };
const prev = { nif: '89890001K', number: 'F-0001', date: '22-11-2026', huella: '3C464DAF61ACB827C65FDA19F352A4E3BDC2C640E9E9FC4CC058073F38F12F60' };
const r1 = buildAlta({ nif: '89890001K', issuerName: 'Empresa', number: 'R-0001', issueDate: '2026-11-23', type: 'R1', correctionKind: 'I', description: 'Abono', buyer: { name: 'Cliente SL', nif: 'B12345678' },
  corrected: [{ number: 'F-0001', issueDate: '2026-11-22' }], lines: [{ rate: 21, base: -40, vat: -8.4 }] }, sys, prev, '2026-11-23T10:00:00+01:00');
const r5 = buildAlta({ nif: '89890001K', issuerName: 'Empresa', number: 'R-0002', issueDate: '2026-11-23', type: 'R5', correctionKind: 'I', description: 'Abono', buyer: null,
  corrected: [{ number: 'F-0002', issueDate: '2026-11-22' }], lines: [{ rate: 10, base: -5, vat: -0.5 }] }, sys, r1.next, '2026-11-23T10:01:00+01:00');
fs.writeFileSync(process.argv[2], envelope({ name: 'Empresa', nif: '89890001K' }, [r1.xml, r5.xml]));
console.log(r1.total, r1.vat, r5.total);

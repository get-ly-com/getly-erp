import { createHash } from 'crypto';

// Colombia DIAN CUFE / CUDE and SoftwareSecurityCode. Source: DIAN "Anexo Técnico Factura Electrónica de Venta"
// v1.9 (Resolución 000165 de 2023), §11.2 (CUFE, p.655-659), §11.8 (SoftwareSecurityCode, p.677).
// CUFE = SHA-384 (lowercase hex) of NumFac+FecFac+HorFac+ValFac+"01"+ValIva+"04"+ValINC+"03"+ValICA+ValTot+NitOFE+NumAdq+ClTec+TipoAmbiente.
// Amounts: dot decimal, two decimals, no thousands separators; an absent tax is 0.00. NIT and buyer id without DV.
// Credit and debit notes use CUDE: the same with the software PIN in place of the technical key (ClTec).

const sha384 = (s: string) => createHash('sha384').update(s, 'utf8').digest('hex');
/** Two decimals, truncated as the Anexo says ("truncado a dos decimales") */
export const dianAmount = (n: number) => { const t = Math.trunc(Math.round(n * 1000) / 10) / 100; return t.toFixed(2); };

export type CufeInput = {
  number: string; date: string; time: string;          // date yyyy-mm-dd, time hh:mm:ss-05:00
  lineTotal: string; iva: string; inc: string; ica: string; payable: string;   // already formatted
  issuerNit: string; buyerId: string; key: string; environment: '1' | '2';      // key: ClTec (invoice) or PIN (notes)
};
export const cufeInput = (c: CufeInput) =>
  `${c.number}${c.date}${c.time}${c.lineTotal}01${c.iva}04${c.inc}03${c.ica}${c.payable}${c.issuerNit}${c.buyerId}${c.key}${c.environment}`;
export const cufe = (c: CufeInput) => sha384(cufeInput(c));

/** SHA-384 of SoftwareID + PIN + invoice number */
export const softwareSecurityCode = (softwareId: string, pin: string, number: string) => sha384(`${softwareId}${pin}${number}`);

/** The Anexo's worked example (§11.2). Run before building any document. */
export function cufeSelfTest() {
  const input = cufeInput({ number: '323200000129', date: '2019-01-16', time: '10:53:10-05:00', lineTotal: '1500000.00', iva: '285000.00', inc: '0.00', ica: '0.00',
    payable: '1785000.00', issuerNit: '700085371', buyerId: '800199436', key: '693ff6f2a553c3646a063436fd4dd9ded0311471', environment: '1' });
  const ok = input === '3232000001292019-01-1610:53:10-05:001500000.0001285000.00040.00030.001785000.00700085371800199436693ff6f2a553c3646a063436fd4dd9ded03114711'
    && sha384(input) === '8bb918b19ba22a694f1da11c643b5e9de39adf60311cf179179e9b33381030bcd4c3c3f156c506ed5908f9276f5bd9b4';
  if (!ok) throw new Error('DIAN CUFE self-test failed');
  return true;
}

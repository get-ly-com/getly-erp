// Spain AEAT VERI*FACTU: invoice records sent to the AEAT as each invoice is issued (Real Decreto 1007/2023,
// Orden HAC/1177/2024; mandatory from 1 Jan 2027 for corporate tax payers and 1 Jul 2027 for everyone else,
// after Real Decreto-ley 15/2025). Checked on 22 Nov 2026 against the AEAT's own files:
//   WSDL   https://prewww2.aeat.es/static_files/common/internet/dep/aplicaciones/es/aeat/tikeV1.0/cont/ws/SistemaFacturacion.wsdl
//   XSDs   SuministroLR.xsd, SuministroInformacion.xsd, RespuestaSuministro.xsd (same folder)
//   Hash   "Especificaciones técnicas para la generación de la huella o hash" v0.1.2
//          https://www.agenciatributaria.es/static_files/AEAT_Desarrolladores/EEDD/IVA/VERI-FACTU/Veri-Factu_especificaciones_huella_hash_registros.pdf
//   QR     "Detalle de las especificaciones técnicas del código QR" v0.5.0
//          https://www.agenciatributaria.es/static_files/AEAT_Desarrolladores/EEDD/IVA/VERI-FACTU/DetalleEspecificacTecnCodigoQRfactura.pdf
// Authentication is a client TLS certificate of the company (or a representative); there is no API key.
// Every record carries the SHA-256 "huella" of its own key fields plus the previous record's huella, so records
// form one chain per issuer. Server only.

import { createHash } from 'crypto';
import https from 'https';

export type VfEnv = 'sandbox' | 'production';

export const VF_ENDPOINT: Record<VfEnv, string> = {
  sandbox: 'https://prewww1.aeat.es/wlpl/TIKE-CONT/ws/SistemaFacturacion/VerifactuSOAP',
  production: 'https://www1.agenciatributaria.gob.es/wlpl/TIKE-CONT/ws/SistemaFacturacion/VerifactuSOAP'
};
// Seal certificates (certificado de sello) use their own hosts
export const VF_ENDPOINT_SEAL: Record<VfEnv, string> = {
  sandbox: 'https://prewww10.aeat.es/wlpl/TIKE-CONT/ws/SistemaFacturacion/VerifactuSOAP',
  production: 'https://www10.agenciatributaria.gob.es/wlpl/TIKE-CONT/ws/SistemaFacturacion/VerifactuSOAP'
};
export const VF_QR: Record<VfEnv, string> = {
  sandbox: 'https://prewww2.aeat.es/wlpl/TIKE-CONT/ValidarQR',
  production: 'https://www2.agenciatributaria.gob.es/wlpl/TIKE-CONT/ValidarQR'
};

const NS_BASE = 'https://www2.agenciatributaria.gob.es/static_files/common/internet/dep/aplicaciones/es/aeat/tike/cont/ws/';
export const NS = { sf: `${NS_BASE}SuministroInformacion.xsd`, sfLR: `${NS_BASE}SuministroLR.xsd`, resp: `${NS_BASE}RespuestaSuministro.xsd` };

// ---------------------------------------------------------------- formats
const esc = (v: unknown) => String(v ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&apos;');
/** dd-mm-yyyy from yyyy-mm-dd */
export const vfDate = (iso: string) => { const [y, m, d] = iso.slice(0, 10).split('-'); return `${d}-${m}-${y}`; };
/** Amount as written in the XML and hashed: always two decimals */
export const vfAmount = (n: number) => (Math.round(n * 100) / 100).toFixed(2);
/** Now in Spain (Europe/Madrid) as yyyy-mm-ddThh:mm:ss+hh:mm */
export function vfTimestamp(at = new Date()) {
  const parts = new Intl.DateTimeFormat('en-GB', { timeZone: 'Europe/Madrid', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: false })
    .formatToParts(at).reduce((a: Record<string, string>, p) => ({ ...a, [p.type]: p.value }), {});
  const local = Date.UTC(+parts.year, +parts.month - 1, +parts.day, +(parts.hour === '24' ? '0' : parts.hour), +parts.minute, +parts.second);
  const off = Math.round((local - Math.floor(at.getTime() / 1000) * 1000) / 60000);
  const sign = off >= 0 ? '+' : '-';
  const hh = String(Math.floor(Math.abs(off) / 60)).padStart(2, '0'); const mm = String(Math.abs(off) % 60).padStart(2, '0');
  return `${parts.year}-${parts.month}-${parts.day}T${parts.hour === '24' ? '00' : parts.hour}:${parts.minute}:${parts.second}${sign}${hh}:${mm}`;
}

// ---------------------------------------------------------------- hash (huella)
const sha = (s: string) => createHash('sha256').update(s, 'utf8').digest('hex').toUpperCase();
const t = (v: unknown) => String(v ?? '').trim();

/** Huella of an issue record (RegistroAlta). Values exactly as written in the XML; previous huella empty on the first record. */
export const hashAlta = (r: { nif: string; number: string; date: string; type: string; vat: string; total: string; previous: string | null; at: string }) =>
  sha(`IDEmisorFactura=${t(r.nif)}&NumSerieFactura=${t(r.number)}&FechaExpedicionFactura=${t(r.date)}&TipoFactura=${t(r.type)}`
    + `&CuotaTotal=${t(r.vat)}&ImporteTotal=${t(r.total)}&Huella=${t(r.previous)}&FechaHoraHusoGenRegistro=${t(r.at)}`);

/** Huella of a cancellation record (RegistroAnulacion) */
export const hashAnulacion = (r: { nif: string; number: string; date: string; previous: string | null; at: string }) =>
  sha(`IDEmisorFacturaAnulada=${t(r.nif)}&NumSerieFacturaAnulada=${t(r.number)}&FechaExpedicionFacturaAnulada=${t(r.date)}`
    + `&Huella=${t(r.previous)}&FechaHoraHusoGenRegistro=${t(r.at)}`);

/** The AEAT's own worked examples (hash spec v0.1.2). Run on start of every send so a broken build never sends. */
export function selfTest() {
  const a1 = hashAlta({ nif: '89890001K', number: '12345678/G33', date: '01-01-2024', type: 'F1', vat: '12.35', total: '123.45', previous: null, at: '2024-01-01T19:20:30+01:00' });
  const a2 = hashAlta({ nif: '89890001K', number: '12345679/G34', date: '01-01-2024', type: 'F1', vat: '12.35', total: '123.45', previous: a1, at: '2024-01-01T19:20:35+01:00' });
  const c3 = hashAnulacion({ nif: '89890001K', number: '12345679/G34', date: '01-01-2024', previous: a2, at: '2024-01-01T19:20:40+01:00' });
  const ok = a1 === '3C464DAF61ACB827C65FDA19F352A4E3BDC2C640E9E9FC4CC058073F38F12F60'
    && a2 === 'F7B94CFD8924EDFF273501B01EE5153E4CE8F259766F88CF6ACB8935802A2B97'
    && c3 === '177547C0D57AC74748561D054A9CEC14B4C4EA23D1BEFD6F2E69E3A388F90C68';
  if (!ok) throw new Error('VERI*FACTU hash self-test failed');
  return true;
}

// ---------------------------------------------------------------- records
export type VfSystem = { producerName: string; producerNif?: string; producerOther?: { country: string; idType: string; id: string }; systemName: string; systemId: string; version: string; installation: string };
export type VfLine = { rate: number; base: number; vat: number; exempt?: string | null };   // exempt: E1..E6 cause, instead of S1
export type VfInvoice = {
  nif: string; issuerName: string; number: string; issueDate: string;               // issueDate yyyy-mm-dd
  type: 'F1' | 'F2' | 'R1' | 'R2' | 'R3' | 'R4' | 'R5' | 'F3';
  description: string; buyer?: { name: string; nif?: string; other?: { country: string; idType: string; id: string } } | null;
  lines: VfLine[]; corrected?: { number: string; issueDate: string }[]; correctionKind?: 'S' | 'I';
};
export type VfPrevious = { nif: string; number: string; date: string; huella: string } | null;

const systemXml = (s: VfSystem) => `<sf:SistemaInformatico><sf:NombreRazon>${esc(s.producerName)}</sf:NombreRazon>`
  + (s.producerNif ? `<sf:NIF>${esc(s.producerNif)}</sf:NIF>`
    : `<sf:IDOtro><sf:CodigoPais>${esc(s.producerOther?.country)}</sf:CodigoPais><sf:IDType>${esc(s.producerOther?.idType)}</sf:IDType><sf:ID>${esc(s.producerOther?.id)}</sf:ID></sf:IDOtro>`)
  + `<sf:NombreSistemaInformatico>${esc(s.systemName)}</sf:NombreSistemaInformatico><sf:IdSistemaInformatico>${esc(s.systemId)}</sf:IdSistemaInformatico>`
  + `<sf:Version>${esc(s.version)}</sf:Version><sf:NumeroInstalacion>${esc(s.installation)}</sf:NumeroInstalacion>`
  + `<sf:TipoUsoPosibleSoloVerifactu>S</sf:TipoUsoPosibleSoloVerifactu><sf:TipoUsoPosibleMultiOT>S</sf:TipoUsoPosibleMultiOT><sf:IndicadorMultiplesOT>S</sf:IndicadorMultiplesOT></sf:SistemaInformatico>`;

const chainXml = (p: VfPrevious) => p
  ? `<sf:Encadenamiento><sf:RegistroAnterior><sf:IDEmisorFactura>${esc(p.nif)}</sf:IDEmisorFactura><sf:NumSerieFactura>${esc(p.number)}</sf:NumSerieFactura><sf:FechaExpedicionFactura>${esc(p.date)}</sf:FechaExpedicionFactura><sf:Huella>${esc(p.huella)}</sf:Huella></sf:RegistroAnterior></sf:Encadenamiento>`
  : '<sf:Encadenamiento><sf:PrimerRegistro>S</sf:PrimerRegistro></sf:Encadenamiento>';

export class VfBuildError extends Error {}

/** Build one RegistroAlta. Returns the XML, its huella and the values the next record chains to. */
export function buildAlta(inv: VfInvoice, sys: VfSystem, prev: VfPrevious, at = vfTimestamp()) {
  if (!/^[A-Z0-9]{9}$/.test(inv.nif)) throw new VfBuildError('The Spanish tax number (NIF) must be 9 letters or digits.');
  if (!inv.number || inv.number.length > 60) throw new VfBuildError('The invoice number must be 1 to 60 characters.');
  if (!inv.lines.length || inv.lines.length > 12) throw new VfBuildError('An invoice record carries 1 to 12 VAT lines; group lines by VAT rate.');
  if (inv.type === 'F1' && !inv.buyer) throw new VfBuildError('A full invoice (F1) needs the buyer. Use F2 for a simplified invoice.');
  const date = vfDate(inv.issueDate);
  const vat = vfAmount(inv.lines.reduce((s, l) => s + l.vat, 0));
  const total = vfAmount(inv.lines.reduce((s, l) => s + l.base + l.vat, 0));
  const huella = hashAlta({ nif: inv.nif, number: inv.number, date, type: inv.type, vat, total, previous: prev?.huella || null, at });
  const buyer = inv.buyer
    ? `<sf:Destinatarios><sf:IDDestinatario><sf:NombreRazon>${esc(inv.buyer.name.slice(0, 120))}</sf:NombreRazon>`
      + (inv.buyer.nif ? `<sf:NIF>${esc(inv.buyer.nif)}</sf:NIF>`
        : `<sf:IDOtro><sf:CodigoPais>${esc(inv.buyer.other?.country)}</sf:CodigoPais><sf:IDType>${esc(inv.buyer.other?.idType)}</sf:IDType><sf:ID>${esc(inv.buyer.other?.id)}</sf:ID></sf:IDOtro>`)
      + '</sf:IDDestinatario></sf:Destinatarios>'
    : '';
  const rect = inv.type.startsWith('R')
    ? `<sf:TipoRectificativa>${inv.correctionKind || 'I'}</sf:TipoRectificativa>`
      + (inv.corrected?.length ? `<sf:FacturasRectificadas>${inv.corrected.map((c) => `<sf:IDFacturaRectificada><sf:IDEmisorFactura>${esc(inv.nif)}</sf:IDEmisorFactura><sf:NumSerieFactura>${esc(c.number)}</sf:NumSerieFactura><sf:FechaExpedicionFactura>${vfDate(c.issueDate)}</sf:FechaExpedicionFactura></sf:IDFacturaRectificada>`).join('')}</sf:FacturasRectificadas>` : '')
    : '';
  const desglose = inv.lines.map((l) => '<sf:DetalleDesglose><sf:Impuesto>01</sf:Impuesto><sf:ClaveRegimen>01</sf:ClaveRegimen>'
    + (l.exempt ? `<sf:OperacionExenta>${esc(l.exempt)}</sf:OperacionExenta>` : '<sf:CalificacionOperacion>S1</sf:CalificacionOperacion>')
    + (l.exempt ? '' : `<sf:TipoImpositivo>${vfAmount(l.rate)}</sf:TipoImpositivo>`)
    + `<sf:BaseImponibleOimporteNoSujeto>${vfAmount(l.base)}</sf:BaseImponibleOimporteNoSujeto>`
    + (l.exempt ? '' : `<sf:CuotaRepercutida>${vfAmount(l.vat)}</sf:CuotaRepercutida>`)
    + '</sf:DetalleDesglose>').join('');
  const xml = '<sfLR:RegistroFactura><sf:RegistroAlta><sf:IDVersion>1.0</sf:IDVersion>'
    + `<sf:IDFactura><sf:IDEmisorFactura>${esc(inv.nif)}</sf:IDEmisorFactura><sf:NumSerieFactura>${esc(inv.number)}</sf:NumSerieFactura><sf:FechaExpedicionFactura>${date}</sf:FechaExpedicionFactura></sf:IDFactura>`
    + `<sf:NombreRazonEmisor>${esc(inv.issuerName.slice(0, 120))}</sf:NombreRazonEmisor>`
    + `<sf:TipoFactura>${inv.type}</sf:TipoFactura>${rect}`
    + `<sf:DescripcionOperacion>${esc((inv.description || 'Venta').slice(0, 500))}</sf:DescripcionOperacion>`
    + buyer
    + `<sf:Desglose>${desglose}</sf:Desglose>`
    + `<sf:CuotaTotal>${vat}</sf:CuotaTotal><sf:ImporteTotal>${total}</sf:ImporteTotal>`
    + chainXml(prev) + systemXml(sys)
    + `<sf:FechaHoraHusoGenRegistro>${at}</sf:FechaHoraHusoGenRegistro><sf:TipoHuella>01</sf:TipoHuella><sf:Huella>${huella}</sf:Huella>`
    + '</sf:RegistroAlta></sfLR:RegistroFactura>';
  return { xml, huella, at, date, vat, total, next: { nif: inv.nif, number: inv.number, date, huella } as NonNullable<VfPrevious> };
}

/** Build one RegistroAnulacion (cancels an invoice already sent) */
export function buildAnulacion(c: { nif: string; number: string; issueDate: string }, sys: VfSystem, prev: VfPrevious, at = vfTimestamp()) {
  const date = vfDate(c.issueDate);
  const huella = hashAnulacion({ nif: c.nif, number: c.number, date, previous: prev?.huella || null, at });
  const xml = '<sfLR:RegistroFactura><sf:RegistroAnulacion><sf:IDVersion>1.0</sf:IDVersion>'
    + `<sf:IDFactura><sf:IDEmisorFacturaAnulada>${esc(c.nif)}</sf:IDEmisorFacturaAnulada><sf:NumSerieFacturaAnulada>${esc(c.number)}</sf:NumSerieFacturaAnulada><sf:FechaExpedicionFacturaAnulada>${date}</sf:FechaExpedicionFacturaAnulada></sf:IDFactura>`
    + chainXml(prev) + systemXml(sys)
    + `<sf:FechaHoraHusoGenRegistro>${at}</sf:FechaHoraHusoGenRegistro><sf:TipoHuella>01</sf:TipoHuella><sf:Huella>${huella}</sf:Huella>`
    + '</sf:RegistroAnulacion></sfLR:RegistroFactura>';
  return { xml, huella, at, next: { nif: c.nif, number: c.number, date, huella } as NonNullable<VfPrevious> };
}

/** SOAP 1.1 envelope around one or more RegistroFactura (max 1000) */
export const envelope = (issuer: { name: string; nif: string }, records: string[]) =>
  '<?xml version="1.0" encoding="UTF-8"?>'
  + `<soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/" xmlns:sfLR="${NS.sfLR}" xmlns:sf="${NS.sf}"><soapenv:Header/><soapenv:Body>`
  + `<sfLR:RegFactuSistemaFacturacion><sfLR:Cabecera><sf:ObligadoEmision><sf:NombreRazon>${esc(issuer.name.slice(0, 120))}</sf:NombreRazon><sf:NIF>${esc(issuer.nif)}</sf:NIF></sf:ObligadoEmision></sfLR:Cabecera>`
  + records.join('') + '</sfLR:RegFactuSistemaFacturacion></soapenv:Body></soapenv:Envelope>';

/** QR link printed on the invoice (with «VERI*FACTU» under it) */
export const qrUrl = (env: VfEnv, nif: string, number: string, issueDate: string, total: number) => {
  const q = new URLSearchParams({ nif, numserie: number, fecha: vfDate(issueDate), importe: vfAmount(total) });
  return `${VF_QR[env]}?${q.toString()}`;
};

// ---------------------------------------------------------------- response
const tag = (xml: string, name: string) => { const m = xml.match(new RegExp(`<(?:[A-Za-z0-9_]+:)?${name}(?:\\s[^>]*)?>([\\s\\S]*?)</(?:[A-Za-z0-9_]+:)?${name}>`)); return m ? m[1].trim() : null; };
export type VfResult = { sent: 'Correcto' | 'ParcialmenteCorrecto' | 'Incorrecto' | null; csv: string | null; lines: { number: string | null; state: string | null; code: string | null; message: string | null }[]; fault: string | null };
export function parseResponse(xml: string): VfResult {
  const fault = tag(xml, 'faultstring');
  const lines = Array.from(xml.matchAll(/<(?:[A-Za-z0-9_]+:)?RespuestaLinea(?:\s[^>]*)?>([\s\S]*?)<\/(?:[A-Za-z0-9_]+:)?RespuestaLinea>/g)).map((m) => ({
    number: tag(m[1], 'NumSerieFactura'), state: tag(m[1], 'EstadoRegistro'), code: tag(m[1], 'CodigoErrorRegistro'), message: tag(m[1], 'DescripcionErrorRegistro')
  }));
  return { sent: tag(xml, 'EstadoEnvio') as VfResult['sent'], csv: tag(xml, 'CSV'), lines, fault };
}

/** POST the envelope with the company's certificate (PKCS#12). */
export function send(env: VfEnv, body: string, cert: { pfx: Buffer; passphrase: string; seal?: boolean }): Promise<{ status: number; text: string }> {
  const url = new URL((cert.seal ? VF_ENDPOINT_SEAL : VF_ENDPOINT)[env]);
  return new Promise((resolve, reject) => {
    const req = https.request({
      hostname: url.hostname, path: url.pathname, method: 'POST', pfx: cert.pfx, passphrase: cert.passphrase, timeout: 30000,
      headers: { 'Content-Type': 'text/xml; charset=utf-8', SOAPAction: '""', 'Content-Length': Buffer.byteLength(body) }
    }, (res) => { let text = ''; res.setEncoding('utf8'); res.on('data', (c) => { text += c; }); res.on('end', () => resolve({ status: res.statusCode || 0, text })); });
    req.on('timeout', () => req.destroy(new Error('The AEAT took too long to answer')));
    req.on('error', reject);
    req.write(body); req.end();
  });
}

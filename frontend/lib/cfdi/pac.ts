// The PAC connector interface: a PAC (Proveedor Autorizado de Certificación) validates a sealed CFDI,
// adds the Timbre Fiscal Digital and reports it to SAT. Each adapter (finkok.ts, sw.ts) maps its own
// API to these four calls. Get-ly always seals the XML itself with the company CSD; PACs never get
// to sign on the company's behalf, they only receive the CSD for cancellation when their API needs it.
// Server only.

export type Env = 'sandbox' | 'production';
export type PacId = 'finkok' | 'sw';
export type Problem = { code: string; plain: string; message?: string };
export type PacCredentials = { user: string; password: string; token?: PacToken | null };
export type PacToken = { token: string; expires_at: string };

export type Answer<T = unknown> = {
  ok: boolean; data?: T; errors: Problem[]; httpStatus?: number; raw?: unknown; network?: string;
  retry?: boolean;          // worth trying again later (network trouble, PAC or SAT down)
  token?: PacToken | null;  // a new session token to keep
};

export type Stamp = { uuid: string; xml: string; fechaTimbrado: string; selloSAT: string; noCertificadoSAT: string; rfcProvCertif: string; selloCFD: string; cadenaTfd: string };
export type CancelInput = {
  rfcEmisor: string; uuid: string; motivo: '01' | '02' | '03' | '04'; folioSustitucion?: string | null;
  cerB64: string; keyB64: string; keyPassword: string;   // the CSD, for PACs that build and sign the request themselves
  signedRequest: string;                                 // the signed Cancelacion XML, for PACs that take it as is
};
export type CancelResult = { state: 'cancelled' | 'pending' | 'refused'; satCode?: string | null; acuse?: string | null; message?: string | null };
export type StatusInput = { uuid: string; rfcEmisor: string; rfcReceptor: string; total: number; selloTail?: string | null };
export type SatStatus = { codigo: string | null; estado: string | null; es_cancelable: string | null; estatus_cancelacion: string | null; efos?: string | null };

export interface PacAdapter {
  id: PacId;
  name: string;
  signUpUrl: Record<Env, string>;
  // Signs in or checks the credentials (no document is sent)
  check(env: Env, creds: PacCredentials): Promise<Answer<{ detail?: string }>>;
  stamp(env: Env, creds: PacCredentials, sealedXml: string): Promise<Answer<Stamp>>;
  cancel(env: Env, creds: PacCredentials, input: CancelInput): Promise<Answer<CancelResult>>;
  status(env: Env, creds: PacCredentials, input: StatusInput): Promise<Answer<SatStatus>>;
}

// ------------------------------------------------------------------ helpers shared by adapters
export const TIMEOUT_MS = 30000;

export async function http(url: string, init: RequestInit & { timeoutMs?: number }): Promise<{ status: number; text: string } | { network: string }> {
  const ctl = new AbortController();
  const t = setTimeout(() => ctl.abort(), init.timeoutMs ?? TIMEOUT_MS);
  try {
    const r = await fetch(url, { ...init, signal: ctl.signal });
    return { status: r.status, text: await r.text() };
  } catch (err: any) {
    return { network: err?.name === 'AbortError' ? 'The PAC did not answer in time' : String(err?.message || err) };
  } finally {
    clearTimeout(t);
  }
}

export const xmlEscape = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
export const xmlUnescape = (s: string) => s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'")
  .replace(/&#x([0-9a-f]+);/gi, (_, h) => String.fromCharCode(parseInt(h, 16))).replace(/&#([0-9]+);/g, (_, d) => String.fromCharCode(Number(d))).replace(/&amp;/g, '&');

// The text of the first element with this local name (any namespace prefix)
export function tag(xml: string, local: string): string | null {
  const m = new RegExp(`<(?:[A-Za-z0-9_]+:)?${local}(?:\\s[^>]*)?>([\\s\\S]*?)</(?:[A-Za-z0-9_]+:)?${local}>`).exec(xml);
  return m ? xmlUnescape(m[1].trim()) : null;
}
export function tags(xml: string, local: string): string[] {
  const re = new RegExp(`<(?:[A-Za-z0-9_]+:)?${local}(?:\\s[^>]*)?>([\\s\\S]*?)</(?:[A-Za-z0-9_]+:)?${local}>`, 'g');
  const out: string[] = []; let m: RegExpExecArray | null;
  while ((m = re.exec(xml))) out.push(xmlUnescape(m[1].trim()));
  return out;
}
export function attr(xmlFragment: string, name: string): string | null {
  const m = new RegExp(`\\s${name}="([^"]*)"`).exec(xmlFragment);
  return m ? xmlUnescape(m[1]) : null;
}

// Reads the Timbre Fiscal Digital 1.1 out of a stamped CFDI. Cadena original of the TFD (SAT's
// cadenaoriginal_TFD_1_1.xslt): ||Version|UUID|FechaTimbrado|RfcProvCertif|Leyenda|SelloCFD|NoCertificadoSAT||
export function readTfd(xml: string): Omit<Stamp, 'xml'> | null {
  const m = /<(?:[A-Za-z0-9_]+:)?TimbreFiscalDigital\s[^>]*>/.exec(xml);
  if (!m) return null;
  const t = m[0];
  const v = (k: string) => attr(t, k);
  const uuid = v('UUID');
  if (!uuid) return null;
  const parts = [v('Version') || '1.1', uuid, v('FechaTimbrado'), v('RfcProvCertif'), v('Leyenda'), v('SelloCFD'), v('NoCertificadoSAT')]
    .filter((x) => x != null && x !== '').map((x) => String(x).replace(/\s+/g, ' ').trim());
  return {
    uuid: uuid.toUpperCase(), fechaTimbrado: v('FechaTimbrado') || '', selloSAT: v('SelloSAT') || '', noCertificadoSAT: v('NoCertificadoSAT') || '',
    rfcProvCertif: v('RfcProvCertif') || '', selloCFD: v('SelloCFD') || '', cadenaTfd: `||${parts.join('|')}||`
  };
}

// SAT's public CFDI status service (the one behind the QR verification page). Works for production
// CFDI only; sandbox UUIDs are never reported to SAT, so adapters answer status from the PAC there.
const SAT_STATUS_URL = 'https://consultaqr.facturaelectronica.sat.gob.mx/ConsultaCFDIService.svc';

export async function satStatus(input: StatusInput): Promise<Answer<SatStatus>> {
  const total = input.total.toFixed(6).replace(/0+$/, '').replace(/\.$/, '.0');
  const expr = `?re=${xmlEscape(input.rfcEmisor)}&amp;rr=${xmlEscape(input.rfcReceptor)}&amp;tt=${total}&amp;id=${input.uuid.toUpperCase()}${input.selloTail ? `&amp;fe=${input.selloTail}` : ''}`;
  const body = `<soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/" xmlns:tem="http://tempuri.org/"><soapenv:Header/><soapenv:Body>`
    + `<tem:Consulta><tem:expresionImpresa><![CDATA[${expr.replace(/&amp;/g, '&')}]]></tem:expresionImpresa></tem:Consulta></soapenv:Body></soapenv:Envelope>`;
  const r = await http(SAT_STATUS_URL, { method: 'POST', headers: { 'Content-Type': 'text/xml; charset=utf-8', SOAPAction: 'http://tempuri.org/IConsultaCFDIService/Consulta' }, body });
  if ('network' in r) return { ok: false, errors: [{ code: 'NETWORK', plain: 'SAT’s status service could not be reached. Try again later.' }], network: r.network, retry: true };
  if (r.status !== 200) return { ok: false, httpStatus: r.status, errors: [{ code: `HTTP_${r.status}`, plain: 'SAT’s status service answered with an error. Try again later.' }], raw: r.text.slice(0, 2000), retry: true };
  return {
    ok: true, httpStatus: 200, errors: [],
    data: { codigo: tag(r.text, 'CodigoEstatus'), estado: tag(r.text, 'Estado'), es_cancelable: tag(r.text, 'EsCancelable'), estatus_cancelacion: tag(r.text, 'EstatusCancelacion'), efos: tag(r.text, 'ValidacionEFOS') }
  };
}

export const networkProblem = (network: string, pac: string): Problem => ({ code: 'NETWORK', plain: `${pac} could not be reached. The document stays queued and is sent again automatically.`, message: network });

// PEM text of a DER file (some PACs want PEM in base64)
export const pem = (label: string, b64: string) => `-----BEGIN ${label}-----\n${b64.replace(/\s+/g, '').match(/.{1,64}/g)!.join('\n')}\n-----END ${label}-----\n`;

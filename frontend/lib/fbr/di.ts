// FBR Digital Invoicing (Pakistan): builds the invoice JSON for the DI API from an ERP invoice,
// sends it, and turns FBR's answer into plain English. Field names follow FBR's "Technical
// Specification for DI API" (v1.12). Server only: tokens are passed in by the API route and never
// reach the browser.

export type Env = 'sandbox' | 'production';

export const DI_URLS = {
  sandbox: {
    post: 'https://gw.fbr.gov.pk/di_data/v1/di/postinvoicedata_sb',
    validate: 'https://gw.fbr.gov.pk/di_data/v1/di/validateinvoicedata_sb'
  },
  production: {
    post: 'https://gw.fbr.gov.pk/di_data/v1/di/postinvoicedata',
    validate: 'https://gw.fbr.gov.pk/di_data/v1/di/validateinvoicedata'
  }
} as const;

// FBR's province names, exactly as its reference API spells them
export const PROVINCES = ['PUNJAB', 'SINDH', 'KHYBER PAKHTUNKHWA', 'BALOCHISTAN', 'CAPITAL TERRITORY', 'GILGIT BALTISTAN', 'AZAD JAMMU AND KASHMIR'] as const;

// Sandbox scenarios (DI API v1.12, section 9). IRIS lists which ones a business must pass, by its
// business nature and sector, before it issues the production token.
export const SCENARIOS: { id: string; label: string; saleType: string }[] = [
  { id: 'SN001', label: 'Goods at standard rate to registered buyers', saleType: 'Goods at standard rate (default)' },
  { id: 'SN002', label: 'Goods at standard rate to unregistered buyers', saleType: 'Goods at standard rate (default)' },
  { id: 'SN003', label: 'Sale of steel (melted and re-rolled)', saleType: 'Steel Melting and re-rolling' },
  { id: 'SN004', label: 'Sale by ship breakers', saleType: 'Ship breaking' },
  { id: 'SN005', label: 'Reduced rate sale', saleType: 'Goods at Reduced Rate' },
  { id: 'SN006', label: 'Exempt goods sale', saleType: 'Exempt Goods' },
  { id: 'SN007', label: 'Zero-rated sale', saleType: 'Goods at zero-rate' },
  { id: 'SN008', label: 'Sale of 3rd Schedule goods', saleType: '3rd Schedule Goods' },
  { id: 'SN009', label: 'Cotton spinners buying from cotton ginners', saleType: 'Cotton Ginners' },
  { id: 'SN010', label: 'Telecom services', saleType: 'Telecommunication services' },
  { id: 'SN011', label: 'Toll manufacturing sale by the steel sector', saleType: 'Toll Manufacturing' },
  { id: 'SN012', label: 'Sale of petroleum products', saleType: 'Petroleum Products' },
  { id: 'SN013', label: 'Electricity supply to retailers', saleType: 'Electricity Supply to Retailers' },
  { id: 'SN014', label: 'Sale of gas to CNG stations', saleType: 'Gas to CNG stations' },
  { id: 'SN015', label: 'Sale of mobile phones', saleType: 'Mobile Phones' },
  { id: 'SN016', label: 'Processing or conversion of goods', saleType: 'Processing/ Conversion of Goods' },
  { id: 'SN017', label: 'Goods where FED is charged in sales tax mode', saleType: 'Goods (FED in ST Mode)' },
  { id: 'SN018', label: 'Services where FED is charged in sales tax mode', saleType: 'Services (FED in ST Mode)' },
  { id: 'SN019', label: 'Services rendered or provided', saleType: 'Services' },
  { id: 'SN020', label: 'Sale of electric vehicles', saleType: 'Electric Vehicle' },
  { id: 'SN021', label: 'Sale of cement or concrete blocks', saleType: 'Cement /Concrete Block' },
  { id: 'SN022', label: 'Sale of potassium chlorate', saleType: 'Potassium Chlorate' },
  { id: 'SN023', label: 'Sale of CNG', saleType: 'CNG Sales' },
  { id: 'SN024', label: 'Goods listed in SRO 297(I)/2023', saleType: 'Goods as per SRO.297(I)/2023' },
  { id: 'SN025', label: 'Drugs at fixed sales tax rate (Eighth Schedule, serial 81)', saleType: 'Non-Adjustable Supplies' },
  { id: 'SN026', label: 'Retail sale to end consumer at standard rate', saleType: 'Goods at standard rate (default)' },
  { id: 'SN027', label: 'Retail sale to end consumer of 3rd Schedule goods', saleType: '3rd Schedule Goods' },
  { id: 'SN028', label: 'Retail sale to end consumer at reduced rate', saleType: 'Goods at Reduced Rate' }
];

export type DiSettings = {
  environment: Env; seller_ntn: string | null; seller_strn: string | null; business_name: string | null; province: string | null;
  address: string | null; default_scenario: string | null; default_hs_code: string | null; default_uom: string | null; default_sale_type: string | null;
};

export type DiSource = {
  id: string; number: string; date: string; currency: string | null; subtotal: number; tax: number; total: number; description: string | null;
  buyer: { name: string | null; address: string | null; tax_number: string | null; registration: string | null; ntn_cnic: string | null; province: string | null };
  lines: { description: string; quantity: number; unit_price: number; tax_rate: number | null; tax_name: string | null; unit: string | null;
    hs_code: string | null; uom: string | null; sale_type: string | null; sro_schedule_no: string | null; sro_item_serial_no: string | null; fixed_value: number | null }[];
};

export class BuildError extends Error {
  problems: string[];
  constructor(problems: string[]) { super(problems.join(' ')); this.name = 'BuildError'; this.problems = problems; }
}

const r2 = (n: number) => Math.round((Number(n) || 0) * 100) / 100;
const digits = (v: string | null | undefined) => String(v || '').replace(/[^0-9]/g, '');

// Further tax: an extra 4% (Sixth Schedule rule, s.3(1A)) when a registered seller sells taxable goods
// to an unregistered buyer at the standard rate. FBR accepts it per line in "furtherTax".
export const FURTHER_TAX_RATE = 4;

export function buildDiInvoice(s: DiSettings, src: DiSource, opts: { scenario?: string | null; sandbox: boolean }) {
  const problems: string[] = [];
  const sellerNtn = digits(s.seller_ntn);
  if (!/^(\d{7}|\d{13})$/.test(sellerNtn)) problems.push('Add your 7-digit NTN (or 13-digit CNIC) on the FBR page.');
  if (!s.business_name) problems.push('Add your business name as registered with FBR.');
  if (!s.province || !PROVINCES.includes(s.province as any)) problems.push('Choose your province on the FBR page.');
  if (!s.address) problems.push('Add your business address on the FBR page.');
  if (String(src.currency || 'PKR').toUpperCase() !== 'PKR') problems.push(`FBR invoices must be in Pakistani rupees; this invoice is in ${src.currency}.`);

  const buyerId = digits(src.buyer.ntn_cnic || src.buyer.tax_number);
  const validBuyer = /^(\d{7}|\d{9}|\d{13})$/.test(buyerId);
  const registered = src.buyer.registration === 'Registered' && validBuyer;
  if (src.buyer.registration === 'Registered' && !registered) problems.push('This customer is marked registered but has no valid NTN or CNIC.');
  const buyerProvince = src.buyer.province && PROVINCES.includes(src.buyer.province as any) ? src.buyer.province : s.province;

  const scenario = (opts.scenario || s.default_scenario || (registered ? 'SN001' : 'SN002')).toUpperCase();
  const scenarioInfo = SCENARIOS.find((x) => x.id === scenario);

  const lines = src.lines.length ? src.lines : [{
    description: src.description || `Invoice ${src.number}`, quantity: 1, unit_price: src.subtotal,
    tax_rate: src.subtotal > 0 ? r2((src.tax * 100) / src.subtotal) : 0, tax_name: null, unit: null, hs_code: null, uom: null,
    sale_type: null, sro_schedule_no: null, sro_item_serial_no: null, fixed_value: null
  }];

  const invoiceRate = Number(src.subtotal) > 0 ? r2((Number(src.tax) * 100) / Number(src.subtotal)) : 0;
  const items = lines.map((l, i) => {
    const hs = l.hs_code || s.default_hs_code;
    if (!hs || !/^\d{4}\.\d{4}$/.test(hs)) problems.push(`Line ${i + 1} (${l.description}) needs an HS code like 0101.2100: set it on the item or a default on the FBR page.`);
    const qty = Number(l.quantity) || 1;
    const value = r2(qty * Number(l.unit_price || 0));
    // A line with no tax rate of its own takes the invoice's overall rate
    const rate = l.tax_rate == null ? invoiceRate : Number(l.tax_rate);
    const tax = r2((value * rate) / 100);
    const saleType = l.sale_type || (scenarioInfo && scenario !== 'SN001' && scenario !== 'SN002' ? scenarioInfo.saleType : null) || s.default_sale_type || 'Goods at standard rate (default)';
    const standard = /standard rate/i.test(saleType);
    const furtherTax = !registered && standard && rate > 0 ? r2((value * FURTHER_TAX_RATE) / 100) : 0;
    return {
      hsCode: hs || '',
      productDescription: String(l.description || 'Item').slice(0, 300),
      rate: rate ? `${rate}%` : (/exempt/i.test(saleType) ? 'Exempt' : '0%'),
      uoM: l.uom || s.default_uom || 'Numbers, pieces, units',
      quantity: qty,
      totalValues: r2(value + tax + furtherTax),
      valueSalesExcludingST: value,
      fixedNotifiedValueOrRetailPrice: r2(Number(l.fixed_value || 0) * (l.fixed_value ? qty : 0)),
      salesTaxApplicable: tax,
      salesTaxWithheldAtSource: 0,
      extraTax: '',
      furtherTax,
      sroScheduleNo: l.sro_schedule_no || '',
      fedPayable: 0,
      discount: 0,
      saleType,
      sroItemSerialNo: l.sro_item_serial_no || ''
    };
  });

  if (problems.length) throw new BuildError(problems);

  return {
    invoiceType: 'Sale Invoice',
    invoiceDate: String(src.date).slice(0, 10),
    sellerNTNCNIC: sellerNtn,
    sellerBusinessName: s.business_name!,
    sellerProvince: s.province!,
    sellerAddress: s.address!,
    buyerNTNCNIC: validBuyer ? buyerId : '',
    buyerBusinessName: src.buyer.name || 'Walk-in customer',
    buyerProvince: buyerProvince!,
    buyerAddress: src.buyer.address || buyerProvince || '',
    buyerRegistrationType: registered ? 'Registered' : 'Unregistered',
    invoiceRefNo: '',
    ...(opts.sandbox ? { scenarioId: scenario } : {}),
    items
  };
}

export type DiAnswer = {
  ok: boolean; network?: string; httpStatus: number; invoiceNumber: string | null; dated: string | null;
  errors: { code: string; message: string; plain: string; item?: number }[]; body: any;
};

// Plain English for the error codes FBR returns most often
const PLAIN: Record<string, string> = {
  '0001': 'FBR says the seller isn’t registered for sales tax. Check the NTN on the FBR page.',
  '0002': 'The buyer’s NTN or CNIC isn’t valid. An NTN has 7 (or 9) digits and a CNIC 13.',
  '0003': 'The invoice type isn’t one FBR accepts (Sale Invoice or Debit Note).',
  '0005': 'The invoice date isn’t in the format FBR expects (YYYY-MM-DD).',
  '0007': 'The sale type doesn’t fit this invoice.',
  '0008': 'Sales tax withheld at source must be zero or equal to the sales tax.',
  '0009': 'A registered buyer needs their NTN or CNIC. Add it to the customer on the FBR page.',
  '0010': 'The buyer’s name is missing.',
  '0012': 'Say whether the buyer is registered or unregistered.',
  '0013': 'The sale type isn’t valid. Pick one from FBR’s list.',
  '0018': 'Sales tax is missing on a line.',
  '0019': 'An HS code is missing. Set it on the item or a default on the FBR page.',
  '0020': 'The tax rate is missing on a line.',
  '0021': 'The value excluding sales tax or the quantity is missing on a line.',
  '0044': 'An HS code is missing. Set it on the item or a default on the FBR page.',
  '0046': 'The tax rate is missing on a line.',
  '0052': 'FBR doesn’t accept this HS code for the invoice. Check the item’s HS code.',
  '0053': 'The buyer registration type isn’t valid.',
  '0058': 'You can’t invoice yourself: the buyer NTN is the same as yours.',
  '0070': 'Tax withheld at source isn’t allowed for unregistered buyers.',
  '0073': 'Your province is missing. Choose it on the FBR page.',
  '0074': 'The buyer’s province (destination of supply) is missing.',
  '0077': 'This sale type needs the SRO or schedule number on the item.',
  '0078': 'This sale type needs the SRO item serial number on the item.',
  '0080': 'Further tax is missing for a sale to an unregistered buyer.',
  '0083': 'The seller registration number doesn’t match the token.',
  '0088': 'The invoice number may only use letters, numbers and dashes between them.',
  '0090': 'This sale type needs the notified value or retail price on the item.',
  '0091': 'Extra tax must be empty for this sale type.',
  '0098': 'The quantity is missing on a line.',
  '0099': 'The unit of measure is missing or doesn’t match the HS code.',
  '0102': 'The tax for 3rd Schedule goods doesn’t match the retail price.',
  '0104': 'The sales tax doesn’t match the rate times the value.',
  '0106': 'FBR says the buyer isn’t registered for sales tax. Mark them unregistered.',
  '0108': 'Your NTN isn’t valid. Check it on the FBR page.',
  '0300': 'A number on the invoice has too many decimals or isn’t a number.',
  '0401': 'Your NTN has no valid FBR token. Use the token IRIS gave this business, for the right environment.',
  '0402': 'The buyer’s NTN has no valid FBR token.'
};

export function readDiAnswer(status: number, body: any, network?: string, needNumber = false): DiAnswer {
  if (network) return { ok: false, network, httpStatus: 0, invoiceNumber: null, dated: null, errors: [{ code: 'NETWORK', message: network, plain: 'FBR couldn’t be reached. It will be tried again by itself.' }], body: null };
  if (status === 401 || status === 403) {
    return { ok: false, httpStatus: status, invoiceNumber: null, dated: null, body,
      errors: [{ code: 'TOKEN', message: body?.fault?.message || `HTTP ${status}`, plain: status === 403 ? 'FBR blocked this request. Check that the token is the one IRIS issued for this environment and that this server’s IP address is whitelisted in IRIS.' : 'FBR refused the token. Check the security token on the FBR page (sandbox and production tokens are different).' }] };
  }
  const v = body?.validationResponse || body?.ValidationResponse || {};
  const errors: DiAnswer['errors'] = [];
  const push = (code: string, message: string, item?: number) => {
    if (!code && !message) return;
    errors.push({ code: code || 'FBR', message, plain: PLAIN[code] || message || 'FBR rejected this invoice.', ...(item ? { item } : {}) });
  };
  if (v.status && String(v.status).toLowerCase() !== 'valid') push(String(v.errorCode || ''), String(v.error || ''));
  for (const it of v.invoiceStatuses || []) {
    if (it && String(it.status || '').toLowerCase() !== 'valid') push(String(it.errorCode || ''), String(it.error || ''), Number(it.itemSNo) || undefined);
  }
  const ok = status >= 200 && status < 300 && String(v.statusCode || '') === '00' && errors.length === 0 && (!needNumber || !!body?.invoiceNumber);
  if (!ok && !errors.length) push('HTTP', `FBR answered ${status}${typeof body === 'string' ? `: ${body.slice(0, 200)}` : ''}`);
  return { ok, httpStatus: status, invoiceNumber: body?.invoiceNumber || null, dated: body?.dated || null, errors, body };
}

export async function callDi(env: Env, action: 'post' | 'validate', token: string, payload: unknown): Promise<DiAnswer> {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 25000);
  try {
    const res = await fetch(DI_URLS[env][action], {
      method: 'POST', signal: ctrl.signal,
      headers: { 'Content-Type': 'application/json', Accept: 'application/json', Authorization: `Bearer ${token}` },
      body: JSON.stringify(payload)
    });
    const text = await res.text();
    let body: any = text;
    try { body = JSON.parse(text); } catch { /* not JSON */ }
    return readDiAnswer(res.status, body, undefined, action === 'post');
  } catch (err: any) {
    return readDiAnswer(0, null, err?.name === 'AbortError' ? 'FBR took too long to answer' : String(err?.message || err));
  } finally {
    clearTimeout(timer);
  }
}

// Network trouble and FBR's own server errors are tried again; validation errors wait for a person
export const diRetryable = (a: DiAnswer) => !!a.network || a.httpStatus >= 500 || a.httpStatus === 429;

// Salary payment files for banks, beyond the Gulf WPS files in lib/people.ts:
//  - SEPA credit transfer, ISO 20022 pain.001.001.09 (EPC rulebook): every SEPA country, euro payrolls
//  - ISO 20022 pain.001.001.09 for any other bank and currency, with IBAN or a local account and clearing code
//  - NACHA ACH PPD credits: US payroll direct deposit
// Each person needs an account (IBAN, or account number) and, outside IBAN countries, a bank or clearing code.

const paid = (files: any) => files.lines.filter((line: any) => Number(line.net) > 0);
const cents = (value: unknown) => Math.round(Number(value || 0) * 100);
const amount = (value: unknown) => (cents(value) / 100).toFixed(2);

const xml = (value: unknown) => String(value ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&apos;');

// SEPA allows only a basic Latin set: letters without accents are spelled out, accents are dropped,
// & becomes +, and anything else becomes a space
const LATIN: Record<string, string> = {
  ß: 'ss', ẞ: 'SS', æ: 'ae', Æ: 'AE', ø: 'o', Ø: 'O', œ: 'oe', Œ: 'OE', ł: 'l', Ł: 'L', đ: 'd', Đ: 'D', þ: 'th', Þ: 'TH', ð: 'd', Ð: 'D', ı: 'i', '&': '+'
};
export const sepaText = (value: unknown, max: number) =>
  String(value ?? '').replace(/[ßẞæÆøØœŒłŁđĐþÞðÐı&]/g, (ch) => LATIN[ch]).normalize('NFD').replace(/[̀-ͯ]/g, '')
    .replace(/[^A-Za-z0-9/\-?:().,'+ ]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, max);
const plainText = (value: unknown, max: number) => String(value ?? '').replace(/\s+/g, ' ').trim().slice(0, max);

const compact = (value: unknown) => String(value ?? '').replace(/[\s-]/g, '').toUpperCase();
export const isIban = (value: unknown) => /^[A-Z]{2}\d{2}[A-Z0-9]{10,30}$/.test(compact(value));
export const isBic = (value: unknown) => /^[A-Z]{4}[A-Z]{2}[A-Z0-9]{2}([A-Z0-9]{3})?$/.test(compact(value));

// ISO 20022 clearing system codes for local bank codes, by currency
const CLEARING: Record<string, string> = { USD: 'USABA', GBP: 'GBDSC', INR: 'INFSC', AUD: 'AUBSB', CAD: 'CACPA', NZD: 'NZNCC', ZAR: 'ZANCC', HKD: 'HKNCC', JPY: 'JPZGN', CNY: 'CNAPS' };

const stamp = (now: Date) => now.toISOString().replace(/[-:T]/g, '').slice(0, 14);
const isoNow = (now: Date) => now.toISOString().slice(0, 19);

export type PayFileIssue = { name: string; problem: string };

// Problems that would make a bank reject the file, per person and for the company
export const payFileIssues = (files: any, kind: 'sepa' | 'iso' | 'nacha'): PayFileIssue[] => {
  const issues: PayFileIssue[] = [];
  const company = files.company || {};
  if (kind === 'nacha') {
    if (!abaValid(company.bank_code)) issues.push({ name: 'Company', problem: 'needs your bank\'s 9-digit routing number as the bank code' });
    if (!String(company.employer_reference || '').trim()) issues.push({ name: 'Company', problem: 'needs your ACH company ID (usually 1 plus your EIN) as the employer reference' });
  } else {
    if (!String(company.iban || '').trim()) issues.push({ name: 'Company', problem: 'needs the account salaries are paid from' });
    if (kind === 'sepa' && !isIban(company.iban)) issues.push({ name: 'Company', problem: 'needs an IBAN for SEPA' });
  }
  for (const line of paid(files)) {
    if (kind === 'nacha') {
      if (!abaValid(line.bank_code)) issues.push({ name: line.name, problem: 'needs a valid 9-digit routing number as the bank code' });
      if (!/^[0-9A-Za-z-]{1,17}$/.test(String(line.iban || '').trim())) issues.push({ name: line.name, problem: 'needs an account number of up to 17 characters' });
    } else if (kind === 'sepa') {
      if (!isIban(line.iban)) issues.push({ name: line.name, problem: 'needs an IBAN' });
    } else {
      if (!String(line.iban || '').trim()) issues.push({ name: line.name, problem: 'needs an IBAN or account number' });
      else if (!isIban(line.iban) && !String(line.bank_code || '').trim()) issues.push({ name: line.name, problem: 'needs a bank code (BIC, IFSC, sort code or similar) with a local account number' });
    }
  }
  return issues;
};

// UAE WPS SIF: what agents reject before upload (MOHRE IDs, 9-digit routing codes, AE IBAN or salary card)
export const uaeSifIssues = (files: any): PayFileIssue[] => {
  const issues: PayFileIssue[] = [];
  const company = files.company || {};
  const digits = (value: unknown) => String(value || '').replace(/\s/g, '');
  if (!/^\d{13}$/.test(digits(company.establishment_id))) issues.push({ name: 'Company', problem: 'needs the 13-digit MOHRE establishment (employer) ID' });
  if (!/^\d{9}$/.test(digits(company.bank_code))) issues.push({ name: 'Company', problem: 'needs your bank\'s 9-digit routing code (agent ID) as the bank code' });
  if (files.currency !== 'AED') issues.push({ name: 'Company', problem: `keeps its books in ${files.currency}; the UAE file pays in AED, so set AED as the base currency` });
  for (const line of paid(files)) {
    const id = digits(line.national_id);
    if (!/^\d{14}$/.test(id)) {
      issues.push({ name: line.name, problem: /^784\d{12}$/.test(id) ? 'has an Emirates ID; the file needs the 14-digit labour card personal number' : 'needs the 14-digit labour card personal number' });
    }
    if (!/^\d{9}$/.test(digits(line.bank_code))) issues.push({ name: line.name, problem: 'needs the 9-digit routing code of their bank or exchange house' });
    const account = digits(line.iban).toUpperCase();
    if (!/^AE\d{21}$/.test(account) && !/^\d{16}$/.test(account)) issues.push({ name: line.name, problem: 'needs an AE IBAN (23 characters) or a 16-digit salary card number' });
  }
  return issues;
};

const agent = (code: unknown, currency: string) => {
  const value = compact(code);
  if (!value) return '';
  if (isBic(value)) return `<FinInstnId><BICFI>${xml(value)}</BICFI></FinInstnId>`;
  const system = CLEARING[currency];
  return `<FinInstnId><ClrSysMmbId>${system ? `<ClrSysId><Cd>${system}</Cd></ClrSysId>` : ''}<MmbId>${xml(String(code).trim().slice(0, 35))}</MmbId></ClrSysMmbId></FinInstnId>`;
};

const account = (value: unknown) => isIban(value)
  ? `<Id><IBAN>${xml(compact(value))}</IBAN></Id>`
  : `<Id><Othr><Id>${xml(String(value ?? '').trim().slice(0, 34))}</Id></Othr></Id>`;

// One pain.001.001.09 message; sepa narrows it to the EPC rulebook (EUR, IBAN, SEPA service level, SLEV, Latin text)
export const pain001 = (files: any, sepa: boolean, now = new Date()) => {
  const lines = paid(files);
  const currency = sepa ? 'EUR' : String(files.currency || 'EUR');
  const text = sepa ? sepaText : plainText;
  const month = files.run.period_start.slice(0, 7);
  const msgId = `SAL${stamp(now)}${String(files.run.run_number ?? '').padStart(3, '0')}`.slice(0, 35);
  const total = lines.reduce((sum: number, line: any) => sum + cents(line.net), 0);
  const company = files.company || {};
  const debtorName = text(company.name || 'Employer', 70);
  const debtorAgent = agent(company.bank_code, currency) || '<FinInstnId><Othr><Id>NOTPROVIDED</Id></Othr></FinInstnId>';
  const txs = lines.map((line: any, i: number) => {
    const creditorAgent = agent(line.bank_code, currency);
    return [
      '<CdtTrfTxInf>',
      `<PmtId><EndToEndId>${xml(`${msgId.slice(0, 26)}-${String(i + 1).padStart(5, '0')}`.slice(0, 35))}</EndToEndId></PmtId>`,
      `<Amt><InstdAmt Ccy="${currency}">${amount(line.net)}</InstdAmt></Amt>`,
      creditorAgent ? `<CdtrAgt>${creditorAgent}</CdtrAgt>` : '',
      `<Cdtr><Nm>${xml(text(line.name, 70))}</Nm></Cdtr>`,
      `<CdtrAcct>${account(line.iban)}</CdtrAcct>`,
      '<Purp><Cd>SALA</Cd></Purp>',
      `<RmtInf><Ustrd>${xml(text(`Salary ${month}`, 140))}</Ustrd></RmtInf>`,
      '</CdtTrfTxInf>'
    ].join('');
  });
  return [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<Document xmlns="urn:iso:std:iso:20022:tech:xsd:pain.001.001.09">',
    '<CstmrCdtTrfInitn>',
    `<GrpHdr><MsgId>${xml(msgId)}</MsgId><CreDtTm>${isoNow(now)}</CreDtTm><NbOfTxs>${lines.length}</NbOfTxs>`,
    `<CtrlSum>${(total / 100).toFixed(2)}</CtrlSum><InitgPty><Nm>${xml(debtorName)}</Nm></InitgPty></GrpHdr>`,
    `<PmtInf><PmtInfId>${xml(`${msgId}-1`.slice(0, 35))}</PmtInfId><PmtMtd>TRF</PmtMtd><BtchBookg>true</BtchBookg>`,
    `<NbOfTxs>${lines.length}</NbOfTxs><CtrlSum>${(total / 100).toFixed(2)}</CtrlSum>`,
    `<PmtTpInf>${sepa ? '<SvcLvl><Cd>SEPA</Cd></SvcLvl>' : ''}<CtgyPurp><Cd>SALA</Cd></CtgyPurp></PmtTpInf>`,
    `<ReqdExctnDt><Dt>${files.run.pay_date}</Dt></ReqdExctnDt>`,
    `<Dbtr><Nm>${xml(debtorName)}</Nm></Dbtr>`,
    `<DbtrAcct>${account(company.iban)}</DbtrAcct>`,
    `<DbtrAgt>${debtorAgent}</DbtrAgt>`,
    `<ChrgBr>${sepa ? 'SLEV' : 'SHAR'}</ChrgBr>`,
    ...txs,
    '</PmtInf>',
    '</CstmrCdtTrfInitn>',
    '</Document>',
    ''
  ].join('\n');
};

// ABA routing number check digit: 3-7-1 weights, sum divisible by 10
export const abaValid = (value: unknown) => {
  const digits = String(value ?? '').replace(/\D/g, '');
  if (digits.length !== 9) return false;
  const d = digits.split('').map(Number);
  return (3 * (d[0] + d[3] + d[6]) + 7 * (d[1] + d[4] + d[7]) + (d[2] + d[5] + d[8])) % 10 === 0;
};

const left = (value: unknown, size: number) => String(value ?? '').toUpperCase().replace(/[^A-Z0-9 .,&'\-/()]/g, ' ').slice(0, size).padEnd(size, ' ');
const right = (value: unknown, size: number) => String(value ?? '').replace(/\D/g, '').slice(-size).padStart(size, '0');
const yymmdd = (date: Date) => `${String(date.getFullYear()).slice(2)}${String(date.getMonth() + 1).padStart(2, '0')}${String(date.getDate()).padStart(2, '0')}`;

// NACHA ACH file: one PPD batch of credits (service class 220), 94-character records, blocked to tens with 9s.
// Accounts are treated as checking (code 22); change to 32 for savings in your bank portal if needed.
export const nachaAch = (files: any, now = new Date()) => {
  const lines = paid(files);
  const company = files.company || {};
  const odfi = String(company.bank_code || '').replace(/\D/g, '').padStart(9, '0').slice(-9);
  const companyId = left(String(company.employer_reference || '').replace(/[^0-9A-Za-z]/g, ''), 10);
  const effective = new Date(`${files.run.pay_date}T12:00:00`);
  const records: string[] = [];
  records.push(['1', '01', ` ${odfi}`, ` ${odfi}`, yymmdd(now), `${String(now.getHours()).padStart(2, '0')}${String(now.getMinutes()).padStart(2, '0')}`,
    'A', '094', '10', '1', left('', 23), left(company.name, 23), left('PAYROLL', 8)].join(''));
  records.push(['5', '220', left(company.name, 16), left('', 20), companyId, 'PPD', left('PAYROLL', 10),
    left(yymmdd(effective).slice(0, 6), 6), yymmdd(effective), '   ', '1', odfi.slice(0, 8), right(1, 7)].join(''));
  let hash = 0;
  let credit = 0;
  lines.forEach((line: any, i: number) => {
    const rdfi = String(line.bank_code || '').replace(/\D/g, '').padStart(9, '0').slice(-9);
    hash += Number(rdfi.slice(0, 8));
    credit += cents(line.net);
    records.push(['6', '22', rdfi.slice(0, 8), rdfi.slice(8), left(String(line.iban || '').replace(/[^0-9A-Za-z-]/g, ''), 17),
      right(cents(line.net), 10), left(line.employee_number, 15), left(line.name, 22), '  ', '0', `${odfi.slice(0, 8)}${right(i + 1, 7)}`].join(''));
  });
  const hashText = right(String(hash).slice(-10), 10);
  records.push(['8', '220', right(lines.length, 6), hashText, right(0, 12), right(credit, 12), companyId, ' '.repeat(19), ' '.repeat(6),
    odfi.slice(0, 8), right(1, 7)].join(''));
  const count = records.length + 1;
  const blocks = Math.ceil(count / 10);
  records.push(['9', right(1, 6), right(blocks, 6), right(lines.length, 8), hashText, right(0, 12), right(credit, 12), ' '.repeat(39)].join(''));
  while (records.length % 10 !== 0) records.push('9'.repeat(94));
  return records.join('\r\n') + '\r\n';
};

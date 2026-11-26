// Shared bits for Payroll rules, Recruitment and Learning (all in the HR product)
import { money } from './api';

export const COUNTRIES: Record<string, string> = {
  SA: 'Saudi Arabia',
  AE: 'United Arab Emirates',
  GB: 'United Kingdom',
  US: 'United States'
};

// Where each pack's starting figures came from, and where the company files
export const RULE_SOURCES: Record<string, { label: string; url: string }[]> = {
  SA: [
    { label: 'GOSI: social insurance contributions', url: 'https://beta.gosi.gov.sa/en/social-insurance' },
    { label: 'Social Insurance Law (Royal Decree M/273)', url: 'https://misa.gov.sa/app/uploads/2025/07/Social-Insurance-Law.pdf' },
    { label: 'HRSD: end of service award', url: 'https://hrsd.gov.sa/en/knowledge-centre/articles/317' }
  ],
  AE: [
    { label: 'u.ae: end of service gratuity', url: 'https://u.ae/en/information-and-services/jobs/Sector-of-employment/employment-in-the-private-sector/end-of-service-benefits-for-employees-in-the-private-sector' },
    { label: 'GPSSA: Federal Law 57 of 2023', url: 'https://www.gpssa.gov.ae/pages/en/media-center/news/gpssa-reviews-most-prominent-features-federal-law-no-57-2023' },
    { label: 'MOHRE: Wages Protection System', url: 'https://www.mohre.gov.ae/en/guidance-and-awareness-portal-new/wages-protection-system' }
  ],
  GB: [{ label: 'GOV.UK: rates and thresholds for employers 2026 to 2027', url: 'https://www.gov.uk/guidance/rates-and-thresholds-for-employers-2026-to-2027' }],
  US: [
    { label: 'IRS: 2026 tax brackets and standard deduction', url: 'https://www.irs.gov/newsroom/irs-releases-tax-inflation-adjustments-for-tax-year-2026-including-amendments-from-the-one-big-beautiful-bill' },
    { label: 'IRS Publication 15-T (withholding methods)', url: 'https://www.irs.gov/publications/p15t' },
    { label: 'IRS: Social Security and Medicare', url: 'https://www.irs.gov/taxtopics/tc751' }
  ]
};

export const FILING: Record<string, { where: string; url: string; line: string }> = {
  SA: { where: 'GOSI portal', url: 'https://www.gosi.gov.sa', line: 'Pay GOSI contributions through the GOSI portal. Wages go through your bank and Mudad for WPS.' },
  AE: { where: 'Your WPS agent and GPSSA', url: 'https://www.mohre.gov.ae', line: 'Pay wages through your WPS bank or exchange house. Pay GPSSA pension for UAE nationals through GPSSA.' },
  GB: { where: 'HMRC', url: 'https://www.gov.uk/running-payroll', line: 'Report each payday to HMRC (an FPS) from HMRC-recognised software, then pay HMRC by the 22nd of the next month.' },
  US: { where: 'IRS (EFTPS) and your state', url: 'https://www.eftps.gov', line: 'Deposit federal withholding and FICA through EFTPS and file Form 941. File state tax with your state agency.' },
  '': { where: 'Your tax office', url: '', line: 'People without a rule pack use the flat rates in HR settings.' }
};

// Country name for any ISO code, including packs made from Get-ly's country packs
export const countryLabel = (code: string) => {
  if (!code) return 'Other';
  if (COUNTRIES[code]) return COUNTRIES[code];
  try {
    return new Intl.DisplayNames(['en'], { type: 'region' }).of(code) || code;
  } catch {
    return code;
  }
};

// Filing line for countries without a hand-written one
export const filingFor = (code: string) => FILING[code] || (code ? {
  where: `the ${countryLabel(code)} social insurance and tax authorities`, url: '',
  line: 'Pay the social insurance and any tax withheld below to the authority that collects it, by its deadline.'
} : FILING['']);

export const cash = (value: unknown, currency?: string) => money(Number(value || 0), currency || undefined);

export const getPath = (object: any, path: string) =>
  path.split('.').reduce((value, key) => (value === null || value === undefined ? undefined : value[key]), object);

export const setPath = (object: any, path: string, value: unknown) => {
  const copy = JSON.parse(JSON.stringify(object || {}));
  const keys = path.split('.');
  let at = copy;
  keys.slice(0, -1).forEach((key) => {
    if (at[key] === null || typeof at[key] !== 'object') at[key] = {};
    at = at[key];
  });
  at[keys[keys.length - 1]] = value;
  return copy;
};

export const STAGES = [
  { key: 'applied', label: 'Applied', badge: 'new' },
  { key: 'screening', label: 'Screening', badge: 'pending' },
  { key: 'interview', label: 'Interview', badge: 'scheduled' },
  { key: 'offer', label: 'Offer', badge: 'sent' },
  { key: 'hired', label: 'Hired', badge: 'won' },
  { key: 'rejected', label: 'Not moving forward', badge: 'declined' }
];
export const stageOf = (key: string) => STAGES.find((stage) => stage.key === key) || STAGES[0];

export const WORK_TYPES: Record<string, string> = { full_time: 'Full time', part_time: 'Part time', contractor: 'Contractor' };
export const WORK_MODES: Record<string, string> = { on_site: 'On site', hybrid: 'Hybrid', remote: 'Remote' };
export const RECOMMEND: Record<string, string> = { strong_yes: 'Strong yes', yes: 'Yes', no: 'No', strong_no: 'Strong no' };

export const TRAINING_STATES: Record<string, { label: string; badge: string }> = {
  not_started: { label: 'Not started', badge: 'draft' },
  in_progress: { label: 'In progress', badge: 'in_progress' },
  due_soon: { label: 'Due soon', badge: 'due' },
  overdue: { label: 'Overdue', badge: 'overdue' },
  completed: { label: 'Completed', badge: 'completed' },
  cancelled: { label: 'Cancelled', badge: 'cancelled' }
};

export const COMPLIANCE: Record<string, { label: string; badge: string }> = {
  done: { label: 'Done', badge: 'done' },
  expiring: { label: 'Renew soon', badge: 'due' },
  due: { label: 'Due', badge: 'pending' },
  overdue: { label: 'Overdue', badge: 'overdue' },
  expired: { label: 'Expired', badge: 'overdue' },
  missing: { label: 'Not given', badge: 'draft' }
};

// A safe file name for storage: letters, numbers, dots and dashes
export const safeFileName = (name: string) =>
  name.normalize('NFKD').replace(/[^\w.\-]+/g, '_').replace(/_+/g, '_').slice(-80) || 'cv';

export const downloadText = (name: string, text: string, type = 'text/csv') => {
  const blob = new Blob([text], { type: `${type};charset=utf-8` });
  const url = URL.createObjectURL(blob);
  const link = document.createElement('a');
  link.href = url;
  link.download = name;
  document.body.appendChild(link);
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
};

const cell = (value: unknown) => {
  const text = value === null || value === undefined ? '' : String(value);
  return /[",\n]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text;
};
export const toCsv = (rows: unknown[][]) => rows.map((row) => row.map(cell).join(',')).join('\r\n') + '\r\n';
const fixed = (value: unknown) => Number(value || 0).toFixed(2);
const ymd = (date: Date) => date.toISOString().slice(0, 10);

// Saudi WPS payroll file, in the common SIF-style layout. Banks and Mudad differ slightly,
// so the screen says to check it against the bank's own template.
export const saudiWps = (files: any) => {
  const lines = files.lines.filter((line: any) => Number(line.net) > 0);
  const total = lines.reduce((sum: number, line: any) => sum + Number(line.net), 0);
  return toCsv([
    ['Establishment ID', 'Bank code', 'File date', 'Value date', 'Total amount', 'Records', 'Currency'],
    [files.company?.establishment_id || '', files.company?.bank_code || '', ymd(new Date()), files.run.pay_date, fixed(total), lines.length, files.currency],
    [],
    ['Employee ID', 'Employee name', 'Bank code', 'IBAN', 'Basic salary', 'Housing allowance', 'Other earnings', 'Deductions', 'Net salary', 'Remarks'],
    ...lines.map((line: any) => [line.national_id || '', line.name, line.bank_code || '', line.iban || '', fixed(line.basic), fixed(line.housing),
      fixed(Number(line.gross) - Number(line.basic) - Number(line.housing)), fixed(line.deductions), fixed(line.net),
      `Salary ${files.run.period_start.slice(0, 7)}`])
  ]);
};

// UAE WPS Salary Information File: one EDR row a person, then the SCR control row
export const uaeSif = (files: any) => {
  const now = new Date();
  const lines = files.lines.filter((line: any) => Number(line.net) > 0);
  const total = lines.reduce((sum: number, line: any) => sum + Number(line.net), 0);
  const month = `${files.run.period_start.slice(5, 7)}${files.run.period_start.slice(0, 4)}`;
  const days = Math.round((new Date(files.run.period_end).getTime() - new Date(files.run.period_start).getTime()) / 86400000) + 1;
  // The whole take-home goes in fixed income; split out bonuses by hand if your agent asks for it
  const rows: unknown[][] = lines.map((line: any) => ['EDR', line.national_id || '', line.bank_code || '', line.iban || '',
    files.run.period_start, files.run.period_end, days, fixed(line.net), fixed(0), Number(line.unpaid_days || 0)]);
  rows.push(['SCR', files.company?.establishment_id || '', files.company?.bank_code || '', ymd(now),
    `${String(now.getHours()).padStart(2, '0')}${String(now.getMinutes()).padStart(2, '0')}`, month, lines.length, fixed(total), files.currency,
    files.company?.employer_reference || '']);
  return toCsv(rows);
};

const cents = (value: number) => Math.round(value * 100) / 100;
const hhmm = (date: Date) => `${String(date.getHours()).padStart(2, '0')}${String(date.getMinutes()).padStart(2, '0')}`;
const yyyymmdd = (date: Date) => `${date.getFullYear()}${String(date.getMonth() + 1).padStart(2, '0')}${String(date.getDate()).padStart(2, '0')}`;

// Splits a pay line the way Gulf WPS files reconcile it:
// net = basic + extra income - deductions - social insurance (Qatar folds social insurance into deductions)
export const wpsSplit = (line: any) => {
  const basic = cents(Number(line.basic || 0));
  const unpaid = cents(Number(line.unpaid_amount || 0));
  const extra = cents(Math.max(Number(line.gross || 0) - basic + unpaid, 0));
  const social = cents(Number(line.employee_contributions || 0));
  const deductions = cents(Math.max(basic + extra - Number(line.net || 0) - social, 0));
  const loan = cents(Number(line.loan_deduction || 0));
  const tax = cents(Number(line.income_tax || 0));
  const parts: string[] = [];
  if (unpaid > 0) parts.push(`Unpaid leave ${unpaid.toFixed(2)}`);
  if (loan > 0) parts.push(`Loan repayment ${loan.toFixed(2)}`);
  if (tax > 0) parts.push(`Tax ${tax.toFixed(2)}`);
  if (social > 0) parts.push(`Social insurance ${social.toFixed(2)}`);
  const otherDeductions = cents(deductions - unpaid - loan - tax);
  if (otherDeductions > 0.004) parts.push(`Other deductions ${otherDeductions.toFixed(2)}`);
  return { basic, extra, social, deductions, unpaid, loan, note: parts.join('; ') };
};

// Calendar days in the pay period less unpaid days, as Oman and Qatar count working days
const wpsDays = (files: any, line: any) => {
  const days = Math.round((new Date(files.run.period_end).getTime() - new Date(files.run.period_start).getTime()) / 86400000) + 1;
  return Math.max(0, Math.round(days - Number(line.unpaid_days || 0)));
};

// Oman WPS salary file (Central Bank of Oman layout as published by Bank Dhofar): no header row,
// one row a person. Amounts have three decimals, ID type is C (civil ID) or P (passport).
export const omanWps = (files: any) => {
  const year = files.run.period_start.slice(0, 4);
  const month = String(Number(files.run.period_start.slice(5, 7)));
  return toCsv(files.lines.filter((line: any) => Number(line.net) > 0).map((line: any) => {
    const split = wpsSplit(line);
    const id = String(line.national_id || '').trim();
    const civil = /^\d+$/.test(id);
    return [year, month, civil ? 'C' : 'P', civil ? id.replace(/^0+/, '') : id, line.name, line.bank_code || '', line.iban || '', 'M',
      wpsDays(files, line), Number(line.net).toFixed(3), split.basic.toFixed(3), Number(line.overtime_hours || 0).toFixed(2),
      split.extra.toFixed(3), cents(split.deductions).toFixed(3), split.social.toFixed(3), `Salary ${files.run.period_start.slice(0, 7)}`];
  }));
};

// Qatar WPS SIF (MoLSA / QCB specification): header names, header values, record names, then one record a person
export const qatarSifName = (files: any, now = new Date()) =>
  `SIF_${String(files.company?.establishment_id || '00000000').replace(/\D/g, '')}_${files.company?.bank_code || 'BANK'}_${yyyymmdd(now)}_${hhmm(now)}.csv`;

export const qatarSif = (files: any, now = new Date()) => {
  const lines = files.lines.filter((line: any) => Number(line.net) > 0);
  const total = lines.reduce((sum: number, line: any) => sum + Number(line.net), 0);
  const eid = String(files.company?.establishment_id || '').replace(/\D/g, '');
  return toCsv([
    ['Employer EID', 'File Creation Date', 'File Creation Time', 'Payer EID', 'Payer QID', 'Payer Bank Short Name', 'Payer IBAN',
      'Salary Year and Month', 'Total Salaries', 'Total Records', 'SIF Version'],
    [eid, yyyymmdd(now), hhmm(now), eid, '', files.company?.bank_code || '', files.company?.iban || '',
      files.run.period_start.slice(0, 7).replace('-', ''), fixed(total), lines.length, '1'],
    ['Record Sequence', 'Employee QID', 'Employee Visa ID', 'Employee Name', 'Employee Bank Short Name', 'Employee Account', 'Salary Frequency',
      'Number of Working days', 'Net Salary', 'Basic Salary', 'Extra hours', 'Extra income', 'Deductions', 'Payment Type', 'Notes / Comments',
      'Housing Allowance', 'Food Allowance', 'Transportation Allowance', 'Over Time Allowance', 'Deduction Reason Code', 'Extra Field 1', 'Extra Field 2'],
    ...lines.map((line: any, i: number) => {
      const split = wpsSplit(line);
      const deductions = cents(split.deductions + split.social);
      const id = String(line.national_id || '').trim();
      const qid = /^\d{11}$/.test(id);
      // 01 working hours (unpaid leave), 04 advances (loans), 99 anything else, which needs a note
      const reason = deductions === 0 ? '' : deductions === split.unpaid ? '01' : deductions === split.loan ? '04' : '99';
      return [String(i + 1).padStart(6, '0'), qid ? id : '', qid ? '' : id, line.name, line.bank_code || '', line.iban || '', 'M',
        wpsDays(files, line), fixed(line.net), fixed(split.basic), fixed(line.overtime_hours), fixed(split.extra), fixed(deductions),
        'Normal Payment', deductions > 0 ? split.note : '', fixed(line.housing), fixed(0), fixed(line.transport), fixed(line.overtime_amount), reason, '', ''];
    })
  ]);
};

// Bahrain: LMRA's WPS template is downloaded from its EMS portal and changes; this worksheet has every
// field it asks for (CPR, IBAN under your CR, salary, deductions with reasons) to paste into that template.
export const bahrainWps = (files: any) => toCsv([
  ['CPR', 'Employee name', 'Bank', 'IBAN', 'Salary month', 'Basic salary', 'Allowances and extra pay', 'Salary before deductions',
    'Social insurance (employee)', 'Other deductions', 'Deduction reasons', 'Net salary', 'Working days'],
  ...files.lines.filter((line: any) => Number(line.net) > 0).map((line: any) => {
    const split = wpsSplit(line);
    return [line.national_id || '', line.name, line.bank_name || line.bank_code || '', line.iban || '', files.run.period_start.slice(0, 7),
      split.basic.toFixed(3), split.extra.toFixed(3), cents(split.basic + split.extra).toFixed(3), split.social.toFixed(3),
      split.deductions.toFixed(3), split.note, Number(line.net).toFixed(3), wpsDays(files, line)];
  })
]);

// Kuwait: salaries must go by local bank transfer, checked by PAM through Ashal. Each Kuwaiti bank has its own
// upload template, so this worksheet carries every field they ask for (Civil ID, IBAN, salary split, PIFSS share).
export const kuwaitWps = (files: any) => toCsv([
  ['Civil ID', 'Employee name', 'Bank', 'IBAN', 'Salary month', 'Basic salary', 'Allowances and extra pay', 'Salary before deductions',
    'PIFSS (employee share)', 'Other deductions', 'Deduction reasons', 'Net salary', 'Working days'],
  ...files.lines.filter((line: any) => Number(line.net) > 0).map((line: any) => {
    const split = wpsSplit(line);
    return [line.national_id || '', line.name, line.bank_name || line.bank_code || '', line.iban || '', files.run.period_start.slice(0, 7),
      split.basic.toFixed(3), split.extra.toFixed(3), cents(split.basic + split.extra).toFixed(3), split.social.toFixed(3),
      split.deductions.toFixed(3), split.note, Number(line.net).toFixed(3), wpsDays(files, line)];
  })
]);

export const bankCsv = (files: any) => toCsv([
  ['Employee number', 'Name', 'Bank', 'Bank code', 'IBAN or account', 'Amount', 'Currency', 'Reference'],
  ...files.lines.filter((line: any) => Number(line.net) > 0).map((line: any) => [line.employee_number, line.name, line.bank_name || '',
    line.bank_code || '', line.iban || '', fixed(line.net), files.currency, `Salary ${files.run.period_start.slice(0, 7)}`])
]);

// Turns a YouTube or Vimeo link into an embeddable one; other links open in a new tab
export const embedUrl = (url: string) => {
  try {
    const link = new URL(url);
    const host = link.hostname.replace(/^www\./, '');
    if (host === 'youtube.com' || host === 'm.youtube.com') {
      const id = link.searchParams.get('v');
      if (id) return `https://www.youtube-nocookie.com/embed/${encodeURIComponent(id)}`;
    }
    if (host === 'youtu.be') return `https://www.youtube-nocookie.com/embed/${encodeURIComponent(link.pathname.slice(1))}`;
    if (host === 'vimeo.com' && /^\/\d+/.test(link.pathname)) return `https://player.vimeo.com/video/${link.pathname.split('/')[1]}`;
  } catch {
    return null;
  }
  return null;
};

export const daysSince = (iso: string) => Math.max(0, Math.floor((Date.now() - new Date(iso).getTime()) / 86400000));
export const whenText = (iso: string) =>
  new Date(iso).toLocaleString(undefined, { weekday: 'short', day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });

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

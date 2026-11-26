// HMRC RTI Full Payment Submission XML, 2026-27 (RTI RIM 2027 v1.0, FullPaymentSubmission-2027-v1-0.xsd).
// Builds the IRenvelope (IRheader + FullPaymentSubmission) from an approved monthly run (hr.filing_sheet, migration
// 1153). Checked against HMRC's own schema. A filing service or HMRC-recognised software adds the GovTalk envelope
// (class HMRC-PAYE-RTI-FPS), the IRmark and the Government Gateway sign-in when it submits.
export const FPS_NAMESPACE = 'http://www.govtalk.gov.uk/taxation/PAYE/RTI/FullPaymentSubmission/26-27/1';

type Row = Record<string, any>;
export type FpsProblem = { who: string; problem: string };

const esc = (v: any) => String(v ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&apos;');
const money = (v: any) => (Math.round(Number(v || 0) * 100) / 100).toFixed(2);
const whole = (v: any) => Math.floor(Number(v || 0)).toFixed(2);
const el = (name: string, value: any) => `<${name}>${esc(value)}</${name}>`;
const NINO = /^([ACEHJLMOPRSWXY][A-CEGHJ-NPR-TW-Z]|B[A-CEHJ-NPR-TW-Z]|G[ACEGHJ-NPR-TW-Z]|[KT][A-CEGHJ-MPR-TW-Z]|N[A-CEGHJL-NPR-SW-Z]|Z[A-CEGHJ-NPR-TW-Y])[0-9]{6}[A-D ]$/;
const CODE = /^(S|C)?(([1-9][0-9]{0,5}[LMNPTY])|BR|0T|NT|D[0-8]|K[1-9][0-9]{0,5})(W1|M1|X)?$/;
const cleanName = (v: string, fore: boolean) => (v || '').replace(fore ? /[^A-Za-z'\-]/g : /[^A-Za-z0-9 ,.()/&\-']/g, '').slice(0, 35);

// "123/AB45678" -> office 123, reference AB45678
export const splitPayeRef = (ref: string) => {
  const m = String(ref || '').replace(/\s/g, '').match(/^([0-9]{3})\/?([A-Za-z0-9]{1,10})$/);
  return m ? { office: m[1], ref: m[2].toUpperCase() } : null;
};

export function buildFps(d: any): { xml: string; problems: FpsProblem[]; people: number } {
  const problems: FpsProblem[] = [];
  const rows: Row[] = (d.rows || []).filter((r: Row) => r.country === 'GB' && r.gb);
  const paye = splitPayeRef(d.employer?.reference);
  if (!paye) problems.push({ who: 'Company', problem: 'Employer PAYE reference must look like 123/AB45678 (Payroll rules, Company).' });
  const ao = String(d.employer?.accounts_office_ref || '');
  if (!/^[0-9]{3}P[A-Z][0-9]{7}[0-9X]$/.test(ao)) problems.push({ who: 'Company', problem: 'Add the Accounts Office reference, 13 characters like 123PA00012345 (Payroll rules, Company).' });
  const payDate = d.run.pay_date;
  const taxYear = rows[0]?.gb?.related_tax_year || '';
  const yearEnd = `20${taxYear.slice(3, 5)}-04-05`;
  if (taxYear !== '26-27') problems.push({ who: 'Run', problem: `This file follows the 2026-27 schema; the run is in tax year ${taxYear || 'unknown'}.` });

  const employees = rows.map((r) => {
    const g = r.gb;
    const who = `${r.first_name} ${r.last_name} (No. ${r.employee_number})`;
    const nino = String(r.national_id || '').replace(/\s/g, '').toUpperCase();
    if (nino && !NINO.test(nino)) problems.push({ who, problem: `National Insurance number ${nino} doesn't look right.` });
    if (!g.gender) problems.push({ who, problem: 'Gender (M or F, as HMRC records it) is missing in the payroll details.' });
    if (!g.hours_band) problems.push({ who, problem: 'Hours worked band (A to E) is missing in the payroll details.' });
    // HMRC business rules (FullPaymentSubmission-2027-v1-0.sch)
    if (!g.birth_date) problems.push({ who, problem: 'Date of birth is missing: HMRC needs it for everyone paid as an individual.' });
    else if (g.birth_date > new Date().toISOString().slice(0, 10)) problems.push({ who, problem: 'Date of birth is in the future.' });
    const lines = String(g.address || '').split(/\r?\n|,/).map((l) => l.replace(/[^A-Za-z0-9 .,\-()/=!"%&*;<>'+:?]/g, '').trim().slice(0, 35)).filter((l) => /^[A-Za-z0-9]/.test(l)).slice(0, 4);
    const postcode = String(g.postcode || '').toUpperCase().replace(/[^A-Z0-9 ]/g, '').trim().slice(0, 10);
    const validNino = !!nino && NINO.test(nino);
    if ((!validNino || r.starter) && lines.length < 2)
      problems.push({ who, problem: `${r.starter ? 'A new starter' : 'With no National Insurance number, the person'} needs at least two address lines in the payroll details.` });
    if (r.starter && !['A', 'B', 'C'].includes(g.start_dec || ''))
      problems.push({ who, problem: 'A new starter needs the starter declaration (A, B or C from their starter checklist) in the payroll details.' });
    const letter = String(g.ni_letter || 'A').toUpperCase();
    if (['B', 'E', 'I', 'T'].includes(letter) && g.gender === 'M') problems.push({ who, problem: `NI category letter ${letter} is for women only.` });
    if (['B', 'E', 'I', 'T'].includes(letter) && g.birth_date && g.birth_date > '1961-04-05') problems.push({ who, problem: `NI category letter ${letter} is only for people born on or before 5 April 1961.` });
    if (['F', 'I', 'L', 'S', 'N', 'E', 'D'].includes(letter)) problems.push({ who, problem: `NI category letter ${letter} (freeport, investment zone or veteran) also needs the workplace postcode, which this file does not send yet.` });
    if (r.starter && r.start_date && r.start_date > new Date(Date.now() + 30 * 864e5).toISOString().slice(0, 10)) problems.push({ who, problem: 'Start date is more than 30 days ahead.' });
    if (r.leaver && r.end_date && r.end_date > new Date(Date.now() + 30 * 864e5).toISOString().slice(0, 10)) problems.push({ who, problem: 'Leaving date is more than 30 days ahead.' });
    const code = String(r.tax_code || '1257L').toUpperCase();
    const cm = code.match(CODE);
    if (!cm) problems.push({ who, problem: `Tax code ${code} is not one HMRC accepts.` });
    const regime = cm?.[1] ? ` TaxRegime="${cm[1]}"` : '';
    const nonCum = cm?.[4] ? ' BasisNonCumulative="yes"' : '';
    const bare = cm ? cm[2] : '1257L';
    return [
      '<Employee>',
      '<EmployeeDetails>',
      validNino ? el('NINO', nino) : '',
      '<Name>', el('Fore', cleanName(r.first_name, true) || 'X'), el('Sur', cleanName(r.last_name, false) || 'X'), '</Name>',
      lines.length ? `<Address>${lines.map((l) => el('Line', l)).join('')}${postcode ? el('UKPostcode', postcode) : ''}</Address>` : '',
      g.birth_date ? el('BirthDate', g.birth_date) : '',
      el('Gender', g.gender === 'F' ? 'F' : 'M'),
      '</EmployeeDetails>',
      '<Employment>',
      r.starter ? `<Starter>${el('StartDate', r.start_date)}${['A', 'B', 'C'].includes(g.start_dec || '') ? el('StartDec', g.start_dec) : ''}</Starter>` : '',
      el('PayId', String(r.employee_number)),
      r.leaver && r.end_date ? el('LeavingDate', r.end_date) : '',
      '<FiguresToDate>', el('TaxablePay', money(Math.max(Number(g.taxable_pay_td), 0))), el('TotalTax', money(g.total_tax_td)), '</FiguresToDate>',
      '<Payment>',
      el('PayFreq', 'M1'), el('PmtDate', payDate), el('MonthNo', g.tax_month), el('PeriodsCovered', 1),
      el('HoursWorked', g.hours_band || 'C'),
      `<TaxCode${nonCum}${regime}>${esc(bare)}</TaxCode>`,
      el('TaxablePay', money(r.gross)),
      el('PayAfterStatDedns', money(Number(r.gross) - Number(r.income_tax) - Number(g.ni_employee))),
      el('TaxDeductedOrRefunded', money(r.income_tax)),
      '</Payment>',
      '<NIlettersAndValues>',
      el('NIletter', letter),
      el('GrossEarningsForNICsInPd', money(r.gross)), el('GrossEarningsForNICsYTD', money(g.ni_gross_td)),
      el('AtLELYTD', whole(g.at_lel_td)), el('LELtoPTYTD', whole(g.lel_to_pt_td)), el('PTtoUELYTD', whole(g.pt_to_uel_td)),
      el('TotalEmpNICInPd', money(Number(g.ni_employee) + Number(g.ni_employer))), el('TotalEmpNICYTD', money(Number(g.ni_employee_td) + Number(g.ni_employer_td))),
      el('EmpeeContribnsInPd', money(g.ni_employee)), el('EmpeeContribnsYTD', money(g.ni_employee_td)),
      '</NIlettersAndValues>',
      '</Employment>',
      '</Employee>'
    ].filter(Boolean).join('');
  });
  if (!rows.length) problems.push({ who: 'Run', problem: 'No one in this run is on UK payroll rules.' });

  const xml = [
    '<?xml version="1.0" encoding="UTF-8"?>',
    `<IRenvelope xmlns="${FPS_NAMESPACE}">`,
    '<IRheader>',
    '<Keys>', `<Key Type="TaxOfficeNumber">${esc(paye?.office || '')}</Key>`, `<Key Type="TaxOfficeReference">${esc(paye?.ref || '')}</Key>`, '</Keys>',
    el('PeriodEnd', yearEnd),
    el('DefaultCurrency', 'GBP'),
    '<Manifest><Contains><Reference>', el('Namespace', FPS_NAMESPACE), el('SchemaVersion', '2027-v1.0'), el('TopElementName', 'FullPaymentSubmission'),
    '</Reference></Contains></Manifest>',
    el('Sender', 'Employer'),
    '</IRheader>',
    '<FullPaymentSubmission>',
    '<EmpRefs>', el('OfficeNo', paye?.office || ''), el('PayeRef', paye?.ref || ''), el('AORef', ao), '</EmpRefs>',
    el('RelatedTaxYear', taxYear),
    ...employees,
    '</FullPaymentSubmission>',
    '</IRenvelope>'
  ].join('\n');
  return { xml, problems, people: rows.length };
}

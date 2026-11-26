import Link from 'next/link';
import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { nachaAch, pain001, payFileIssues } from '@/lib/payfiles';
import { bahrainWps, kuwaitWps, bankCsv, cash, countryLabel, downloadText, filingFor, omanWps, qatarSif, qatarSifName, saudiWps, uaeSif } from '@/lib/people';
import s from '@/styles/people.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

const KIND_WORDS: Record<string, string> = { tax: 'Tax withheld', employee: 'Employee contributions', employer: 'Employer contributions' };

const WPS_ORDER = ['SA', 'AE', 'QA', 'OM', 'BH', 'KW'];
const WPS_FILES: Record<string, string> = {
  SA: 'Saudi Arabia (WPS)', AE: 'UAE (WPS SIF)', QA: 'Qatar (WPS SIF)', OM: 'Oman (WPS)', BH: 'Bahrain (LMRA worksheet)', KW: 'Kuwait (bank salary worksheet)'
};
const BANK_FILES: Record<string, string> = {
  sepa: 'SEPA credit transfer (euro, XML)', nacha: 'US ACH direct deposit (NACHA)', iso: 'ISO 20022 bank file (any country, XML)', csv: 'Simple bank CSV'
};
const WPS_NOTES: Record<string, string> = {
  sepa: 'SEPA credit transfer in ISO 20022 pain.001.001.09, the format every bank in the 36 SEPA countries accepts for euro payments. Needs an IBAN for the company and each person; names are written in SEPA\'s Latin characters.',
  nacha: 'NACHA ACH file with one PPD batch of direct deposit credits, accepted by every US bank. The bank code is the 9-digit routing number, the account is the account number, and the employer reference is your ACH company ID. Accounts are sent as checking.',
  iso: 'ISO 20022 pain.001.001.09 credit transfer, the standard most banks worldwide accept for bulk payments. Uses IBAN where there is one, otherwise the account number with the bank code (BIC, or a local code such as IFSC, sort code, routing number or BSB).',
  csv: 'One row a person with bank, account and amount, for banks that take a spreadsheet upload.',
  SA: 'The Saudi file follows the common SIF-style layout used for Mudad and bank WPS uploads.',
  AE: 'The UAE file follows the MOHRE SIF layout (EDR rows and an SCR control row).',
  QA: 'The Qatar file follows the MoLSA and Qatar Central Bank SIF specification, named SIF_EID_BANK_DATE_TIME.csv. Deductions get a reason code: 01 unpaid leave, 04 loan repayment, 99 other with a note.',
  OM: 'The Oman file follows the Central Bank of Oman salary file layout (no header row, amounts to three decimals). Some banks, such as Bank Muscat, convert it with their own tool.',
  BH: 'Bahrain\'s LMRA publishes its WPS template inside the EMS portal. This worksheet has every field it asks for: CPR, IBAN, salary and deductions with reasons. Paste the columns into the LMRA template.',
  KW: 'Kuwait has no single WPS file: salaries go by local bank transfer and PAM checks them through Ashal. This worksheet has what every Kuwaiti bank\'s salary template asks for: Civil ID, IBAN, salary split, PIFSS share and deductions with reasons, to three decimals.'
};

// Bank payment files, government filing totals and end of service for one pay run
export default function PayRunFiles({ run }: { run: any }) {
  const [files, setFiles] = useState<any>(null);
  const [error, setError] = useState('');
  const [picked, setPicked] = useState('');

  useEffect(() => {
    rpc('hr', 'pay_run_files', { p_run: run.id }).then(setFiles).catch((err) => setError(err.message));
  }, [run.id, run.status, run.gross]);

  if (error) return <p className="error">{error}</p>;
  if (!files) return null;

  const posted = ['approved', 'paid'].includes(run.status);
  const missingBank = files.lines.filter((line: any) => Number(line.net) > 0 && !line.iban);
  const missingId = files.lines.filter((line: any) => Number(line.net) > 0 && !line.national_id);
  const month = run.period_start.slice(0, 7);
  const countries: string[] = Array.from(new Set(files.filing.map((row: any) => row.country)));
  const flat = files.flat;

  const lineCountries = new Set(files.lines.map((line: any) => line.country).filter(Boolean));
  const home = files.home_country || '';
  // Best first choice: a Gulf WPS file where people are paid there, SEPA for euro books, ACH in the US, ISO 20022 elsewhere
  const suggested = WPS_ORDER.find((code) => lineCountries.has(code)) || (WPS_ORDER.includes(home) ? home : '')
    || (files.currency === 'EUR' ? 'sepa' : home === 'US' || (files.currency === 'USD' && lineCountries.has('US')) ? 'nacha' : 'iso');
  const wps = picked || suggested;
  const setWps = setPicked;
  const isWps = WPS_ORDER.includes(wps);
  const company = files.company || {};
  const missingCompany = ['OM', 'QA'].includes(wps) && (!company.establishment_id || !company.bank_code || !company.iban);
  const issues = ['sepa', 'iso', 'nacha'].includes(wps) ? payFileIssues(files, wps as 'sepa' | 'iso' | 'nacha') : [];
  const sepaBlocked = wps === 'sepa' && files.currency !== 'EUR';

  const download = async (kind: string) => {
    if (!posted && !(await confirmDialog('This pay run is still a draft, so the amounts may change. Download anyway?'))) return;
    if (kind === 'SA') downloadText(`wps-saudi-${month}.csv`, saudiWps(files));
    if (kind === 'AE') downloadText(`wps-uae-${month}.sif`, uaeSif(files), 'text/plain');
    if (kind === 'OM') downloadText(`wps-oman-${String(company.establishment_id || '').replace(/\W/g, '')}-${month}.csv`, omanWps(files));
    if (kind === 'QA') downloadText(qatarSifName(files), qatarSif(files));
    if (kind === 'BH') downloadText(`wps-bahrain-worksheet-${month}.csv`, bahrainWps(files));
    if (kind === 'KW') downloadText(`salaries-kuwait-worksheet-${month}.csv`, kuwaitWps(files));
    if (kind === 'csv') downloadText(`bank-payments-${month}.csv`, bankCsv(files));
    if (kind === 'sepa') downloadText(`sepa-salaries-${month}.xml`, pain001(files, true), 'application/xml');
    if (kind === 'iso') downloadText(`salaries-pain001-${month}.xml`, pain001(files, false), 'application/xml');
    if (kind === 'nacha') downloadText(`ach-payroll-${month}.txt`, nachaAch(files), 'text/plain');
    toast.info('File downloaded', { detail: kind === 'BH' ? 'Paste these columns into the WPS template from the LMRA portal.' : kind === 'KW' ? 'Paste these columns into your bank\'s salary transfer template.' : 'Check it against your bank\'s template before you upload it.' });
  };

  return (
    <div className="card stack">
      <div className="page-head" style={{ margin: 0 }}>
        <div>
          <h2 style={{ margin: 0 }}>Pay people and file</h2>
          <p className="muted" style={{ margin: 0 }}>Payment files for your bank, and the totals to file on government portals.</p>
        </div>
        <div className="row-actions">
          <label className="sr-only" htmlFor="wps-country">Salary payment file</label>
          <select id="wps-country" value={wps} onChange={(e) => setWps(e.target.value)} style={{ width: 'auto' }}>
            <optgroup label="Gulf wage protection (WPS)">
              {WPS_ORDER.map((code) => <option key={code} value={code}>{WPS_FILES[code]}</option>)}
            </optgroup>
            <optgroup label="Bank transfer files">
              {Object.entries(BANK_FILES).map(([code, label]) => <option key={code} value={code}>{label}</option>)}
            </optgroup>
          </select>
          <button className="small always" disabled={sepaBlocked} onClick={() => download(wps)}>Download file</button>
        </div>
      </div>
      {sepaBlocked && (
        <p className="notice" style={{ margin: 0 }}>SEPA pays in euro only and your books are in {files.currency}. Use the ISO 20022 bank file instead.</p>
      )}
      {issues.length > 0 && !sepaBlocked && (
        <p className="notice" style={{ margin: 0 }}>
          Before your bank will take this file: {issues.slice(0, 6).map((issue) => `${issue.name} ${issue.problem}`).join('; ')}
          {issues.length > 6 ? `; and ${issues.length - 6} more` : ''}. Add them in <Link href="/dashboard/hr/payroll-rules">Payroll rules</Link>
          {' '}(people under People, the company under Company and bank).
        </p>
      )}
      {missingCompany && (
        <p className="notice" style={{ margin: 0 }}>
          The {wps === 'QA' ? 'Qatar SIF' : 'Oman file'} needs your {wps === 'QA' ? 'establishment ID (EID)' : 'commercial registration number'}, bank code and IBAN.
          Add them in <Link href="/dashboard/hr/payroll-rules">Payroll rules</Link>, under Company and bank.
        </p>
      )}
      {(isWps || wps === 'csv') && (missingBank.length > 0 || (isWps && missingId.length > 0)) && (
        <p className="notice" style={{ margin: 0 }}>
          {missingBank.length > 0 && <>No IBAN or account yet for {missingBank.map((line: any) => line.name).join(', ')}. </>}
          {isWps && missingId.length > 0 && <>No ID number for {missingId.map((line: any) => line.name).join(', ')}. </>}
          Add them in <Link href="/dashboard/hr/payroll-rules">Payroll rules</Link>, under People.
        </p>
      )}
      <p className="muted small" style={{ margin: 0 }}>
        {WPS_NOTES[wps]} Banks and WPS agents differ a little, so check the columns against your bank&apos;s template.
        Establishment ID and bank codes come from Payroll rules, under Company and bank; ID numbers and IBANs from each person&apos;s payroll details.
      </p>

      <div className={s.grid}>
        {countries.map((country) => {
          const rows = files.filing.filter((row: any) => row.country === country);
          const total = rows.reduce((sum: number, row: any) => sum + Number(row.amount), 0);
          const filing = filingFor(country);
          return (
            <div key={country} className="card" style={{ boxShadow: 'none' }}>
              <div className={s.packName}>{countryLabel(country)}</div>
              <div className={s.breakdown} style={{ marginTop: 8 }}>
                {rows.map((row: any) => (
                  <div key={`${row.kind}-${row.code}`}><span>{row.label}<span className={s.muted}> {KIND_WORDS[row.kind]}, {row.people}</span></span><span>{cash(row.amount)}</span></div>
                ))}
                <div className={s.total}><span>Total to pay over</span><span>{cash(total)}</span></div>
              </div>
              <p className="muted small">{filing.line} File through {filing.url ? <a href={filing.url} target="_blank" rel="noreferrer">{filing.where}</a> : filing.where}.</p>
            </div>
          );
        })}
        {Number(flat?.people) > 0 && (Number(flat.income_tax) + Number(flat.employee) + Number(flat.employer) > 0) && (
          <div className="card" style={{ boxShadow: 'none' }}>
            <div className={s.packName}>Flat HR rates</div>
            <div className={s.breakdown} style={{ marginTop: 8 }}>
              <div><span>Income tax</span><span>{cash(flat.income_tax)}</span></div>
              <div><span>Employee contributions</span><span>{cash(flat.employee)}</span></div>
              <div><span>Employer contributions</span><span>{cash(flat.employer)}</span></div>
            </div>
            <p className="muted small">{flat.people} {Number(flat.people) === 1 ? 'person is' : 'people are'} not on a rule pack. File through your tax office.</p>
          </div>
        )}
        {Number(files.gratuity?.people) > 0 && (
          <div className="card" style={{ boxShadow: 'none' }}>
            <div className={s.packName}>End of service</div>
            <div className={s.breakdown} style={{ marginTop: 8 }}>
              <div><span>Booked with this run</span><span>{cash(files.gratuity.accrual)}</span></div>
              <div><span>Owed if everyone left today</span><span>{cash(files.gratuity.owed_to_date)}</span></div>
            </div>
            <p className="muted small">Saved as a provision in Accounting. Nothing is paid until someone leaves.</p>
          </div>
        )}
      </div>
      <p className="muted small" style={{ margin: 0 }}>Payroll tax filing is not done from Get-ly. Use these totals on the government portal, then record the payment under Tax and contributions owed.</p>
    </div>
  );
}

import { useState } from 'react';
import { toast } from '@/components/Toast';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import { buildFps } from '@/lib/fps';

// Filing data for an approved pay run (migration 1148): sheets to key into the tax office's tool or to check against
// its own template. Not upload files: HMRC Basic PAYE Tools has no import, and the CP39 and IIT templates change.
type Row = Record<string, any>;
const sum = (items: any[], test: (i: any) => boolean) => items.filter(test).reduce((s, i) => s + Number(i.amount || 0), 0);
const has = (i: any, ...words: string[]) => words.some((w) => `${i.code} ${i.label}`.toLowerCase().includes(w));
const sen = (v: any) => Math.round(Number(v || 0) * 100);

const SHEETS: Record<string, { name: string; note: string; build: (rows: Row[], d: any) => (string | number | null)[][] }> = {
  GB: {
    name: 'UK FPS keying sheet',
    note: 'The Full Payment Submission items for each person, to key into HMRC Basic PAYE Tools or your filing service.',
    build: (rows, d) => [
      ['Employer PAYE reference', d.employer.reference || '', 'Payment date', d.run.pay_date, 'Tax year from', rows[0]?.year_start || ''],
      ['Payroll ID', 'Surname', 'Forename', 'NINO', 'Tax code', 'Starter', 'Leaving date', 'Taxable pay this period', 'Tax deducted this period',
        'Employee NICs this period', 'Employer NICs this period', 'Taxable pay to date', 'Total tax to date', 'Pay after statutory deductions'],
      ...rows.map((r) => [r.employee_number, r.last_name, r.first_name, r.national_id || '', r.tax_code || '', r.starter ? 'Yes' : '', r.leaver ? r.end_date : '',
        r.gross, r.income_tax, sum(r.items, (i) => i.kind === 'employee' && has(i, 'ni_', 'national insurance')),
        sum(r.items, (i) => i.kind === 'employer' && has(i, 'ni_', 'national insurance')), r.ytd_gross, r.ytd_tax, r.net])
    ]
  },
  MY: {
    name: 'Malaysia CP39 data sheet',
    note: 'Each person\'s MTD (PCB) for the month, amounts also in sen, to key into e-PCB Plus or check against LHDN\'s CP39 file format.',
    build: (rows, d) => [
      ['Employer number (E)', d.employer.reference || d.employer.establishment_id || '', 'Month', d.run.period_end.slice(5, 7), 'Year', d.run.period_end.slice(0, 4),
        'Total MTD (sen)', rows.reduce((s, r) => s + sen(r.income_tax), 0), 'Records', rows.length],
      ['Staff number', 'Name', 'Tax number / IC number', 'MTD (RM)', 'MTD (sen)', 'CP38 (sen)', 'Gross pay (RM)', 'EPF employee (RM)'],
      ...rows.map((r) => [r.employee_number, `${r.first_name} ${r.last_name}`.toUpperCase(), r.national_id || '', r.income_tax, sen(r.income_tax), 0, r.gross,
        sum(r.items, (i) => i.kind === 'employee' && has(i, 'epf', 'kwsp'))])
    ]
  },
  CN: {
    name: 'China IIT 正常工资薪金所得 sheet',
    note: 'Columns of the withholding client\'s 正常工资薪金所得 import. Check the order against the template in your 扣缴客户端 before importing.',
    build: (rows) => [
      ['工号', '*姓名', '*证件类型', '*证件号码', '本期收入', '本期免税收入', '基本养老保险费', '基本医疗保险费', '失业保险费', '住房公积金', '备注'],
      ...rows.map((r) => [r.employee_number, `${r.last_name}${r.first_name}`, '居民身份证', r.national_id || '', r.gross, 0,
        sum(r.items, (i) => i.kind === 'employee' && has(i, 'pension', '养老')),
        sum(r.items, (i) => i.kind === 'employee' && has(i, 'medical', 'health', '医疗')),
        sum(r.items, (i) => i.kind === 'employee' && has(i, 'unemployment', '失业')),
        sum(r.items, (i) => i.kind === 'employee' && has(i, 'housing', '公积金')), ''])
    ]
  }
};

const general = (rows: Row[], d: any) => [
  ['Employer', d.employer.name, 'Reference', d.employer.reference || '', 'Period', `${d.run.period_start} to ${d.run.period_end}`, 'Pay date', d.run.pay_date],
  ['Employee number', 'Surname', 'First name', 'Tax or national ID', 'Country', 'Gross pay', 'Income tax', 'Employee contributions', 'Employer contributions',
    'Net pay', 'Gross pay this tax year', 'Income tax this tax year'],
  ...rows.map((r) => [r.employee_number, r.last_name, r.first_name, r.national_id || '', r.country || '', r.gross, r.income_tax, r.employee_contributions,
    r.employer_contributions, r.net, r.ytd_gross, r.ytd_tax])
];

export default function FilingSheets({ run }: { run: any }) {
  const [busy, setBusy] = useState(false);
  const [fpsProblems, setFpsProblems] = useState<{ who: string; problem: string }[] | null>(null);
  if (run.status !== 'approved' && run.status !== 'paid') return null;
  const download = async (country: string | null) => {
    setBusy(true);
    try {
      const d = await rpc<any>('hr', 'filing_sheet', { p_run: run.id });
      const rows: Row[] = (d.rows || []).filter((r: Row) => !country || r.country === country);
      if (!rows.length) { toast.error('No one in this run is on those rules'); return; }
      const sheet = country ? SHEETS[country] : null;
      const missing = rows.filter((r) => !r.national_id).length;
      downloadCsv(`${country ? sheet!.name.toLowerCase().replace(/[^a-z0-9]+/g, '-') : 'filing-figures'}-${d.run.period_end.slice(0, 7)}.csv`, sheet ? sheet.build(rows, d) : general(rows, d));
      if (missing) toast.success('Sheet downloaded', { detail: `${missing} ${missing === 1 ? 'person has' : 'people have'} no tax or national ID yet: add it on Payroll rules before filing.` });
    } catch (err: any) {
      toast.error(err.message);
    } finally { setBusy(false); }
  };
  const downloadFps = async () => {
    setBusy(true);
    try {
      const d = await rpc<any>('hr', 'filing_sheet', { p_run: run.id });
      const out = buildFps(d);
      setFpsProblems(out.problems);
      if (!out.people) return;
      const url = URL.createObjectURL(new Blob([out.xml], { type: 'application/xml' }));
      const link = document.createElement('a');
      link.href = url; link.download = `fps-${d.run.pay_date}.xml`;
      document.body.appendChild(link); link.click(); link.remove();
      setTimeout(() => URL.revokeObjectURL(url), 1000);
      if (out.problems.length) toast.error('FPS file downloaded with problems to fix first', { detail: `${out.problems.length} to put right before filing; see the list.` });
      else toast.success('FPS file downloaded', { detail: `${out.people} ${out.people === 1 ? 'person' : 'people'}. Give it to your filing service to submit.` });
    } catch (err: any) {
      toast.error(err.message);
    } finally { setBusy(false); }
  };
  const countries: string[] = [...new Set<string>((run.lines || []).map((l: any) => l.country).filter((c: any) => c && SHEETS[c]))];
  return (
    <section className="card stack" aria-labelledby="filing-head">
      <h2 id="filing-head" style={{ margin: 0, fontSize: 'var(--text-md)' }}>Filing figures</h2>
      <p className="muted small" style={{ margin: 0 }}>What the tax office asks for this month, with year-to-date pay and tax. Key it into the office's tool or your filing service, or check it against their template.</p>
      <div className="row-actions" style={{ justifyContent: 'flex-start' }}>
        {(countries.length ? countries : Object.keys(SHEETS)).map((c) => (
          <button key={c} disabled={busy} onClick={() => download(c)} title={SHEETS[c].note}>{SHEETS[c].name}</button>
        ))}
        <button disabled={busy} onClick={() => download(null)}>All countries (general sheet)</button>
        {(countries.length === 0 || countries.includes('GB')) && (
          <button disabled={busy} onClick={downloadFps} title="HMRC Full Payment Submission XML, 2026-27 schema">UK FPS file (XML)</button>
        )}
      </div>
      {fpsProblems && (fpsProblems.length ? (
        <div className="notice" role="alert">
          <b>Put these right before filing the FPS:</b>
          <ul style={{ margin: '6px 0 0', paddingLeft: 18 }}>{fpsProblems.map((p, i) => <li key={i}>{p.who}: {p.problem}</li>)}</ul>
        </div>
      ) : (
        <p className="muted small" style={{ margin: 0 }}>The FPS file follows HMRC's 2026-27 schema. Your filing service or HMRC-recognised software adds the GovTalk envelope and IRmark and submits it with your Government Gateway sign-in.</p>
      ))}
    </section>
  );
}

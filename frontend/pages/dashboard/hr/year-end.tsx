import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { DocumentFooter, DocumentPrintStyle, DocumentSeller, useDocumentBranding } from '@/components/BrandedDocument';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money, queryId } from '@/lib/api';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import styles from '@/styles/hr.module.css';

// Year-end pay and tax statements (migration 1142): P60, W-2, EA, Form 16 and a general certificate elsewhere
export default function YearEndPage() {
  return <AppShell><YearEnd /></AppShell>;
}

const nameOf = (e: any) => [e?.first_name, e?.last_name].filter(Boolean).join(' ');
const yearLabel = (start: string, end: string) => start.slice(0, 4) === end.slice(0, 4) ? end.slice(0, 4) : `${start.slice(0, 4)}/${end.slice(2, 4)}`;

function YearEnd() {
  const router = useRouter();
  const employee = queryId(router.query.employee);
  const year = typeof router.query.year === 'string' ? router.query.year : '';
  if (!router.isReady) return <div className="stack"><HrNav /><SkeletonTable rows={4} /></div>;
  return employee ? <Statement employee={employee} year={year} /> : <List initialYear={year} />;
}

function List({ initialYear }: { initialYear: string }) {
  const router = useRouter();
  const [countries, setCountries] = useState<{ code: string; name: string; currency: string }[] | null>(null);
  const [country, setCountry] = useState(typeof router.query.country === 'string' ? router.query.country : '');
  const [yearEnd, setYearEnd] = useState(initialYear);
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    rpc<any>('hr', 'payroll_setup', {}).then((d) => {
      const seen = new Map<string, any>();
      for (const p of d?.packs || []) if (p.country && !seen.has(p.country)) seen.set(p.country, { code: p.country, name: p.name, currency: p.currency });
      const list = [...seen.values()];
      setCountries(list);
      if (!country && list.length) setCountry(list[0].code);
    }).catch((err) => setError(err.message));
  }, []);

  const load = () => {
    if (!country) return;
    setError(''); setData(null);
    rpc<any>('hr', 'year_end_list', { p_country: country, p_year_end: yearEnd || null }).then(setData).catch((err) => setError(err.message));
  };
  useEffect(load, [country, yearEnd]);

  const people: any[] = data?.people || [];
  const currency = countries?.find((c) => c.code === country)?.currency;
  const cash = (v: any) => money(v, currency || undefined);
  const exportCsv = () => downloadCsv(`year-end-${country}-${data.year_end}.csv`, [
    ['employee_number', 'name', 'national_id', 'periods', 'gross_this_employment', 'tax_this_employment', 'contributions_this_employment',
     'gross_previous', 'tax_previous', 'gross_total', 'tax_total', 'contributions_total'],
    ...people.map((p) => [p.employee.employee_number, nameOf(p.employee), p.employee.national_id, p.this_employment.periods,
      p.this_employment.gross, p.this_employment.income_tax, p.this_employment.employee_contributions,
      p.previous.gross, p.previous.income_tax, p.total.gross, p.total.income_tax, p.total.employee_contributions])]);

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Year-end statements</h1>
          <p className="muted">Each person's pay and tax for the tax year, for the P60, W-2, EA form or the certificate your country uses. Approved and paid runs count, plus pay from a previous payroll.</p>
        </div>
        {data && people.length > 0 && <button onClick={exportCsv}><Icon name="import" size={15} /> Download CSV</button>}
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {countries && countries.length === 0 ? (
        <EmptyState title="No payroll rules yet" line="Add a country on Payroll rules and run payroll; statements appear here."
          action={{ label: 'Open payroll rules', onClick: () => { router.push("/dashboard/hr/payroll-rules"); } }} />
      ) : (
        <>
          <div className="form-grid" style={{ maxWidth: 520 }}>
            <label>Country rules
              <select value={country} onChange={(e) => { setCountry(e.target.value); setYearEnd(''); }}>
                {(countries || []).map((c) => <option key={c.code} value={c.code}>{c.name}</option>)}
              </select>
            </label>
            <label>Tax year
              <select value={yearEnd || data?.year_end || ''} onChange={(e) => setYearEnd(e.target.value)} disabled={!data}>
                {(data?.years || []).map((y: string) => {
                  const start = new Date(y); start.setFullYear(start.getFullYear() - 1); start.setDate(start.getDate() + 1);
                  return <option key={y} value={y}>{yearLabel(start.toISOString().slice(0, 10), y)} (ends {formatDate(y)})</option>;
                })}
              </select>
            </label>
          </div>
          {data && (
            <p className="muted small" style={{ margin: 0 }}>
              <b>{data.form.title}</b>, {formatDate(data.year_start)} to {formatDate(data.year_end)}.
              {!data.complete && ' The year is not over yet, so these are the figures so far.'} {data.form.note}
            </p>
          )}
          {data?.w3 && (
            <section className="card" aria-label="Form W-3 totals">
              <h2 style={{ margin: '0 0 var(--s-2)', fontSize: 'var(--text-md)' }}>Form W-3 totals</h2>
              <p className="muted small" style={{ marginTop: 0 }}>The transmittal that goes to the SSA with the W-2s: the sum of every W-2 below ({data.w3.forms} {data.w3.forms === 1 ? 'form' : 'forms'}, box c).</p>
              <dl className={styles.slipMeta}>
                <dt>Box 1 wages, tips, other compensation</dt><dd>{cash(data.w3.box1)}</dd>
                <dt>Box 2 federal income tax withheld</dt><dd>{cash(data.w3.box2)}</dd>
                <dt>Box 3 social security wages</dt><dd>{cash(data.w3.box3)}</dd>
                <dt>Box 4 social security tax withheld</dt><dd>{cash(data.w3.box4)}</dd>
                <dt>Box 5 Medicare wages and tips</dt><dd>{cash(data.w3.box5)}</dd>
                <dt>Box 6 Medicare tax withheld</dt><dd>{cash(data.w3.box6)}</dd>
                <dt>Box 16 state wages</dt><dd>{cash(data.w3.box16)}</dd>
                <dt>Box 17 state income tax</dt><dd>{cash(data.w3.box17)}</dd>
              </dl>
            </section>
          )}
          {!data && !error ? <SkeletonTable rows={4} /> : data && people.length === 0 ? (
            <EmptyState title="No pay in this tax year" line="No approved or paid runs, or pay from a previous payroll, fall in this year for anyone on these rules." />
          ) : data && (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Person</th><th className="num">Pay periods</th><th className="num">Gross pay</th><th className="num">Income tax</th>
                  <th className="num">Employee contributions</th><th className="num">From previous payroll</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {people.map((p) => (
                    <tr key={p.employee.id}>
                      <td>{nameOf(p.employee)}<div className="muted small">No. {p.employee.employee_number}</div></td>
                      <td className="num">{p.this_employment.periods + Number(p.previous.periods || 0)}</td>
                      <td className="num">{cash(p.total.gross)}</td>
                      <td className="num">{cash(p.total.income_tax)}</td>
                      <td className="num">{cash(p.total.employee_contributions)}</td>
                      <td className="num">{Number(p.previous.gross) ? cash(p.previous.gross) : '—'}</td>
                      <td><Link className="button small" href={`/dashboard/hr/year-end?employee=${p.employee.id}&year=${data.year_end}`}>Open {data.form.code}</Link></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}
    </div>
  );
}

function Statement({ employee, year }: { employee: string; year: string }) {
  const [s, setS] = useState<any>(null);
  const [error, setError] = useState('');
  const brand = useDocumentBranding();
  const load = () => { setError(''); rpc<any>('hr', 'year_end_statement', { p_employee: employee, p_year_end: year || null }).then(setS).catch((err) => setError(err.message)); };
  useEffect(load, [employee, year]);
  if (!s) return <div className="stack"><HrNav />{error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonTable rows={5} />}</div>;

  const cash = (v: any) => money(v, s.currency || undefined);
  const cur = s.this_employment; const prev = s.previous;
  const hasPrev = Number(prev.gross) || Number(prev.income_tax);
  const items: any[] = s.items || [];
  const group = (...kinds: string[]) => items.filter((i) => kinds.includes(i.kind));
  const line = (label: string, value: any, strong = false) => (
    <div key={label} className={`${styles.slipLine} ${strong ? styles.slipTotal : ''}`}><span>{label}</span><span>{cash(value)}</span></div>
  );
  const us = s.us;

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head no-print">
        <div>
          <h1>{s.form.title}</h1>
          <p className="muted">{nameOf(s.employee)}, tax year {yearLabel(s.year_start, s.year_end)}</p>
        </div>
        <div className="row-actions">
          <Link className="button" href={`/dashboard/hr/year-end?country=${s.country || ''}&year=${s.year_end}`}>All statements</Link>
          <button className="always" onClick={() => window.print()}><Icon name="import" size={15} /> Print or save as PDF</button>
        </div>
      </div>
      {!s.complete && <p className="muted no-print"><span className="badge pending">Year not over</span> These are the figures so far; the final statement is ready after {formatDate(s.year_end)}.</p>}

      <article className={`card ${styles.slip}`} aria-label={s.form.title} style={brand ? { borderTop: `4px solid ${brand.accent_color}` } : undefined}>
        <DocumentPrintStyle paper={brand?.paper} />
        <header className={styles.slipHead}>
          <div>
            <div className={styles.slipTitle}>{s.form.title}</div>
            <DocumentSeller brand={brand} kind="payslip" fallbackName={s.employer.name} compact />
            <div className="muted">Tax year {formatDate(s.year_start)} to {formatDate(s.year_end)}</div>
          </div>
          <dl className={styles.slipMeta}>
            <dt>Employee</dt><dd>{nameOf(s.employee)}</dd>
            <dt>Number</dt><dd>{s.employee.employee_number}</dd>
            <dt>{s.form.id_label}</dt><dd>{s.employee.national_id || <span className="muted">Not added</span>}</dd>
            {s.country === 'GB' && <><dt>Tax code at year end</dt><dd>{s.employee.tax_code || '1257L'}</dd></>}
            <dt>{s.form.employer_ref_label}</dt><dd>{s.employer.reference || <span className="muted">Not added</span>}</dd>
            {s.employee.end_date && <><dt>Left on</dt><dd>{formatDate(s.employee.end_date)}</dd></>}
          </dl>
        </header>

        {us ? (
          <div className={styles.slipBody}>
            <section className={styles.slipCol}>
              <h3>Federal</h3>
              {line('Box 1: Wages, tips, other compensation', us.box1)}
              {line('Box 2: Federal income tax withheld', us.box2)}
              {line('Box 3: Social security wages', us.box3)}
              {line('Box 4: Social security tax withheld', us.box4)}
              {line('Box 5: Medicare wages and tips', us.box5)}
              {line('Box 6: Medicare tax withheld', us.box6)}
              {Number(us.box12_d) > 0 && line('Box 12 code D: 401(k) elective deferrals', us.box12_d)}
              {Number(us.box12_dd) > 0 && line('Box 12 code DD: health cover (employee share)', us.box12_dd)}
            </section>
            <section className={styles.slipCol}>
              <h3>State</h3>
              {line('Box 16: State wages', us.box16)}
              {line('Box 17: State income tax', us.box17)}
            </section>
          </div>
        ) : (
          <div className={styles.slipBody}>
            {hasPrev ? (
              <section className={styles.slipCol}>
                <h3>Pay and income tax</h3>
                {line(`In previous employment${prev.as_of ? ` (to ${formatDate(prev.as_of)})` : ''}`, prev.gross)}
                {line('Tax in previous employment', prev.income_tax)}
                {line('In this employment', cur.gross)}
                {line('Tax in this employment', cur.income_tax)}
                {line('Total pay for the year', s.total.gross, true)}
                {line('Total tax for the year', s.total.income_tax, true)}
              </section>
            ) : (
              <section className={styles.slipCol}>
                <h3>Pay</h3>
                {group('earning').map((i) => line(i.label, i.amount))}
                {line('Total pay for the year', cur.gross, true)}
              </section>
            )}
            <section className={styles.slipCol}>
              <h3>Tax and contributions</h3>
              {group('tax', 'employee').map((i) => line(i.label, i.amount))}
              {Number(prev.employee_contributions) > 0 && line('Contributions in previous employment', prev.employee_contributions)}
              {line('Total income tax', s.total.income_tax, true)}
              {line('Total employee contributions', s.total.employee_contributions, true)}
            </section>
          </div>
        )}

        <div className={styles.slipNet}>
          <div>
            <div className={styles.slipTitle}>Take-home pay in this employment</div>
            <div className="muted small">{cur.periods} pay {cur.periods === 1 ? 'period' : 'periods'}{cur.first_paid ? `, paid ${formatDate(cur.first_paid)} to ${formatDate(cur.last_paid)}` : ''}</div>
          </div>
          <strong>{cash(cur.net)}</strong>
        </div>

        <footer className={styles.slipFoot}>
          {group('employer').length > 0 && <div>Paid by the employer on top: {group('employer').map((i) => `${i.label} ${cash(i.amount)}`).join(', ')}.</div>}
          {Number(cur.other_deductions) > 0 && <div style={{ marginTop: 6 }}>Other deductions (loans, benefits and the like): {cash(cur.other_deductions)}.</div>}
          {hasPrev && prev.note && <div style={{ marginTop: 6 }}>Previous payroll: {prev.note}</div>}
          {s.form.note && <div style={{ marginTop: 6 }}>{s.form.note}</div>}
          <div style={{ marginTop: 6 }}>Amounts in {s.currency}. These are the employer's records; the official form is filed with the tax office.</div>
        </footer>
        <DocumentFooter brand={brand} kind="payslip" className={styles.slipFoot} />
      </article>
    </div>
  );
}

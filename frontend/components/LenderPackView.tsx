import { LENDER_ASKS, RATIO_TONE, dayLabel, mergeLines, money, monthLabel, num, ratioValue, type Checks, type Ratio } from '@/lib/lenderPack';

// The lender pack itself, used in the app and on the shared link. Prints cleanly to PDF (each
// section on its own page where it needs one); anything with class "no-print" is hidden when printing.

const TONE: Record<string, string> = { good: '#067647', watch: '#b54708', weak: '#b42318', na: '#667085' };

function Multi({ title, cols, rows, cur }: { title: string; cols: string[]; rows: { label: string; code?: string; values: number[]; total?: boolean; heading?: boolean }[]; cur: string }) {
  return (
    <table>
      <thead><tr><th>{title}</th>{cols.map((c) => <th key={c} className="num">{c}</th>)}</tr></thead>
      <tbody>{rows.map((r, i) => r.heading
        ? <tr key={i} className="heading"><td colSpan={cols.length + 1}>{r.label}</td></tr>
        : <tr key={i} className={r.total ? 'total' : ''}><td>{r.code ? <span className="code">{r.code}</span> : null}{r.label}</td>
            {r.values.map((v, j) => <td key={j} className="num">{money(v, cur)}</td>)}</tr>)}</tbody>
    </table>
  );
}

export default function LenderPackView({ data, checks, purpose }: { data: any; checks?: Checks | null; purpose?: string | null }) {
  const d = data || {};
  const cur: string = d.currency || 'USD';
  const t = d.ttm || {};
  const years: any[] = d.pl_years || [];
  const sheets: any[] = d.balance_sheets || [];
  const flows: any[] = d.cash_flows || [];
  const months: any[] = d.pl_monthly || [];
  const bank = d.bank || {};
  const ratios: Ratio[] = d.ratios || [];
  const dscr = ratios.find((r) => r.key === 'dscr');
  const gm = ratios.find((r) => r.key === 'gross_margin');
  const lastCash = bank.months?.length ? bank.months[bank.months.length - 1].closing : 0;
  const maxRev = Math.max(1, ...months.map((m) => Math.abs(Number(m.revenue || 0))));
  const blocks = checks?.blocks || 0;
  const open = (checks?.items || []).filter((c) => c.status !== 'ok');

  const plRows = () => {
    const rev = mergeLines(years.map((y) => y.pl?.revenue || []));
    const exp = mergeLines(years.map((y) => y.pl?.expenses || []));
    return [
      { label: 'Revenue', heading: true, values: [] },
      ...rev.map((r) => ({ label: r.name, code: r.code, values: r.values })),
      { label: 'Total revenue', total: true, values: years.map((y) => Number(y.pl?.total_revenue || 0)) },
      { label: 'Expenses', heading: true, values: [] },
      ...exp.map((r) => ({ label: r.name, code: r.code, values: r.values })),
      { label: 'Total expenses', total: true, values: years.map((y) => Number(y.pl?.total_expenses || 0)) },
      { label: 'Gross profit', values: years.map((y) => Number(y.pl?.gross_profit || 0)) },
      { label: 'Net profit', total: true, values: years.map((y) => Number(y.pl?.net_income || 0)) }
    ];
  };
  const bsRows = () => {
    const out: any[] = [];
    ([['Assets', 'assets', 'total_assets'], ['Liabilities', 'liabilities', 'total_liabilities'], ['Equity', 'equity', 'total_equity']] as const).forEach(([title, key, total]) => {
      out.push({ label: title, heading: true, values: [] });
      mergeLines(sheets.map((s) => s.bs?.[key] || [])).forEach((r) => out.push({ label: r.name, code: r.code, values: r.values }));
      if (key === 'equity') out.push({ label: 'Retained earnings and current result', values: sheets.map((s) => Number(s.bs?.earnings || 0)) });
      out.push({ label: `Total ${title.toLowerCase()}`, total: true, values: sheets.map((s) => Number(s.bs?.[total] || 0)) });
    });
    return out;
  };
  const cfRows = () => {
    const lines: any[] = flows[0]?.cf?.lines || [];
    const out: any[] = [];
    ['operating', 'investing', 'financing'].forEach((sec) => {
      out.push({ label: `${sec[0].toUpperCase()}${sec.slice(1)} activities`, heading: true, values: [] });
      lines.filter((l) => l.section === sec).forEach((l) => {
        const values = flows.map((f) => Number((f.cf?.lines || []).find((x: any) => x.key === l.key)?.amount || 0));
        if (values.some((v) => v !== 0)) out.push({ label: l.label, values });
      });
      out.push({ label: `Net cash from ${sec} activities`, total: true, values: flows.map((f) => Number(f.cf?.[sec] || 0)) });
    });
    out.push({ label: 'Net change in cash', total: true, values: flows.map((f) => Number(f.cf?.net_change || 0)) });
    out.push({ label: 'Opening cash', values: flows.map((f) => Number(f.cf?.opening_cash || 0)) });
    out.push({ label: 'Closing cash', total: true, values: flows.map((f) => Number(f.cf?.closing_cash || 0)) });
    return out;
  };

  const aged = (title: string, a: any) => (
    <>
      <h3>{title}</h3>
      <table>
        <thead><tr><th>{a?.rows?.length ? 'Largest balances' : ''}</th><th className="num">Not due</th><th className="num">1–30</th><th className="num">31–60</th><th className="num">61–90</th><th className="num">Over 90</th><th className="num">Total</th></tr></thead>
        <tbody>
          {(a?.rows || []).slice(0, 12).map((r: any) => <tr key={r.party_id || r.name}><td>{r.name}</td>
            {['not_due', 'days_1_30', 'days_31_60', 'days_61_90', 'days_over_90', 'total'].map((k) => <td key={k} className="num">{money(r[k], cur)}</td>)}</tr>)}
          <tr className="total"><td>Total{(a?.rows || []).length > 12 ? ` (all ${a.rows.length})` : ''}</td>
            {['not_due', 'days_1_30', 'days_31_60', 'days_61_90', 'days_over_90', 'total'].map((k) => <td key={k} className="num">{money(a?.totals?.[k], cur)}</td>)}</tr>
        </tbody>
      </table>
    </>
  );

  const conc = (title: string, c: any, who: string) => (
    <div>
      <h3>{title}</h3>
      {!c?.rows?.length ? <p className="note">No {who} recorded in the last 12 months.</p> : <>
        <table>
          <thead><tr><th>Name</th><th className="num">Last 12 months</th><th className="num">Share</th></tr></thead>
          <tbody>{c.rows.map((r: any) => <tr key={r.name}><td>{r.name}</td><td className="num">{money(r.amount, cur)}</td><td className="num">{num(r.pct, 1)}%</td></tr>)}
            <tr className="total"><td>All {num(c.count)} {who}</td><td className="num">{money(c.total, cur)}</td><td className="num">100%</td></tr></tbody>
        </table>
        <p className="note">The largest one is {num(c.top1_pct, 1)}% and the largest five are {num(c.top5_pct, 1)}% of the total.{Number(c.top1_pct) >= 25 ? ' Lenders treat one name above about a quarter of the total as a concentration risk.' : ''}</p>
      </>}
    </div>
  );

  return (
    <div className="lender-pack">
      <style>{`
        .lender-pack { max-width: 980px; margin: 0 auto; color: var(--text, #111); }
        .lender-pack section { background: var(--surface, #fff); border: 1px solid var(--border, #e5e7eb); border-radius: 12px; padding: 20px 24px; margin-bottom: 16px; }
        .lender-pack h1 { font-size: 26px; margin: 0 0 4px; } .lender-pack h2 { font-size: 18px; margin: 0 0 12px; } .lender-pack h3 { font-size: 15px; margin: 14px 0 8px; }
        .lender-pack table { width: 100%; border-collapse: collapse; font-size: 13px; }
        .lender-pack td, .lender-pack th { padding: 5px 6px; border-bottom: 1px solid var(--border, #eee); text-align: left; vertical-align: top; }
        .lender-pack th { font-weight: 600; font-size: 12px; }
        .lender-pack .num { text-align: right; font-variant-numeric: tabular-nums; white-space: nowrap; }
        .lender-pack tr.total td { font-weight: 600; border-top: 2px solid var(--border, #ccc); }
        .lender-pack tr.heading td { font-weight: 600; padding-top: 12px; border-bottom: none; }
        .lender-pack .code { opacity: .55; margin-right: 6px; font-variant-numeric: tabular-nums; }
        .lender-pack .kpis { display: grid; grid-template-columns: repeat(auto-fill, minmax(170px, 1fr)); gap: 10px; margin-top: 14px; }
        .lender-pack .kpi { border: 1px solid var(--border, #eee); border-radius: 10px; padding: 10px 12px; }
        .lender-pack .kpi b { display: block; font-size: 18px; margin-top: 2px; } .lender-pack .kpi span { font-size: 12px; opacity: .7; }
        .lender-pack .note { font-size: 13px; line-height: 1.55; margin: 8px 0 0; opacity: .9; }
        .lender-pack .muted { opacity: .7; font-size: 13px; }
        .lender-pack .ratios { display: grid; grid-template-columns: repeat(auto-fill, minmax(280px, 1fr)); gap: 10px; }
        .lender-pack .ratio { border: 1px solid var(--border, #eee); border-radius: 10px; padding: 12px; break-inside: avoid; }
        .lender-pack .ratio .top { display: flex; justify-content: space-between; align-items: baseline; gap: 8px; }
        .lender-pack .ratio b { font-size: 20px; } .lender-pack .ratio p { margin: 6px 0 0; font-size: 12.5px; line-height: 1.45; }
        .lender-pack .tag { font-size: 11px; font-weight: 600; padding: 2px 8px; border-radius: 999px; color: #fff; white-space: nowrap; }
        .lender-pack .banner { border-radius: 10px; padding: 10px 14px; margin-top: 12px; font-size: 14px; }
        .lender-pack .banner.ok { background: #ecfdf3; color: #054f31; } .lender-pack .banner.block { background: #fef3f2; color: #7a271a; } .lender-pack .banner.warn { background: #fffaeb; color: #7a2e0e; }
        .lender-pack .two { display: grid; grid-template-columns: 1fr 1fr; gap: 18px; }
        .lender-pack .bar { display: inline-block; height: 8px; border-radius: 2px; background: #6172f3; vertical-align: middle; }
        .lender-pack .bar.neg { background: #f04438; }
        .lender-pack .check { display: grid; grid-template-columns: 90px 1fr; gap: 10px; padding: 8px 0; border-bottom: 1px solid var(--border, #eee); font-size: 13px; }
        .lender-pack .wide { overflow-x: auto; }
        @media (max-width: 720px) { .lender-pack .two { grid-template-columns: 1fr; } .lender-pack section { padding: 16px; } }
        @media print {
          .no-print { display: none !important; }
          .lender-pack { max-width: none; }
          .lender-pack section { break-inside: avoid-page; border: none; padding: 0 0 12px; }
          .lender-pack section.page { break-before: page; }
          .lender-pack .wide { overflow: visible; }
          .lender-pack table { font-size: 10.5px; }
          body { background: #fff !important; }
        }
      `}</style>

      <section>
        <div className="muted">Lender pack{purpose ? ` · ${purpose}` : ''}</div>
        <h1>{d.company}</h1>
        <div className="muted">{dayLabel(d.from)} to {dayLabel(d.as_of)} · {d.months} months · amounts in {cur} · prepared {dayLabel(d.generated_at)} from the company&apos;s books</div>
        {checks && (blocks > 0
          ? <div className="banner block"><b>Draft:</b> {blocks} data check{blocks === 1 ? '' : 's'} must be fixed before this pack can be shared with a lender.</div>
          : open.length > 0
            ? <div className="banner warn"><b>Data checks passed</b> with {open.length} point{open.length === 1 ? '' : 's'} to review (listed at the end).</div>
            : <div className="banner ok"><b>Data checks passed.</b> Bank lines matched, documents posted, every month present.</div>)}
        <div className="kpis">
          {([
            ['Revenue, last 12 months', money(t.revenue, cur)],
            ['Gross margin', gm ? ratioValue(gm) : '—'],
            ['Net profit, last 12 months', money(t.net_income, cur)],
            ['EBITDA, last 12 months', money(t.ebitda, cur)],
            ['Cash at period end', money(lastCash, cur)],
            ['Borrowing at period end', money(t.debt, cur)],
            ['Debt service coverage', dscr ? ratioValue(dscr) : '—'],
            ['Headcount', num(d.payroll?.headcount)]
          ] as [string, string][]).map(([l, v]) => <div className="kpi" key={l}><span>{l}</span><b>{v}</b></div>)}
        </div>
      </section>

      <section>
        <h2>Ratios lenders check</h2>
        <div className="ratios">
          {ratios.map((r) => (
            <div className="ratio" key={r.key}>
              <div className="top"><span>{r.label}</span><span className="tag" style={{ background: TONE[r.status] }}>{RATIO_TONE[r.status]}</span></div>
              <b>{ratioValue(r)}</b>
              <p>{r.reading}</p>
              <p className="muted">{r.formula}. {r.benchmark}</p>
            </div>
          ))}
        </div>
      </section>

      <section className="page">
        <h2>Profit and loss by year</h2>
        <div className="wide"><Multi title="Account" cols={years.map((y) => y.label)} rows={plRows()} cur={cur} /></div>
      </section>

      <section className="page">
        <h2>Month by month</h2>
        <div className="wide"><table>
          <thead><tr><th>Month</th><th className="num">Revenue</th><th></th><th className="num">Cost of sales</th><th className="num">Gross profit</th><th className="num">Operating costs</th><th className="num">Net profit</th><th className="num">Cash at month end</th></tr></thead>
          <tbody>{months.map((m) => (
            <tr key={m.month}><td>{monthLabel(m.month)}</td><td className="num">{money(m.revenue, cur)}</td>
              <td style={{ width: 70 }}><span className={`bar ${Number(m.revenue) < 0 ? 'neg' : ''}`} style={{ width: `${Math.round(Math.abs(Number(m.revenue || 0)) / maxRev * 60)}px` }} /></td>
              <td className="num">{money(m.cost_of_sales, cur)}</td><td className="num">{money(m.gross_profit, cur)}</td><td className="num">{money(m.operating_expenses, cur)}</td>
              <td className="num">{money(m.net_income, cur)}</td><td className="num">{money(m.cash, cur)}</td></tr>
          ))}
            <tr className="total"><td>Total</td><td className="num">{money(months.reduce((s, m) => s + Number(m.revenue || 0), 0), cur)}</td><td />
              <td className="num">{money(months.reduce((s, m) => s + Number(m.cost_of_sales || 0), 0), cur)}</td>
              <td className="num">{money(months.reduce((s, m) => s + Number(m.gross_profit || 0), 0), cur)}</td>
              <td className="num">{money(months.reduce((s, m) => s + Number(m.operating_expenses || 0), 0), cur)}</td>
              <td className="num">{money(months.reduce((s, m) => s + Number(m.net_income || 0), 0), cur)}</td><td /></tr>
          </tbody>
        </table></div>
      </section>

      <section className="page">
        <h2>Balance sheet</h2>
        <div className="wide"><Multi title="Account" cols={sheets.map((s) => s.label)} rows={bsRows()} cur={cur} /></div>
        {sheets.some((s) => s.bs && s.bs.balanced === false) && <p className="note" style={{ color: '#b42318' }}>A balance sheet in this pack does not balance; see the data checks.</p>}
      </section>

      <section className="page">
        <h2>Cash flow statement</h2>
        <div className="wide"><Multi title="" cols={flows.map((f) => f.label)} rows={cfRows()} cur={cur} /></div>
      </section>

      <section className="page">
        <h2>Who owes the company, and whom it owes</h2>
        <p className="muted">Ageing as at {dayLabel(d.receivables?.as_of)}, from open invoices and bills.</p>
        {aged('Aged receivables', d.receivables)}
        {aged('Aged payables', d.payables)}
      </section>

      <section>
        <h2>Customer and supplier concentration</h2>
        <div className="two">{conc('Top customers', d.customers, 'customers')}{conc('Top suppliers', d.suppliers, 'suppliers')}</div>
      </section>

      <section className="page">
        <h2>Bank and cash</h2>
        <table>
          <thead><tr><th>Account</th><th className="num">Balance at {dayLabel(d.as_of)}</th><th>Bank feed</th><th className="num">Statement lines</th><th>Last reconciled</th></tr></thead>
          <tbody>{(bank.accounts || []).map((a: any) => <tr key={a.code}><td><span className="code">{a.code}</span>{a.name}</td><td className="num">{money(a.balance, cur)}</td>
            <td>{a.feed || '—'}</td><td className="num">{num(a.statement_lines)}</td><td>{a.last_reconciled ? dayLabel(a.last_reconciled) : 'Never'}</td></tr>)}</tbody>
        </table>
        <h3>Last 12 months of activity</h3>
        <table>
          <thead><tr><th>Month</th><th className="num">Money in</th><th className="num">Money out</th><th className="num">Month-end balance</th><th className="num">Lines</th><th>From</th></tr></thead>
          <tbody>{(bank.months || []).map((m: any) => <tr key={m.month}><td>{monthLabel(m.month)}</td><td className="num">{money(m.inflow, cur)}</td><td className="num">{money(m.outflow, cur)}</td>
            <td className="num">{money(m.closing, cur)}</td><td className="num">{num(m.lines)}{m.unmatched ? ` (${m.unmatched} unmatched)` : ''}</td><td>{m.source === 'bank' ? 'Bank statement' : 'Ledger'}</td></tr>)}
            <tr className="total"><td>12 months</td><td className="num">{money(bank.inflow_12m, cur)}</td><td className="num">{money(bank.outflow_12m, cur)}</td><td /><td /><td /></tr></tbody>
        </table>
        <p className="note">Average month-end balance {money(bank.average_balance, cur)}; lowest {money(bank.lowest_balance, cur)}.
          {bank.source === 'ledger' ? ' No bank statement lines are imported for this period, so activity comes from the cash accounts in the ledger.' : bank.source === 'mixed' ? ' Months without imported bank statement lines use the cash accounts in the ledger.' : ''}</p>
      </section>

      <section>
        <h2>Borrowing</h2>
        {!(d.debt?.accounts || []).length ? <p className="note">No loans, overdrafts or lease liabilities on the books.</p> : (
          <table>
            <thead><tr><th>Account</th><th className="num">Balance</th><th className="num">Repaid, 12 months</th><th className="num">Borrowed, 12 months</th></tr></thead>
            <tbody>{d.debt.accounts.map((a: any) => <tr key={a.code}><td><span className="code">{a.code}</span>{a.name}</td><td className="num">{money(a.balance, cur)}</td><td className="num">{money(a.repaid_12m, cur)}</td><td className="num">{money(a.borrowed_12m, cur)}</td></tr>)}
              <tr className="total"><td>Total</td><td className="num">{money(d.debt.total, cur)}</td><td className="num">{money(d.debt.repaid_12m, cur)}</td><td className="num">{money(d.debt.borrowed_12m, cur)}</td></tr></tbody>
          </table>)}
        <p className="note">Interest paid in the last 12 months: {money(d.debt?.interest_12m, cur)}. Debt service (interest plus principal repaid): {money(t.debt_service, cur)}.</p>
      </section>

      <section>
        <h2>Tax and e-invoicing</h2>
        {!(d.tax?.returns || []).length ? <p className="note">No VAT or sales-tax returns are recorded in Get-ly for this period.</p> : (
          <table>
            <thead><tr><th>Return</th><th>Period</th><th>Status</th><th>Filed on</th><th>Reference</th></tr></thead>
            <tbody>{d.tax.returns.map((r: any, i: number) => <tr key={i}><td>{String(r.layout || 'VAT').replace(/_/g, ' ').toUpperCase()}</td><td>{dayLabel(r.from)} – {dayLabel(r.to)}</td>
              <td>{r.status === 'filed' ? 'Filed' : 'Not filed'}</td><td>{r.filed_on ? dayLabel(r.filed_on) : '—'}</td><td>{r.reference || '—'}</td></tr>)}</tbody>
          </table>)}
        <p className="note">Tax owed at {dayLabel(d.as_of)}: {money(d.tax?.tax_owed, cur)}.
          {(d.tax?.einvoicing?.schemes || []).length
            ? ` E-invoicing: ${d.tax.einvoicing.schemes.map((s: any) => `${String(s.scheme).toUpperCase()} (${s.status}${s.environment ? `, ${s.environment}` : ''})`).join(', ')}.`
            : ' No e-invoicing scheme is connected.'}
          {Object.keys(d.tax?.einvoicing?.documents_12m || {}).length
            ? ` Documents in the last 12 months: ${Object.entries(d.tax.einvoicing.documents_12m).map(([k, v]) => `${v} ${k}`).join(', ')}.` : ''}</p>
      </section>

      <section>
        <h2>People and payroll</h2>
        <table><tbody>
          <tr><td>Headcount at {dayLabel(d.as_of)}</td><td className="num">{num(d.payroll?.headcount)}</td></tr>
          <tr><td>Headcount a year earlier</td><td className="num">{num(d.payroll?.headcount_year_ago)}</td></tr>
          {Object.entries(d.payroll?.by_type || {}).map(([k, v]) => <tr key={k}><td style={{ paddingLeft: 18 }}>{k.replace(/_/g, ' ')}</td><td className="num">{num(v)}</td></tr>)}
          <tr><td>Pay runs in the last 12 months</td><td className="num">{num(d.payroll?.pay_runs_12m)}</td></tr>
          <tr><td>Gross pay, last 12 months</td><td className="num">{money(d.payroll?.gross_12m, cur)}</td></tr>
          <tr><td>Employer costs, last 12 months</td><td className="num">{money(d.payroll?.employer_costs_12m, cur)}</td></tr>
        </tbody></table>
      </section>

      {checks && (
        <section className="page">
          <h2>Data checks</h2>
          <p className="muted">Run when the pack was built ({dayLabel(checks.checked_at)}). Book quality score {num(checks.book_score)} / 100.</p>
          {checks.items.map((c) => (
            <div className="check" key={c.key}>
              <div><span className="tag" style={{ background: c.status === 'ok' ? TONE.good : c.status === 'block' ? TONE.weak : TONE.watch }}>{c.status === 'ok' ? 'OK' : c.status === 'block' ? 'Must fix' : 'Review'}</span></div>
              <div><b>{c.title}</b><div>{c.finding}</div>{c.status !== 'ok' && <div className="muted" style={{ marginTop: 2 }}>Fix: {c.fix}</div>}</div>
            </div>
          ))}
        </section>
      )}

      <section>
        <h2>What lenders usually ask for</h2>
        <table>
          <thead><tr><th>Item</th><th>Who asks</th><th>In this pack</th></tr></thead>
          <tbody>{LENDER_ASKS.map((a) => <tr key={a.item}><td>{a.item}</td><td className="muted">{a.asked}</td><td>{a.inPack ? 'Yes' : 'Prepare separately'}</td></tr>)}</tbody>
        </table>
        <p className="note">Prepared from the company&apos;s own books in Get-ly. These are management accounts: they are not audited unless the company says so. Ratio benchmarks are the usual ranges lenders quote; each lender sets its own.</p>
      </section>
    </div>
  );
}

import { Fragment } from 'react';
import type { Commentary } from '@/lib/boardPack';

// The board pack itself, used in the app and on the shared link. Prints cleanly to PDF
// (one section per page); anything with class "no-print" is hidden when printing.

const fmt = (n: unknown, cur?: string) => {
  const v = Number(n || 0);
  try { return v.toLocaleString(undefined, { style: 'currency', currency: cur || 'USD', maximumFractionDigits: 0 }); }
  catch { return Math.round(v).toLocaleString(); }
};
const monthName = (m: string) => new Date(`${String(m).slice(0, 10)}T00:00:00`).toLocaleDateString(undefined, { month: 'long', year: 'numeric' });

function Lines({ rows, cur }: { rows?: { code: string; name: string; amount: number }[]; cur?: string }) {
  return <>{(rows || []).map((r) => (
    <tr key={r.code}><td>{r.code} {r.name}</td><td className="num">{fmt(r.amount, cur)}</td></tr>
  ))}</>;
}

function Total({ label, value, cur }: { label: string; value: unknown; cur?: string }) {
  return <tr className="total"><td>{label}</td><td className="num">{fmt(value, cur)}</td></tr>;
}

export default function BoardPackView({ data, commentary }: { data: any; commentary: Commentary }) {
  const cur = data.currency;
  const k = data.kpis || {};
  const c = commentary || ({} as Commentary);
  const weeks: any[] = data.forecast?.weeks || [];
  const maxAbs = Math.max(1, ...weeks.map((w) => Math.abs(Number(w.closing))));
  const kpis: [string, string][] = [
    ['Revenue', fmt(k.revenue, cur)],
    ['Growth vs last month', k.revenue_growth_pct == null ? '—' : `${k.revenue_growth_pct}%`],
    ['Gross margin', k.gross_margin_pct == null ? '—' : `${k.gross_margin_pct}%`],
    ['Net result', fmt(k.net_income, cur)],
    ['Net result, year to date', fmt(k.net_income_ytd, cur)],
    ['Cash at month end', fmt(k.cash, cur)],
    ['Operating cash flow', fmt(k.operating_cash_flow, cur)],
    ['Days to get paid (DSO)', k.dso_days == null ? '—' : String(k.dso_days)],
    ['Receivables', fmt(k.receivables, cur)],
    ['Payables', fmt(k.payables, cur)],
    ['Budget variance, month', k.budget_variance_month == null ? '—' : fmt(k.budget_variance_month, cur)],
    ['Forecast low (13 weeks)', k.forecast_low ? fmt(k.forecast_low.closing, cur) : '—']
  ];
  const cfLines: any[] = data.cash_flow?.lines || [];

  return (
    <div className="board-pack">
      <style>{`
        .board-pack { max-width: 900px; margin: 0 auto; color: var(--text, #111); }
        .board-pack section { background: var(--surface, #fff); border: 1px solid var(--border, #e5e7eb); border-radius: 12px; padding: 20px 24px; margin-bottom: 16px; }
        .board-pack h1 { font-size: 26px; margin: 0 0 4px; } .board-pack h2 { font-size: 18px; margin: 0 0 12px; }
        .board-pack table { width: 100%; border-collapse: collapse; font-size: 14px; }
        .board-pack td, .board-pack th { padding: 5px 6px; border-bottom: 1px solid var(--border, #eee); text-align: left; }
        .board-pack .num { text-align: right; font-variant-numeric: tabular-nums; white-space: nowrap; }
        .board-pack tr.total td { font-weight: 600; border-top: 2px solid var(--border, #ccc); }
        .board-pack .kpis { display: grid; grid-template-columns: repeat(auto-fill, minmax(190px, 1fr)); gap: 10px; }
        .board-pack .kpi { border: 1px solid var(--border, #eee); border-radius: 10px; padding: 10px 12px; }
        .board-pack .kpi b { display: block; font-size: 18px; margin-top: 2px; }
        .board-pack .kpi span { font-size: 12px; opacity: .7; }
        .board-pack .note { font-size: 14px; line-height: 1.55; margin: 10px 0 0; opacity: .9; }
        .board-pack .adverse { color: #b42318; } .board-pack .fav { color: #067647; }
        .board-pack .bars { display: flex; align-items: center; gap: 3px; height: 140px; }
        .board-pack .bar { flex: 1; display: flex; flex-direction: column; justify-content: center; height: 100%; }
        .board-pack .bar i { display: block; border-radius: 2px; }
        @media print {
          .no-print { display: none !important; }
          .board-pack section { break-inside: avoid; border: none; padding: 0 0 12px; }
          .board-pack section.page { break-before: page; }
          body { background: #fff !important; }
        }
      `}</style>

      <section>
        <h1>{data.company} board pack</h1>
        <div style={{ opacity: 0.7 }}>{monthName(data.month)} · {cur} · prepared {new Date(data.generated_at).toLocaleDateString()}</div>
        {c.headline && <p className="note" style={{ fontSize: 17, fontWeight: 600 }}>{c.headline}</p>}
        {c.summary && <p className="note">{c.summary}</p>}
      </section>

      <section>
        <h2>Key numbers</h2>
        <div className="kpis">{kpis.map(([l, v]) => <div className="kpi" key={l}><span>{l}</span><b>{v}</b></div>)}</div>
      </section>

      <section className="page">
        <h2>Profit and loss</h2>
        <table>
          <thead><tr><th>Account</th><th className="num">This month</th></tr></thead>
          <tbody>
            <Lines rows={data.pl?.revenue} cur={cur} />
            <Total label="Total revenue" value={data.pl?.total_revenue} cur={cur} />
            <Lines rows={data.pl?.expenses} cur={cur} />
            <Total label="Total expenses" value={data.pl?.total_expenses} cur={cur} />
            <Total label="Gross profit" value={data.pl?.gross_profit} cur={cur} />
            <Total label="Net result" value={data.pl?.net_income} cur={cur} />
          </tbody>
        </table>
        <table style={{ marginTop: 10 }}><tbody>
          <tr><td>Last month net result</td><td className="num">{fmt(data.pl_prior?.net_income, cur)}</td></tr>
          <tr><td>Year to date net result</td><td className="num">{fmt(data.pl_ytd?.net_income, cur)}</td></tr>
        </tbody></table>
        {c.pl && <p className="note">{c.pl}</p>}
      </section>

      <section className="page">
        <h2>Budget vs actual</h2>
        {!data.budget ? <p className="note">No budget for this year yet.</p> : <>
          <div style={{ fontSize: 13, opacity: 0.7, marginBottom: 6 }}>{data.budget.budget?.name} · positive variance is favourable</div>
          <table>
            <thead><tr><th>Account</th><th className="num">Budget</th><th className="num">Actual</th><th className="num">Variance</th><th className="num">YTD variance</th></tr></thead>
            <tbody>{(data.budget.accounts || []).map((r: any) => (
              <tr key={r.account_id}><td>{r.code} {r.name}</td><td className="num">{fmt(r.budget_month, cur)}</td><td className="num">{fmt(r.actual_month, cur)}</td>
                <td className={`num ${r.variance_month < 0 ? 'adverse' : 'fav'}`}>{fmt(r.variance_month, cur)}</td>
                <td className={`num ${r.variance_ytd < 0 ? 'adverse' : 'fav'}`}>{fmt(r.variance_ytd, cur)}</td></tr>
            ))}</tbody>
          </table>
          {(data.budget.departments || []).length > 0 && <>
            <h2 style={{ marginTop: 16 }}>By department (net cost)</h2>
            <table>
              <thead><tr><th>Department</th><th className="num">Budget</th><th className="num">Actual</th><th className="num">Variance</th><th className="num">YTD variance</th></tr></thead>
              <tbody>{data.budget.departments.map((r: any) => (
                <tr key={r.cost_center_id}><td>{r.code} {r.name}</td><td className="num">{fmt(r.budget_month, cur)}</td><td className="num">{fmt(r.actual_month, cur)}</td>
                  <td className={`num ${r.variance_month < 0 ? 'adverse' : 'fav'}`}>{fmt(r.variance_month, cur)}</td>
                  <td className={`num ${r.variance_ytd < 0 ? 'adverse' : 'fav'}`}>{fmt(r.variance_ytd, cur)}</td></tr>
              ))}</tbody>
            </table>
          </>}
        </>}
        {(c.variances || []).length > 0 && <ul className="note">{c.variances.map((v, i) => <li key={i}><b>{v.item}:</b> {v.comment}</li>)}</ul>}
      </section>

      <section className="page">
        <h2>Balance sheet at {new Date(`${data.period_end}T00:00:00`).toLocaleDateString()}</h2>
        <table>
          <thead><tr><th>Account</th><th className="num">Balance</th></tr></thead>
          <tbody>
            <Lines rows={data.balance_sheet?.assets} cur={cur} />
            <Total label="Total assets" value={data.balance_sheet?.total_assets} cur={cur} />
            <Lines rows={data.balance_sheet?.liabilities} cur={cur} />
            <Total label="Total liabilities" value={data.balance_sheet?.total_liabilities} cur={cur} />
            <Lines rows={data.balance_sheet?.equity} cur={cur} />
            <tr><td>Retained earnings and current result</td><td className="num">{fmt(data.balance_sheet?.earnings, cur)}</td></tr>
            <Total label="Total equity" value={data.balance_sheet?.total_equity} cur={cur} />
          </tbody>
        </table>
        {c.balance_sheet && <p className="note">{c.balance_sheet}</p>}
      </section>

      <section className="page">
        <h2>Cash flow statement</h2>
        <table><tbody>
          {(['operating', 'investing', 'financing'] as const).map((s) => <Fragment key={s}>
            {cfLines.filter((l) => l.section === s && Number(l.amount) !== 0).map((l) => (
              <tr key={l.key}><td style={{ paddingLeft: 16 }}>{l.label}</td><td className="num">{fmt(l.amount, cur)}</td></tr>
            ))}
            <Total label={`Net cash from ${s} activities`} value={data.cash_flow?.[s]} cur={cur} />
          </Fragment>)}
          <tr><td>Opening cash</td><td className="num">{fmt(data.cash_flow?.opening_cash, cur)}</td></tr>
          <Total label="Closing cash" value={data.cash_flow?.closing_cash} cur={cur} />
        </tbody></table>
      </section>

      <section>
        <h2>13-week cash forecast</h2>
        <div className="bars" aria-label="Forecast closing cash by week">
          {weeks.map((w) => {
            const v = Number(w.closing); const h = `${(Math.abs(v) / maxAbs) * 50}%`;
            return <div className="bar" key={w.week} title={`Week of ${w.start}: ${fmt(v, cur)}`}>
              <div style={{ height: '50%', display: 'flex', alignItems: 'flex-end' }}>{v >= 0 && <i style={{ height: '100%', width: '100%', background: '#2e7d5b', maxHeight: h, flex: 1 }} />}</div>
              <div style={{ height: '50%', display: 'flex', alignItems: 'flex-start' }}>{v < 0 && <i style={{ height: h, width: '100%', background: '#c0392b' }} />}</div>
            </div>;
          })}
        </div>
        <table style={{ marginTop: 10 }}><tbody>
          <tr><td>Cash today</td><td className="num">{fmt(data.forecast?.opening_cash, cur)}</td></tr>
          {data.forecast?.lowest && <tr><td>Lowest point (week of {data.forecast.lowest.start})</td><td className={`num ${data.forecast.lowest.closing < 0 ? 'adverse' : ''}`}>{fmt(data.forecast.lowest.closing, cur)}</td></tr>}
          {weeks.length > 0 && <tr><td>End of week 13</td><td className="num">{fmt(weeks[weeks.length - 1].closing, cur)}</td></tr>}
        </tbody></table>
        {c.cash && <p className="note">{c.cash}</p>}
      </section>

      {((c.risks || []).length > 0 || (c.actions || []).length > 0) && (
        <section>
          <h2>Risks and next steps</h2>
          {c.risks?.length > 0 && <ul className="note">{c.risks.map((r, i) => <li key={i}>{r}</li>)}</ul>}
          {c.actions?.length > 0 && <ol className="note">{c.actions.map((r, i) => <li key={i}>{r}</li>)}</ol>}
        </section>
      )}
    </div>
  );
}

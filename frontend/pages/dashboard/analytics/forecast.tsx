import Link from 'next/link';
import { EstimateBadge } from '@/components/OriginBadge';
import { ChangeEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AnalyticsNav, { Attention, AttentionItem, ChartTable } from '@/components/AnalyticsNav';
import a from '@/styles/analytics.module.css';
import AppShell, { useAccount } from '@/components/AppShell';
import CashForecast13w from '@/components/CashForecast13w';
import CashUnlock from '@/components/CashUnlock';
import CashWeather from '@/components/CashWeather';
import SalesSeasonality from '@/components/SalesSeasonality';
import BusinessSimulator from '@/components/BusinessSimulator';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { Card, LineChart, Stat } from '@/components/PlanningKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { parseCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import { METHOD_TEXT, PIPELINE_WEIGHTS, Point, forecast, unusual } from '@/lib/forecasting';
import { compact, money, monthLabel } from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';
import p from '@/styles/planning.module.css';

// Revenue forecast: a seasonal model from your own history, the CRM pipeline, and the two
// blended, with a likely range and an honest score of how the model did on recent months.

export default function ForecastPage() {
  return <AppShell><ForecastApp /></AppShell>;
}

type Inputs = {
  base: string; this_month: string; today: string;
  series: Point[]; pipeline: { month: string; deals: number; value: number; weighted: number }[];
  undated: { deals: number; value: number; weighted: number }; win_rate: number | null; history_months: number;
};

const pctText = (v: number | null | undefined) => (v === null || v === undefined ? '-' : `${v.toFixed(1)}%`);

function ForecastApp() {
  const account = useAccount();
  const manager = account?.role === 'owner' || account?.role === 'admin';
  const [data, setData] = useState<Inputs | null>(null);
  const [error, setError] = useState('');
  const [importing, setImporting] = useState(false);

  const load = useCallback(async () => {
    try { setData(await rpc<Inputs>('planning', 'forecast_inputs')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  const result = useMemo(() => {
    if (!data) return null;
    const closed = data.series.filter((s) => s.month.slice(0, 10) < data.this_month.slice(0, 10)).map((s) => ({ ...s, month: s.month.slice(0, 10), revenue: Number(s.revenue) }));
    if (closed.length < 2) return { closed, f: null };
    return { closed, f: forecast(closed, data.pipeline.map((x) => ({ month: x.month.slice(0, 10), weighted: Number(x.weighted) }))) };
  }, [data]);

  if (error) return <div className={`stack ${a.touch}`}><AnalyticsNav /><div className="card"><ErrorNotice title="The forecast didn’t load" message={error} onRetry={load} /></div></div>;
  if (!data || !result) return <div className={`stack ${a.touch}`} aria-busy="true" aria-label="Loading the forecast"><AnalyticsNav /><SkeletonStats count={4} /><SkeletonTable rows={6} columns={5} /></div>;

  const base = data.base;
  const answer = result.f ? (() => {
    const total = result.f.rows.reduce((s, r) => s + r.blended, 0);
    return (
      <p className={a.headline}>
        <span>Likely sales, next 12 months</span>
        <strong>{money(total, base)}</strong>
        <span>{monthLabel(result.f.rows[0].month, true)}: likely {money(result.f.rows[0].low, base)} to {money(result.f.rows[0].high, base)}</span>
      </p>
    );
  })() : null;
  const head = (
    <div className="page-head">
      <div>
        <h1>Forecast <EstimateBadge /></h1>
        {answer || <p className="muted">Sales for the next 12 months from your history and your pipeline, with how sure it can be.</p>}
      </div>
      {manager && <button onClick={() => setImporting(true)}>Import past months</button>}
    </div>
  );

  if (!result.f) {
    return (
      <div className={`stack ${a.touch}`}>
        <AnalyticsNav />{head}
        <div className="card"><EmptyState icon="analytics" title="Not enough history yet" line="A forecast needs at least two closed months of sales. Bring in monthly totals from your old system to start sooner."
          action={manager ? { label: 'Import past months', onClick: () => setImporting(true) } : undefined} /></div>
        <div id="simulator"><BusinessSimulator canEdit={!!account?.canEdit} /></div>
        {importing && <HistoryImport onClose={() => setImporting(false)} onDone={load} />}
      </div>
    );
  }

  const { closed, f } = result;
  const shown = closed.slice(-24);
  const months = [...shown.map((s) => s.month), ...f.rows.map((r) => r.month)];
  const pad = (n: number) => Array(n).fill(null);
  const fittedShown = f.model.fitted.slice(-shown.length);
  const oneOffs = unusual(closed, f.model);
  const current = data.series.find((s) => s.month.slice(0, 10) === data.this_month.slice(0, 10));
  const next = f.rows[0];
  const year = f.rows.reduce((s, r) => s + r.blended, 0);
  const historyCount = closed.filter((s) => s.source === 'history').length;
  const better = f.test.mape !== null && f.test.naiveMape !== null ? f.test.mape < f.test.naiveMape : null;

  // What to act on: a weak model, deals with no close date, one-off months that skew the trend
  const attention: AttentionItem[] = [];
  if (better === false) attention.push({ key: 'naive', tone: 'danger', flag: 'Weak model', text: <>A naive guess beat the model on recent months ({pctText(f.test.naiveMape)} against {pctText(f.test.mape)}). Lean on your plan&apos;s drivers.</>, action: <Link href="/dashboard/analytics/plans">Open plans</Link> });
  else if (f.test.mape !== null && f.test.mape > 25) attention.push({ key: 'mape', flag: 'Wide miss', text: <>The model missed recent months by {pctText(f.test.mape)} on average, so treat the range as rough.</> });
  if (Number(data.undated.deals) > 0) attention.push({ key: 'undated', flag: 'No close date', text: <>{data.undated.deals} open {Number(data.undated.deals) === 1 ? 'deal has' : 'deals have'} no expected close date ({money(data.undated.weighted, base)} weighted), so {Number(data.undated.deals) === 1 ? 'it is' : 'they are'} left out.</>, action: <Link href="/dashboard/crm/pipeline">Add dates</Link> });
  if (oneOffs.length > 0) attention.push({ key: 'oneoff', flag: 'One-off', text: <>{oneOffs.map((o) => monthLabel(o.month, true)).join(', ')} {oneOffs.length === 1 ? 'was' : 'were'} far from the usual pattern and left out of the trend.</> });

  return (
    <div className={`stack ${a.touch}`}>
      <AnalyticsNav />
      {head}
      <Attention items={attention} clear="The forecast is in good shape: the model beats a naive guess and every open deal has a close date." />

      <div className="stats">
        <Stat label={`${monthLabel(next.month, true)}, blended`} value={money(next.blended, base)}
          note={`Likely ${money(next.low, base)} to ${money(next.high, base)}${current ? `. ${money(current.revenue, base)} so far this month` : ''}`} />
        <Stat label="Next 12 months" value={money(year, base)} note={`Seasonal model ${money(f.rows.reduce((s, r) => s + r.statistical, 0), base)} before the pipeline`} />
        <Stat label="Back-test error (MAPE)" value={pctText(f.test.mape)} tone={f.test.mape === null ? undefined : f.test.mape <= 10 ? 'good' : f.test.mape <= 25 ? 'warn' : 'bad'}
          note={f.test.mape === null ? 'Needs a few more months to test' : `Last ${f.test.rows.length} months. A naive guess scored ${pctText(f.test.naiveMape)}${f.test.typicalMape !== null ? `; ${pctText(f.test.typicalMape)} leaving out one-off months` : ''}`} />
        <Stat label="Open pipeline, weighted" value={money(data.pipeline.reduce((s, x) => s + Number(x.weighted), 0) + Number(data.undated.weighted), base)}
          note={`${data.pipeline.reduce((s, x) => s + Number(x.deals), 0) + Number(data.undated.deals)} open deals${data.win_rate !== null ? `; you won ${data.win_rate}% of deal value closed this year` : ''}`} />
      </div>

      <Card title="Sales, actual and forecast" aside={`${METHOD_TEXT[f.model.method].split(':')[0]}`}>
        <p className="sr-only">{`Actual sales were ${money(shown[shown.length - 1].revenue, base)} in ${monthLabel(shown[shown.length - 1].month, true)}; the blended forecast for the next 12 months totals ${money(year, base)}.`}</p>
        <LineChart title="Monthly sales, actual and forecast with likely range" months={months} divider={shown.length}
          series={[
            { key: 'actual', label: 'Actual', className: p.lineActual, values: [...shown.map((s) => s.revenue), ...pad(f.rows.length)] },
            { key: 'model', label: 'Seasonal model', className: p.lineStat, values: [...fittedShown, ...f.rows.map((r) => r.statistical)] },
            { key: 'pipe', label: 'Weighted pipeline', className: p.linePipe, values: [...pad(shown.length), ...f.rows.map((r) => (r.pipeline > 0 ? r.pipeline : null))] },
            { key: 'blend', label: 'Blended', className: p.lineBlend, values: [...pad(shown.length - 1), shown[shown.length - 1].revenue, ...f.rows.map((r) => r.blended)] }
          ]}
          band={{ low: [...pad(shown.length), ...f.rows.map((r) => r.low)], high: [...pad(shown.length), ...f.rows.map((r) => r.high)] }}
          markers={oneOffs.map((o) => ({ index: shown.findIndex((s) => s.month === o.month), label: `${monthLabel(o.month, true)}: ${money(o.actual, base)}, far from the usual ${money(o.fitted, base)}. Treated as a one-off.` })).filter((m) => m.index >= 0)}
          format={(n) => compact(n, base)} />
        <div className={p.chartLegend}>
          <span className={p.legendActual}><i />Actual</span>
          <span className={p.legendStat}><i />Seasonal model</span>
          <span className={p.legendPipe}><i />Weighted pipeline</span>
          <span className={p.legendBlend}><i />Blended forecast</span>
          <span className={p.legendBand}><i />80% likely range</span>
          {oneOffs.length > 0 && <span><i style={{ width: 10, height: 10, borderRadius: '50%', background: 'var(--warn)', border: 0 }} />One-off month</span>}
        </div>
        <ChartTable caption="Monthly sales, actual and forecast" head={['Month', 'Actual', 'Seasonal model', 'Blended', 'Likely range']}
          rows={[
            ...shown.map((s, i) => [monthLabel(s.month, true), money(s.revenue, base), fittedShown[i] == null ? '-' : money(fittedShown[i] as number, base), '-', '-']),
            ...f.rows.map((r) => [monthLabel(r.month, true), '-', money(r.statistical, base), money(r.blended, base), `${money(r.low, base)} to ${money(r.high, base)}`])
          ]} />
        {historyCount > 0 && <p className={p.source}>{historyCount} of the {closed.length} months come from monthly totals imported from your old system; the rest are from your ErpJoy ledger.</p>}
      </Card>

      <div className={p.grid2}>
        <Card title="How the forecast is made">
          <p style={{ marginTop: 0 }}>{METHOD_TEXT[f.model.method]}</p>
          {f.model.seasonal && (
            <p className="muted small">
              Busiest month {monthLabel(`2000-${String(f.model.seasonal.indexOf(Math.max(...f.model.seasonal)) + 1).padStart(2, '0')}-01`, true).split(' ')[0]} at {Math.round(Math.max(...f.model.seasonal) * 100)}% of an average month,
              quietest {monthLabel(`2000-${String(f.model.seasonal.indexOf(Math.min(...f.model.seasonal)) + 1).padStart(2, '0')}-01`, true).split(' ')[0]} at {Math.round(Math.min(...f.model.seasonal) * 100)}%.
              The trend adds about {money(f.model.slope, base)} a month.
            </p>
          )}
          {oneOffs.length > 0 && (
            <p className="muted small">
              {oneOffs.map((o) => monthLabel(o.month, true)).join(', ')} {oneOffs.length === 1 ? 'was' : 'were'} far from the usual pattern, so {oneOffs.length === 1 ? 'it is' : 'they are'} left out of the trend.
              If that kind of order will repeat, add it to a plan as a driver instead.
            </p>
          )}
          <details>
            <summary className="small">The steps</summary>
            <ol className="small muted" style={{ paddingLeft: 18 }}>
              <li>A centred 12-month average gives the underlying level for each month.</li>
              <li>Each calendar month’s seasonal index is the average of sales divided by that level, scaled so the twelve average 1.</li>
              <li>Sales divided by the index are fitted with a straight line. Months more than double, or under 40% of, the line are one-offs and left out.</li>
              <li>The forecast is the line carried forward, times each month’s index.</li>
              <li>For the next three months the weighted pipeline is mixed in: {PIPELINE_WEIGHTS.map((w) => `${w * 100}%`).join(', ')}.</li>
              <li>The likely range is the back-test’s typical miss ({pctText((f.spread || 0) * 100)} root mean squared), times 1.28 for 80%, a little wider each month further out.</li>
            </ol>
          </details>
        </Card>

        <Card title="How it did on recent months" aside="Back-test">
          {f.test.rows.length === 0 ? <p className="muted" style={{ margin: 0 }}>A back-test needs at least four closed months.</p> : (
            <>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Month</th><th className="num">Actual</th><th className="num">Forecast</th><th className="num">Miss</th><th className="num">Naive</th></tr></thead>
                  <tbody>
                    {f.test.rows.map((r) => (
                      <tr key={r.month}>
                        <td>{monthLabel(r.month)}{f.test.oneOffs.includes(r.month) && <span className="muted small"> one-off</span>}</td>
                        <td className="num">{money(r.actual, base)}</td>
                        <td className="num">{money(r.forecast, base)}</td>
                        <td className={`num ${Math.abs(r.error) <= 0.1 ? p.good : Math.abs(r.error) <= 0.25 ? p.warn : p.bad}`}>{(r.error * 100).toFixed(1)}%</td>
                        <td className="num muted">{(r.naiveError * 100).toFixed(1)}%</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              <p className={p.source}>
                Each month was forecast using only the months before it. MAPE {pctText(f.test.mape)} is the average size of the miss.
                {better === true && ' That beats the naive guess (same month last year, or last month).'}
                {better === false && ' The naive guess (same month last year, or last month) did better here, so lean on your plan’s drivers more than on this model.'}
              </p>
            </>
          )}
        </Card>
      </div>

      <Card title="Next 12 months" aside={<Link href="/dashboard/crm/pipeline">Open the pipeline</Link>}>
        <div className="table-wrap">
          <table>
            <caption className="sr-only">Forecast for each of the next 12 months; the same numbers as the chart above</caption>
            <thead><tr><th>Month</th><th className={`num ${a.hideSm}`}>Seasonal model</th><th className={`num ${a.hideSm}`}>Weighted pipeline</th><th className={`num ${a.hideSm}`}>Pipeline weight</th><th className="num">Blended</th><th className="num">Likely range</th></tr></thead>
            <tbody>
              {f.rows.map((r) => (
                <tr key={r.month}>
                  <td>{monthLabel(r.month, true)}</td>
                  <td className={`num ${a.hideSm}`}>{money(r.statistical, base)}</td>
                  <td className={`num ${a.hideSm}`}>{r.pipeline ? money(r.pipeline, base) : '-'}</td>
                  <td className={`num ${a.hideSm}`}>{r.weight ? `${r.weight * 100}%` : '-'}</td>
                  <td className="num"><b>{money(r.blended, base)}</b></td>
                  <td className="num muted">{money(r.low, base)} to {money(r.high, base)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        {Number(data.undated.deals) > 0 && <p className={p.source}>{data.undated.deals} open deals ({money(data.undated.weighted, base)} weighted) have no expected close date, so they aren’t in any month. Add dates in CRM to count them.</p>}
      </Card>

      <div id="cash-weather"><CashWeather /></div>
      <CashUnlock />
      {account?.isManager && <SalesSeasonality />}
      <CashForecast13w />
      <div id="simulator"><BusinessSimulator canEdit={!!account?.canEdit} /></div>

      {importing && <HistoryImport onClose={() => setImporting(false)} onDone={load} />}
    </div>
  );
}

// Monthly totals from an old system: a CSV with month, revenue and (optionally) costs
function HistoryImport({ onClose, onDone }: { onClose: () => void; onDone: () => void }) {
  const [rows, setRows] = useState<{ month: string; revenue: string; costs: string }[]>([]);
  const [name, setName] = useState('');
  const [problem, setProblem] = useState('');
  const saving = useSubmit();

  const read = async (event: ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files?.[0];
    if (!file) return;
    setName(file.name);
    const table = parseCsv(await file.text()).filter((r) => r.some((c) => c.trim()));
    const header = (table[0] || []).map((h) => h.trim().toLowerCase());
    const col = (names: string[]) => header.findIndex((h) => names.some((n) => h.includes(n)));
    const m = col(['month', 'period', 'date']);
    const r = col(['revenue', 'sales', 'income']);
    const c = col(['cost', 'expense']);
    if (m < 0 || r < 0) { setProblem('The first row needs a month column and a revenue (or sales) column.'); setRows([]); return; }
    const parsed = table.slice(1).map((line) => {
      const raw = (line[m] || '').trim();
      const iso = /^\d{4}-\d{1,2}/.test(raw) ? `${raw.slice(0, 4)}-${raw.split(/[-/]/)[1].padStart(2, '0')}` : (() => {
        const d = new Date(raw);
        return Number.isNaN(d.getTime()) ? '' : `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
      })();
      return { month: iso, revenue: (line[r] || '').replace(/[^0-9.-]/g, ''), costs: c >= 0 ? (line[c] || '').replace(/[^0-9.-]/g, '') : '' };
    });
    const bad = parsed.findIndex((x) => !x.month || x.revenue === '');
    setProblem(bad >= 0 ? `Row ${bad + 2} needs a month and a revenue number.` : '');
    setRows(parsed);
  };

  const save = () => saving.run(async () => {
    try {
      const result = await rpc<any>('planning', 'import_history', { p_rows: rows, p_file_name: name });
      toast.success(`${result.months} months imported`, { detail: 'The forecast now uses them for the months before your ErpJoy ledger starts.' });
      onDone(); onClose();
    } catch (err: any) { toast.error('Not imported', { detail: err.message }); }
  });

  return (
    <Modal title="Import past months" onClose={onClose}>
      <div className="stack">
        <p className="muted" style={{ margin: 0 }}>Monthly sales from before you used ErpJoy let the forecast learn your seasons. Use a CSV with a month column (like 2025-01) and a revenue column; costs are optional. Months your ErpJoy ledger already covers keep the ledger’s numbers.</p>
        <label>CSV file<input type="file" accept=".csv,text/csv" onChange={read} /></label>
        <ErrorNotice message={problem} />
        {rows.length > 0 && !problem && <p className="notice" role="status" aria-live="polite">{rows.length} months, {rows[0].month} to {rows[rows.length - 1].month}, total revenue {money(rows.reduce((s, x) => s + Number(x.revenue), 0))}.</p>}
        <div className="form-actions">
          <button onClick={onClose}>Cancel</button>
          <button className="primary" disabled={!rows.length || !!problem || saving.busy} onClick={save}>{saving.busy ? 'Importing…' : `Import ${rows.length || ''} months`}</button>
        </div>
      </div>
    </Modal>
  );
}

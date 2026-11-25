import { useEffect, useState } from 'react';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Card } from '@/components/PlanningKit';
import { SkeletonStats } from '@/components/Skeleton';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import { money, monthLabel } from '@/lib/planning';
import c from '@/styles/ceo.module.css';

// The ready-made report library (migrations 925, 929): 18 reports on the books, one scorecard per module area,
// the company's trade (any of 1,350) and country (any of 214). Each runs a real query when opened.
// Shown in the CEO view and on Analytics → Reports. Owners, admins and accountants only; hidden for others.

const when = (iso: string) => new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });

type ReportCol = { key: string; label: string; type: 'text' | 'money' | 'pct' | 'num' | 'date' | 'month' };
type ReportEntry = { key: string; group: string; title: string; question: string; available: boolean; roles?: string[]; for_industry?: boolean };
type Ctx = { industry_name?: string | null; trade_name?: string | null; country_name?: string | null; currency?: string | null; tax_name?: string | null };
type ReportData = { key: string; title: string; summary: string; columns: ReportCol[]; rows: Record<string, any>[]; base: string; generated_at: string;
  param?: string; options?: { value: string; label: string }[]; option_label?: string; insights?: string[] };
type Coverage = { module_areas: number; measures: number; trades: number; countries: number; countries_verified: number; your_trade: string | null; your_country: string | null; departments?: number; modules?: number };

const cell = (v: any, type: ReportCol['type'], base: string) => {
  if (v === null || v === undefined || v === '') return '—';
  if (type === 'money') return money(v, base);
  if (type === 'pct') return `${v}%`;
  if (type === 'num' || (type as string) === 'number') return typeof v === 'number' ? v.toLocaleString() : (v !== '' && !isNaN(Number(v)) ? Number(v).toLocaleString() : String(v));
  if (type === 'month') return monthLabel(String(v), true);
  if (type === 'date') return new Date(String(v)).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });
  return String(v);
};

// Report library: each one runs a real query on the books when opened (migration 925)
export default function CeoReports({ base = '', title = 'Reports', initialRole = 'All' }: { base?: string; title?: string; initialRole?: string }) {
  const [list, setList] = useState<{ industry: { code: string; name: string } | null; coverage?: Coverage; reports: ReportEntry[]; role_counts?: Record<string, number>; context?: Ctx; industry_count?: number } | null>(null);
  const [role, setRole] = useState<string>(initialRole);
  const [optQuery, setOptQuery] = useState('');
  const [error, setError] = useState('');
  const [open, setOpen] = useState<ReportEntry | null>(null);
  const [report, setReport] = useState<ReportData | null>(null);
  const [reportError, setReportError] = useState('');
  const [showAll, setShowAll] = useState(false);

  useEffect(() => {
    rpc<{ industry: { code: string; name: string } | null; coverage?: Coverage; reports: ReportEntry[]; role_counts?: Record<string, number>; context?: Ctx; industry_count?: number }>('analytics', 'ceo_reports')
      .then((l) => {
        setList(l);
        // ?report=<key> opens that report straight away (links from the report coverage page)
        const want = typeof window !== 'undefined' ? new URLSearchParams(window.location.search).get('report') : null;
        if (want) {
          const hit = l.reports.find((r) => r.key === want);
          show(hit || { key: want, group: '', title: want, question: '', available: true } as ReportEntry);
        }
      }).catch((err) => setError(err.message));
  }, []);

  const show = async (r: ReportEntry, param: string | null = null) => {
    setOpen(r); setReport(null); setReportError('');
    if (!param) setOptQuery('');
    try { setReport(await rpc<ReportData>('analytics', 'ceo_report', { p_key: r.key, p_param: param })); }
    catch (err: any) { setReportError(err.message); }
  };

  const saveCsv = () => {
    if (!report) return;
    downloadCsv(`${report.key}-${new Date().toISOString().slice(0, 10)}.csv`, [
      report.columns.map((c2) => c2.label),
      ...report.rows.map((row) => report.columns.map((c2) => (row[c2.key] ?? '') as any))
    ]);
  };

  if (error) return /owner|admin|accountant|member/i.test(error) ? null : <ErrorNotice message={error} />;
  if (!list) return null;
  const ROLES = ['All', 'Industry', 'CEO', 'CFO', 'COO', 'Sales', 'People'];
  const allReady = list.reports.filter((r) => r.available);
  const ready = allReady.filter((r) => role === 'All' || (role === 'Industry' ? r.for_industry : (r.roles || []).includes(role)));
  const countFor = (x: string) => x === 'All' ? allReady.length : x === 'Industry' ? allReady.filter((r) => r.for_industry).length : (list.role_counts?.[x] || 0);
  const missing = list.reports.filter((r) => !r.available);
  const groups = Array.from(new Set(ready.map((r) => r.group)));

  return (
    <Card title={`${title}: ${ready.length}`} aside={<span className="muted small">Worked out from your books when you open one · <a href="/dashboard/analytics/report-coverage">Report coverage</a></span>}>
      {list.coverage && (
        <p className="muted small" style={{ marginTop: 0 }}>
          Built for your business: {list.coverage.departments ? `${list.coverage.departments} department reports covering the ${list.coverage.modules || 41} modules, ` : ''}{list.coverage.module_areas} module scorecards ({list.coverage.measures} measures), your trade out of {list.coverage.trades.toLocaleString()} and
          your country out of {list.coverage.countries} ({list.coverage.countries_verified} with verified tax rules). Open the trade or country report to switch to any other.
        </p>
      )}
      {list.context && (list.context.industry_name || list.context.country_name) && (
        <p className="small" style={{ margin: '4px 0 0' }}>
          Personalised for <b>{list.context.trade_name || list.context.industry_name}</b>
          {list.context.industry_name && list.context.trade_name ? <> ({list.context.industry_name})</> : null}
          {list.context.country_name ? <> in <b>{list.context.country_name}</b></> : null}
          {list.context.currency ? <>, amounts in {list.context.currency}</> : null}. Words, order and highlights follow your industry.
        </p>
      )}
      <div className="subnav" role="tablist" aria-label="Reports for" style={{ margin: '12px 0', flexWrap: 'wrap' }}>
        {ROLES.map((x) => (
          <button key={x} type="button" role="tab" aria-selected={role === x} className={role === x ? 'active' : ''} onClick={() => setRole(x)}>
            {x === 'Industry' ? 'For your industry' : x} <span className="muted small">{countFor(x)}</span>
          </button>
        ))}
      </div>
      <div className={c.reportGroups}>
        {groups.map((g) => (
          <div key={g} className={c.reportGroup}>
            <span className="stat-label">{g}</span>
            <ul className={c.reportList}>
              {ready.filter((r) => r.group === g).map((r) => (
                <li key={r.key}>
                  <button type="button" className={c.reportBtn} onClick={() => show(r)}>
                    <strong>{r.title}{r.for_industry && role !== 'Industry' ? <span className={c.recommended} style={{ marginLeft: 6 }}>For your industry</span> : null}</strong>
                    <span>{r.question}</span>
                  </button>
                </li>
              ))}
            </ul>
          </div>
        ))}
      </div>
      {missing.length > 0 && (
        <p className="muted small" style={{ marginTop: 12 }}>
          {missing.length} more report{missing.length === 1 ? '' : 's'} appear once you have the records they need
          {showAll ? <>: {missing.map((r) => r.title).join(', ')}.</> : <> (<button type="button" className="link" onClick={() => setShowAll(true)}>which</button>).</>}
        </p>
      )}

      <Drawer open={!!open} title={(report && report.key === open?.key && (report.param || open?.title === open?.key) ? report.title : open?.title) || ''} subtitle={open?.question || (report as any)?.question} onClose={() => setOpen(null)} width={880}
        footer={report && report.rows.length > 0 ? <button type="button" className="btn ghost" onClick={saveCsv}>Download CSV</button> : undefined}>
        {reportError ? <ErrorNotice message={reportError} onRetry={() => open && show(open)} />
          : !report ? <SkeletonStats />
            : (
              <div className="stack">
                {report.options && report.options.length > 0 && (
                  <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
                    <label className="small" style={{ minWidth: 200 }}>Find {String(report.option_label || '').toLowerCase()}
                      <input type="search" value={optQuery} placeholder={`Type to filter ${report.options.length.toLocaleString()}`} onChange={(e) => setOptQuery(e.target.value)} />
                    </label>
                    <label className="small" style={{ flex: 1, minWidth: 220 }}>{report.option_label}
                      <select value={report.param || ''} onChange={(e) => open && show(open, e.target.value)}>
                        {(() => {
                          const q = optQuery.toLowerCase();
                          const shown = report.options.filter((o) => !q || o.label.toLowerCase().includes(q)).slice(0, 400);
                          const current = report.options.find((o) => o.value === report.param);
                          // The open trade or country is always in the list, even past the first 400
                          const list = current && !shown.some((o) => o.value === current.value) ? [current, ...shown] : shown;
                          return list.map((o) => <option key={o.value} value={o.value}>{o.label}</option>);
                        })()}
                      </select>
                    </label>
                  </div>
                )}
                <p>{report.summary}</p>
                {report.insights && report.insights.length > 0 && (
                  <div className="card" style={{ background: 'var(--info-soft)' }}>
                    <span className="stat-label">What stands out</span>
                    <ul className={c.steps}>{report.insights.map((t) => <li key={t}>{t}</li>)}</ul>
                    <span className="muted small">Found by fixed rules in the numbers below. Nothing is guessed.</span>
                  </div>
                )}
                {report.rows.length === 0 ? <EmptyState icon="analytics" title="Nothing to show" line="There are no records for this report yet." /> : (
                  <div className="table-wrap">
                    <table>
                      <thead><tr>{report.columns.map((col) => <th key={col.key} className={col.type === 'text' || col.type === 'month' || col.type === 'date' ? '' : 'num'}>{col.label}</th>)}</tr></thead>
                      <tbody>
                        {report.rows.map((row, i) => (
                          <tr key={i} onClick={row.open ? () => show({ key: row.open, group: '', title: String(row.record || ''), question: 'One record type, month by month', available: true }) : undefined}
                            style={row.open ? { cursor: 'pointer' } : undefined} title={row.open ? 'Open the report for this record type' : undefined}>
                            {report.columns.map((col, j) => <td key={col.key} className={col.type === 'text' || col.type === 'month' || col.type === 'date' ? '' : 'num'}>
                              {j === 0 && row.open ? <span className="link">{cell(row[col.key], col.type, report.base || base)} ›</span> : cell(row[col.key], col.type, report.base || base)}
                            </td>)}
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
                <p className="muted small">Worked out {when(report.generated_at)}.</p>
              </div>
            )}
      </Drawer>
    </Card>
  );
}


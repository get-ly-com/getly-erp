import { useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/accounting.module.css';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';

export default function ReportTemplates() {
  return <AppShell><ReportTemplatesApp /></AppShell>;
}

type Kind = 'regulatory' | 'management';
type Template = { key: string; kind: Kind; title: string; summary: string; country: string | null };
type Line = { key: string; label: string; total: boolean; kind: string | null; amount: number; prior: number; change: number;
  change_pct: number | null; pct_of_base: number | null; flag: boolean; why: string };
type Run = { key: string; title: string; summary: string; currency: string; from: string; to: string; prior_from: string;
  prior_to: string; lines: Line[]; flag_rule: string };

const yearStart = () => `${today().slice(0, 4)}-01-01`;
const pct = (v: number | null) => (v === null || v === undefined ? '—' : `${v}%`);

function ReportTemplatesApp() {
  const [kind, setKind] = useState<Kind>('management');
  const [templates, setTemplates] = useState<Template[] | null>(null);
  const [selected, setSelected] = useState('');
  const [from, setFrom] = useState(yearStart());
  const [to, setTo] = useState(today());
  const [run, setRun] = useState<Run | null>(null);
  const [loading, setLoading] = useState(false);
  const [showWhy, setShowWhy] = useState(false);
  const [error, setError] = useState('');

  const loadTemplates = async () => {
    try {
      setTemplates(await rpc<Template[]>('accounting', 'fr_list_templates'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { loadTemplates(); }, []);

  const shown = (templates || []).filter((t) => t.kind === kind);

  useEffect(() => {
    if (shown.length && !shown.some((t) => t.key === selected)) setSelected(shown[0].key);
  }, [kind, templates]);

  const runReport = async () => {
    if (!selected) return;
    setLoading(true);
    try {
      setRun(await rpc<Run>('accounting', 'fr_run_template', { p_key: selected, p_from: from, p_to: to }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => { runReport(); }, [selected, from, to]);

  if (!templates) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Report templates didn’t load" message={error} onRetry={() => { loadTemplates(); }} /> : <SkeletonTable rows={6} columns={4} />}</div>;
  }

  const current = templates.find((t) => t.key === selected);
  const flagged = run ? run.lines.filter((l) => l.flag).length : 0;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Report templates" line="Ready-made layouts for filing and for running the business. Each one compares your chosen dates with the same length of time just before, and flags big moves." />

      <ErrorNotice message={error} onRetry={() => { runReport(); }} />

      <div className="card">
        <div className="report-filters">
          <Segmented label="Kind of report" size="sm" value={kind} onChange={setKind} options={[
            { value: 'management', label: 'For running the business' }, { value: 'regulatory', label: 'For filing' }]} />
          <label>Template
            <select value={selected} onChange={(e) => setSelected(e.target.value)}>
              {shown.map((t) => <option key={t.key} value={t.key}>{t.title}{t.country ? ` (${t.country})` : ''}</option>)}
            </select>
          </label>
          <label>From<input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
          <label>To<input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
          <label><input type="checkbox" checked={showWhy} onChange={(e) => setShowWhy(e.target.checked)} /> Show how each line is worked out</label>
        </div>
        {current && <p className="muted">{current.summary}</p>}
      </div>

      {shown.length === 0 ? (
        <div className="card"><EmptyState icon="item" title="No templates of this kind" line="Switch to the other kind of report above." /></div>
      ) : !run || loading ? <SkeletonTable rows={6} columns={5} /> : (
        <>
          {flagged > 0 && (
            <div className={`card ${k.attention}`} role="note" aria-label="Big changes">
              <strong>{flagged} {flagged === 1 ? 'line moved' : 'lines moved'} a lot</strong>
              <p className="muted">{run.flag_rule}</p>
            </div>
          )}
          <div className="card table-wrap" aria-live="polite">
            <h2>{run.title}</h2>
            <p className="muted">
              {formatDate(run.from)} to {formatDate(run.to)}, compared with {formatDate(run.prior_from)} to {formatDate(run.prior_to)}. Figures in {run.currency}.
            </p>
            <table className={k.collapse}>
              <thead>
                <tr><th>Line</th><th className="num">This period</th><th className={`num ${k.lo}`}>Period before</th>
                  <th className="num">Change</th><th className={`num ${k.lo}`}>% of sales</th></tr>
              </thead>
              <tbody>
                {run.lines.map((l) => (
                  <tr key={l.key}>
                    <td>
                      {l.total ? <strong>{l.label}</strong> : l.label}
                      {l.kind === 'balance' && <span className="muted"> (balance at the end date)</span>}
                      {showWhy && <div className="muted">{l.why}</div>}
                    </td>
                    <td className="num">{l.total ? <strong>{money(l.amount)}</strong> : money(l.amount)}</td>
                    <td className={`num ${k.lo}`}>{money(l.prior)}</td>
                    <td className="num">
                      {money(l.change)} <span className="muted">({pct(l.change_pct)})</span>
                      {l.flag && <div><strong>Big change</strong></div>}
                    </td>
                    <td className={`num ${k.lo}`}>{pct(l.pct_of_base)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
            <p className="muted">Accounts are picked by their type and the words in their name. Tick “Show how each line is worked out” to see the rule for every line, and rename accounts if one lands in the wrong place.</p>
          </div>
        </>
      )}
    </div>
  );
}

import { useCallback, useEffect, useState } from 'react';
import { PageHead, rowOpener } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import Segmented from '@/components/ui/Segmented';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

export default function ReportsBuilder() {
  return <AppShell><ReportsBuilderApp /></AppShell>;
}

type Report = { id: string; name: string; dimensions: any[]; visualization_type: string; updated_at: string };

const DIMENSIONS = [
  { id: 'date', label: 'Date' },
  { id: 'channel', label: 'Channel' },
  { id: 'campaign', label: 'Campaign' },
  { id: 'segment', label: 'Segment' },
  { id: 'source', label: 'Source' }
];

const METRICS = [
  { id: 'reach', label: 'Reach' },
  { id: 'opened', label: 'Opened' },
  { id: 'clicked', label: 'Clicked' },
  { id: 'converted', label: 'Converted' },
  { id: 'revenue', label: 'Revenue' }
];

const VISUALIZATIONS = [
  { id: 'table', label: 'Table' },
  { id: 'bar', label: 'Bar chart' },
  { id: 'line', label: 'Line chart' },
  { id: 'pie', label: 'Pie chart' }
];

function ReportsBuilderApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [reports, setReports] = useState<Report[] | null>(null);
  const [editing, setEditing] = useState<Report | null>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [viz, setViz] = useState<string>('all');

  const load = useCallback(async () => {
    try { setReports(await rpc<Report[]>('marketing', 'custom_reports_list', {})); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);

  useEffect(() => { load(); }, [load]);

  const term = q.trim().toLowerCase();
  const matches = (reports || []).filter((r) => !term || r.name.toLowerCase().includes(term));
  const shown = matches.filter((r) => viz === 'all' || r.visualization_type === viz);
  const empty = (reports || []).filter((r) => !r.dimensions?.length);

  return (
    <div className="stack">
      <MarketingNav />
      <PageHead title="Custom Reports" line="Build reports with any dimensions and metrics.">
        {canEdit && <button className="primary" onClick={() => setEditing({ id: '', name: '', dimensions: [], visualization_type: 'table', updated_at: '' })}>New report</button>}
      </PageHead>
      {error ? <ErrorNotice title="Couldn't load" message={error} onRetry={load} />
        : !reports ? <div aria-busy="true"><SkeletonTable rows={4} columns={2} /></div>
        : reports.length === 0 ? <div className="card"><EmptyState icon="chart" title="No custom reports" line="Create a report to visualize any combination of dimensions and metrics." action={canEdit ? { label: 'Create report', onClick: () => setEditing({ id: '', name: '', dimensions: [], visualization_type: 'table', updated_at: '' }) } : undefined} /></div>
        : (<>
          {empty.length > 0 && (
            <section className="card" aria-labelledby="rb-next">
              <h2 id="rb-next" className={m.title}>Needs your attention</h2>
              <ul className={m.attention}>
                {empty.map((r) => (
                  <li key={r.id}><span><span className="badge warn">No rows</span> <strong>{r.name}</strong> has no dimensions, so it shows nothing.</span>
                    {canEdit && <button type="button" className="ghost" onClick={() => setEditing(r)}>Fix it<span className="sr-only">: {r.name}</span></button>}</li>
                ))}
              </ul>
            </section>
          )}
          <div className={m.toolbar}>
            <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search reports" aria-label="Search reports" />
            <Segmented label="Filter by visualization" value={viz} onChange={setViz} options={[{ value: 'all', label: `All ${matches.length}` },
              ...VISUALIZATIONS.map((v) => ({ value: v.id, label: `${v.label.replace(' chart', '')} ${matches.filter((r) => r.visualization_type === v.id).length}` }))]} />
          </div>
          <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'report' : 'reports'} shown</p>
          {shown.length === 0 ? <div className="card"><EmptyState compact icon="chart" title="No reports match" action={{ label: 'Clear filters', onClick: () => { setQ(''); setViz('all'); } }} /></div> : (
          <div className={m.grid}>{shown.map((r) => (
            <div key={r.id} className="card" style={{ cursor: canEdit ? 'pointer' : undefined }} {...rowOpener(() => canEdit && setEditing(r))} tabIndex={0} aria-label={`${canEdit ? 'Edit' : 'View'} ${r.name}`}>
              <div className={m.fields}>
                <div className={m.blockHead}><strong>{r.name}</strong><span className="badge draft">{VISUALIZATIONS.find(v => v.id === r.visualization_type)?.label}</span></div>
                <span className="small muted">{r.dimensions.length} dimensions · Updated {new Date(r.updated_at).toLocaleDateString()}</span>
              </div>
            </div>
          ))}</div>
          )}
        </>)}
      {editing && <ReportEditor report={editing} onClose={() => setEditing(null)} onDone={() => { setEditing(null); load(); }} />}
    </div>
  );
}

function ReportEditor({ report, onClose, onDone }: { report: Report; onClose: () => void; onDone: () => void }) {
  const [name, setName] = useState(report.name || '');
  const [selectedDims, setSelectedDims] = useState<string[]>(report.dimensions?.map((d: any) => d.id) || []);
  const [selectedMetrics, setSelectedMetrics] = useState<string[]>(['reach', 'clicked']);
  const [vizType, setVizType] = useState(report.visualization_type || 'table');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const toggleDim = (id: string) => setSelectedDims(selectedDims.includes(id) ? selectedDims.filter(x => x !== id) : [...selectedDims, id]);
  const toggleMetric = (id: string) => setSelectedMetrics(selectedMetrics.includes(id) ? selectedMetrics.filter(x => x !== id) : [...selectedMetrics, id]);

  const submit = () => run(async () => {
    if (selectedDims.length === 0) { setError('Select at least one dimension'); return; }
    if (selectedMetrics.length === 0) { setError('Select at least one metric'); return; }
    try {
      await rpc('marketing', 'custom_report_save', {
        p_id: report.id || null,
        p_name: name,
        p_dimensions: selectedDims.map(d => ({ id: d, label: DIMENSIONS.find(x => x.id === d)?.label })),
        p_metrics: selectedMetrics.map(m => ({ id: m, label: METRICS.find(x => x.id === m)?.label })),
        p_filters: {},
        p_viz_type: vizType
      });
      toast.success('Saved'); onDone();
    } catch (err: any) { setError(err.message); }
  });

  return (
    <Modal title={report.id ? 'Edit report' : 'Create report'} onClose={onClose}>
      <div className={m.fields}>
        <label>Report name<input value={name} onChange={(e) => setName(e.target.value)} required maxLength={120} /></label>

        <label>Visualization<select value={vizType} onChange={(e) => setVizType(e.target.value)}>
          {VISUALIZATIONS.map((v) => <option key={v.id} value={v.id}>{v.label}</option>)}
        </select></label>

        <fieldset className={m.fields}><legend className={m.title}>Dimensions (rows)</legend>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(120px, 1fr))', gap: 8 }}>
          {DIMENSIONS.map((d) => (
            <label key={d.id} className={m.check}>
              <input type="checkbox" checked={selectedDims.includes(d.id)} onChange={() => toggleDim(d.id)} />
              {d.label}
            </label>
          ))}
        </div>

        </fieldset>
        <fieldset className={m.fields}><legend className={m.title}>Metrics (values)</legend>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(120px, 1fr))', gap: 8 }}>
          {METRICS.map((metric) => (
            <label key={metric.id} className={m.check}>
              <input type="checkbox" checked={selectedMetrics.includes(metric.id)} onChange={() => toggleMetric(metric.id)} />
              {metric.label}
            </label>
          ))}
        </div>

        </fieldset>
        {error && <div role="alert"><ErrorNotice message={error} /></div>}
        <div className="form-actions">
          <button className="primary" disabled={busy || !name} onClick={submit} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </div>
    </Modal>
  );
}

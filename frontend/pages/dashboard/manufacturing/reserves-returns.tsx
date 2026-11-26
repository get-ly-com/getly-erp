import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ManufacturingNav from '@/components/ManufacturingNav';
import { Attention, OverviewState } from '@/components/MfgKit';
import Stat from '@/components/ui/Stat';
import { SkeletonStats } from '@/components/Skeleton';
import ms from '@/styles/manufacturing.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import { date, downloadCsv, Figures, FormButton, opts, qty, Table, Tabs, useAct, useOverview } from '@/components/ResKit';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';

// Reserves and the returns a regulator asks for, for mines, quarries, wells and plants:
// reserve estimates and their reconciliation, production returns, royalty returns, and HSE statistics.
export default function ReservesReturns() {
  return <AppShell><App /></AppShell>;
}

type Tab = 'reserves' | 'returns' | 'hours';
const TABS: [Tab, string][] = [['reserves', 'Reserves'], ['returns', 'Returns to the regulator'], ['hours', 'Hours worked']];
const CATS: [string, string][] = [['proved', 'Proved / proven'], ['probable', 'Probable'], ['possible', 'Possible'], ['contingent', 'Contingent resource'], ['measured', 'Measured resource'], ['indicated', 'Indicated resource'], ['inferred', 'Inferred resource']];
const KINDS: Record<string, string> = { production: 'Production return', royalty: 'Royalty return', hse: 'Safety (HSE) statistics' };

function App() {
  const router = useRouter();
  const [tab, setTab] = useState<Tab>('reserves');
  const { data, error, reload } = useOverview('mfg', 'res_reports_overview');
  useEffect(() => { const q = router.query.tab; if (typeof q === 'string' && TABS.some(([k]) => k === q)) setTab(q as Tab); }, [router.query.tab]);
  const d = data || {};
  return (
    <div className={`stack ${ms.page}`}>
      <ManufacturingNav />
      <div className="page-head"><div>
        <h1>Reserves and returns</h1>
        <p className="muted">Reserve estimates by date and category, and the production, royalty and safety returns your regulator asks for.</p>
      </div></div>
      {error ? <ErrorNotice title="Could not load this page" message={error} onRetry={reload} /> : <OverviewState data={data} reload={reload} />}
      {error ? null : !data ? <SkeletonStats count={3} /> : Object.keys(d).length > 0 && (() => {
        const drafts = (d.returns || []).filter((r: any) => r.status === 'draft');
        const month = today().slice(0, 7);
        const lastHours = (d.hours || []).map((h: any) => String(h.month).slice(0, 7)).sort().pop();
        return (
          <>
            <div className={ms.tiles}>
              <Stat label="Returns not yet filed" value={drafts.length} tone={drafts.length ? 'warn' : undefined} note={drafts.length ? 'File them, then record the reference' : 'Everything built has been filed'} />
              <Stat label="Reserve estimates" value={(d.reserves || []).length} note={`${(d.sites || []).length} sites`} />
              <Stat label="Hours worked entered to" value={lastHours || '—'} tone={lastHours && lastHours < month ? 'warn' : undefined} note="Safety rates use these" />
            </div>
            <Attention items={drafts.map((r: any) => ({
              key: r.id, tag: 'Draft return', text: <>{KINDS[r.kind]} · {r.site || 'All sites'} · {date(r.period_from)} to {date(r.period_to)}</>, onClick: () => setTab('returns'), action: 'Open returns'
            }))} />
          </>
        );
      })()}
      {!error && <>
      <Tabs panelId="reserves-returns-panel" tabs={TABS} tab={tab} setTab={setTab} label="Reserves and returns" />
      <div role="tabpanel" id="reserves-returns-panel" aria-labelledby={`reserves-returns-panel-tab-${tab}`}>
        {tab === 'reserves' && <Reserves d={d} reload={reload} />}
        {tab === 'returns' && <Returns d={d} reload={reload} />}
        {tab === 'hours' && <Hours d={d} reload={reload} />}
      </div>
      </>}
    </div>
  );
}

type P = { d: any; reload: () => Promise<any> };

function Reserves({ d, reload }: P) {
  const { busy, act } = useAct(reload);
  const [range, setRange] = useState({ from: `${Number(today().slice(0, 4)) - 1}-12-31`, to: today() });
  const [report, setReport] = useState<any>(null);
  return (
    <div className="stack">
      <Table search="Search estimates" title="Estimates" rows={d.reserves} empty="Add the latest reserve or resource estimate for each site."
        actions={<FormButton primary label="Add estimate" fields={[{ key: 'site_id', label: 'Site', type: 'select', options: opts(d.sites), required: true },
          { key: 'as_of', label: 'Estimate date', type: 'date', required: true }, { key: 'category', label: 'Category', type: 'select', options: CATS, required: true },
          { key: 'product', label: 'Product, for example Oil, Gas, Gold ore', required: true }, { key: 'unit', label: 'Unit, the same as you log production in', required: true },
          { key: 'quantity', label: 'Quantity', type: 'number', required: true }, { key: 'grade', label: 'Grade (mining)', type: 'number' }, { key: 'grade_unit', label: 'Grade unit' },
          { key: 'standard', label: 'Reporting standard, for example PRMS, JORC, NI 43-101, SAMREC' }, { key: 'evaluator', label: 'Evaluated by' }] as any}
          initial={{ as_of: today(), category: 'proved' }} onSubmit={(f) => act(() => rpc('mfg', 'res_reserve_save', { p_data: f }), 'Saved')} />}
        cols={[['Site', (r) => r.site], ['Date', (r) => date(r.as_of), undefined, true], ['Category', (r) => CATS.find(([k]) => k === r.category)?.[1]], ['Product', (r) => r.product, undefined, true],
          ['Quantity', (r) => `${qty(r.quantity)} ${r.unit}`, 'right'], ['Grade', (r) => r.grade ? `${qty(r.grade, 4)} ${r.grade_unit || ''}` : '—', 'right', true], ['Standard', (r) => r.standard || '—', undefined, true],
          ['', (r) => <button className="link" disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'res_reserve_remove', { p_id: r.id }), 'Removed', 'Remove this estimate?')}>Remove</button>, 'right']]} />
      <div className="card stack">
        <h3 style={{ margin: 0 }}>Reserves report</h3>
        <p className="muted">Opening estimate, production logged since, revisions, and the closing estimate. Reserve life uses the production rate over the period.</p>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
          <label>Opening date<input type="date" value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} /></label>
          <label>Closing date<input type="date" value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} /></label>
          <button type="button" disabled={busy} aria-busy={busy || undefined} onClick={() => act(async () => setReport(await rpc('mfg', 'res_reserves_report', { p_from: range.from, p_to: range.to })))}>Run report</button>
        </div>
        {report && <Figures data={{ reserves: report }} name="reserves" />}
      </div>
    </div>
  );
}

function Returns({ d, reload }: P) {
  const { busy, act } = useAct(reload);
  const [open, setOpen] = useState<any>(null);
  return (
    <div className="stack">
      <Table search="Search returns" title="Returns" rows={d.returns} empty="Build a return for a period. It is saved as it stood that day, so you can show exactly what you filed."
        actions={<FormButton primary label="Build a return" fields={[{ key: 'kind', label: 'Return', type: 'select', options: Object.entries(KINDS), required: true },
          { key: 'site', label: 'Site (empty for all sites)', type: 'select', options: opts(d.sites) },
          { key: 'from', label: 'From', type: 'date', required: true }, { key: 'to', label: 'To', type: 'date', required: true }] as any}
          initial={{ kind: 'production', from: today().slice(0, 8) + '01', to: today() }}
          onSubmit={(f) => act(() => rpc('mfg', 'res_return_build', { p_kind: f.kind, p_site: f.site || null, p_from: f.from, p_to: f.to }), 'Return built')} />}
        cols={[['Return', (r) => KINDS[r.kind]], ['Site', (r) => r.site || 'All sites', undefined, true], ['Period', (r) => `${date(r.period_from)} to ${date(r.period_to)}`, undefined, true],
          ['Status', (r) => r.status === 'filed' ? <span className="badge success">Filed with {r.authority}{r.reference ? `, ref ${r.reference}` : ''} on {date(r.filed_on)}</span> : <span className="badge">Draft</span>],
          ['', (r) => <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
            <button type="button" className="link" aria-label={`View ${KINDS[r.kind]} for ${r.site || 'all sites'}`} onClick={() => setOpen(r)}>View</button>
            {r.status === 'draft' && <>
              <FormButton small label="Mark filed" fields={[{ key: 'authority', label: 'Filed with', required: true }, { key: 'reference', label: 'Their reference' }, { key: 'filed_on', label: 'Filed on', type: 'date', required: true }] as any}
                initial={{ filed_on: today() }} onSubmit={(f) => act(() => rpc('mfg', 'res_return_file', { p_id: r.id, p_authority: f.authority, p_reference: f.reference, p_filed_on: f.filed_on }), 'Marked as filed')} />
              <button className="link" disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'res_return_remove', { p_id: r.id }), 'Removed', 'Remove this draft?')}>Remove</button></>}
          </div>, 'right']]} />
      {open && <div className="card stack">
        <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
          <h3 style={{ margin: 0 }}>{KINDS[open.kind]}: {open.site || 'All sites'}, {date(open.period_from)} to {date(open.period_to)}</h3>
          <div style={{ display: 'flex', gap: 8 }}><button onClick={() => window.print()}>Print</button><button onClick={() => setOpen(null)}>Close</button></div>
        </div>
        <Figures data={open.figures} name={`${open.kind}-return-${String(open.period_to).slice(0, 10)}`} />
      </div>}
      <p className="muted">Returns are prepared here and filed by you on the regulator's own portal or form; record their reference once filed. Download each table as CSV to fill a portal upload.</p>
    </div>
  );
}

function Hours({ d, reload }: P) {
  const { act } = useAct(reload);
  return (
    <Table search="Search hours" title="Hours worked" rows={d.hours} empty="Enter the hours worked at each site each month. Safety rates are worked out from these."
      actions={<>
        <button onClick={() => downloadCsv('hours-worked', d.hours || [])}>Download CSV</button>
        <FormButton primary label="Enter hours" fields={[{ key: 'site', label: 'Site', type: 'select', options: opts(d.sites), required: true }, { key: 'month', label: 'Month (any day in it)', type: 'date', required: true },
          { key: 'hours', label: 'Hours worked by everyone on site, contractors included', type: 'number', required: true }, { key: 'headcount', label: 'People on site', type: 'number' }] as any}
          onSubmit={(f) => act(() => rpc('mfg', 'res_hours_worked_save', { p_site: f.site, p_month: f.month, p_hours: Number(f.hours), p_headcount: f.headcount === '' ? 0 : Number(f.headcount) }), 'Saved')} />
      </>}
      cols={[['Month', (h) => String(h.month).slice(0, 7)], ['Site', (h) => h.site], ['People', (h) => qty(h.headcount), 'right', true], ['Hours', (h) => qty(h.hours), 'right']]} />
  );
}

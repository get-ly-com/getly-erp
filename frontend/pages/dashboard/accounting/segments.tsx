import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { ShareBar } from '@/components/ui/DataViz';
import k from '@/styles/accounting.module.css';
import FieldError from '@/components/FieldError';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Segments() {
  return <AppShell><SegmentsApp /></AppShell>;
}

type CostCenter = { id: string; code: string; name: string; segment_id?: string | null };
type Segment = { id: string; name: string; revenue: number; expenses: number; profit: number; assets: number; cost_centers: CostCenter[];
  revenue_pct: number | null; profit_pct: number | null; assets_pct: number | null;
  by_revenue: boolean; by_profit: boolean; by_assets: boolean; reportable: boolean };
type Line = { revenue: number; expenses: number; profit: number; assets?: number };
type Report = { currency: string; segments: Segment[]; unallocated: Line; total: Line; pl_profit: number; reconciled: boolean;
  reportable_revenue: number; reportable_coverage_pct: number | null; coverage_warning: boolean; cost_centers: CostCenter[] };

const yearStart = () => `${today().slice(0, 4)}-01-01`;
const pct = (v: number | null) => (v === null || v === undefined ? '—' : `${v}%`);

function SegmentsApp() {
  const [from, setFrom] = useState(yearStart());
  const [to, setTo] = useState(today());
  const [data, setData] = useState<Report | null>(null);
  const [form, setForm] = useState<null | { id: string | null; name: string; centers: string[] }>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Report>('accounting', 'segment_report', { p_from: from, p_to: to }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { load(); }, [from, to]);

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        await rpc('accounting', 'save_segment', { p_segment: form.id, p_name: form.name, p_cost_centers: form.centers });
        toast.success('Segment saved');
        setForm(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const remove = (s: Segment) => run(async () => {
    if (!(await confirmDialog(`Delete the segment ${s.name}? Its cost centres become unallocated.`))) return;
    try {
      await rpc('accounting', 'delete_segment', { p_segment: s.id });
      toast.success('Segment deleted');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Segments didn’t load" message={error} onRetry={() => { load(); }} /> : <SkeletonTable rows={4} columns={6} />}</div>;
  }

  const toggle = (id: string) => form && setForm({ ...form, centers: form.centers.includes(id) ? form.centers.filter((c) => c !== id) : [...form.centers, id] });
  const tests = (s: Segment) => [s.by_revenue && 'revenue', s.by_profit && 'profit', s.by_assets && 'assets'].filter(Boolean).join(', ');

  const unmapped = data.cost_centers.filter((c) => !c.segment_id).length;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Operating segments" line="IFRS 8: group cost centres into the segments management reviews. A segment is reportable at 10% or more of combined revenue, profit or loss, or assets.">
        <button className="primary" onClick={() => setForm({ id: null, name: '', centers: [] })}>Add segment</button>
      </PageHead>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {(data.coverage_warning || !data.reconciled || (unmapped > 0 && data.segments.length > 0)) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {data.coverage_warning && <li>Reportable segments carry only <b>{pct(data.reportable_coverage_pct)}</b> of revenue. IFRS 8 needs at least 75%: add segments or map more cost centres.</li>}
            {!data.reconciled && <li>Segments plus unallocated <b>do not reconcile</b> to the P&amp;L profit of {money(data.pl_profit)}.</li>}
            {unmapped > 0 && data.segments.length > 0 && <li><b>{unmapped}</b> cost {unmapped === 1 ? 'centre is' : 'centres are'} not in any segment, so {unmapped === 1 ? 'its' : 'their'} results show as unallocated.</li>}
          </ul>
        </div>
      )}

      <div className="card">
        <div className="report-filters">
          <label>From<input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
          <label>To<input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
        </div>
        <p>
          Reportable segments carry <strong>{pct(data.reportable_coverage_pct)}</strong> of revenue ({money(data.reportable_revenue)} of {money(data.total.revenue)}).
          {' '}{data.reconciled ? <span className="muted">Segments plus unallocated reconcile to the P&amp;L profit of {money(data.pl_profit)}.</span>
            : <FieldError>Does not reconcile to the P&amp;L profit of {money(data.pl_profit)}.</FieldError>}
        </p>
        {data.coverage_warning && (
          <FieldError block>Reportable segments cover less than 75% of external revenue. IFRS 8.15: identify more reportable segments (or map more cost centres) until they reach 75%.</FieldError>
        )}
      </div>

      {form && (
        <form className="card" onSubmit={save}>
          <h2>{form.id ? 'Edit segment' : 'Add a segment'}</h2>
          <div className="form-grid">
            <label>Segment name<input required maxLength={80} placeholder="Retail" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
          </div>
          <p className="muted">Cost centres in this segment (a cost centre belongs to one segment; picking it here moves it):</p>
          {data.cost_centers.length === 0 ? <p className="muted">No cost centres yet. Add them under cost centres first.</p> : (
            <div className="form-grid">
              {data.cost_centers.map((c) => (
                <label key={c.id}>
                  <input type="checkbox" checked={form.centers.includes(c.id)} onChange={() => toggle(c.id)} /> {c.code} {c.name}
                  {c.segment_id && c.segment_id !== form.id && <span className="muted"> (in {data.segments.find((s) => s.id === c.segment_id)?.name})</span>}
                </label>
              ))}
            </div>
          )}
          <div className="form-actions">
            <button type="button" className="ghost" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Save</button>
          </div>
        </form>
      )}

      {data.segments.length === 0 ? (
        <div className="card">
          <EmptyState icon="item" title="No segments yet" line="Create a segment and pick the cost centres it covers. Everything else shows as unallocated."
            action={{ label: 'Add segment', onClick: () => setForm({ id: null, name: '', centers: [] }) }} />
        </div>
      ) : (
        <>
        {Number(data.total.revenue) > 0 && (
          <div className="card">
            <ShareBar title="Revenue by segment" total={Number(data.total.revenue)} fmt={(n: number) => money(n)}
              parts={[...data.segments.filter((s) => Number(s.revenue) > 0).map((s) => ({ label: `${s.name}${s.reportable ? '' : ' (not reportable)'}`, amount: Number(s.revenue), tone: (s.reportable ? 'accent' : 'neutral') as 'accent' | 'neutral' })),
                ...(Number(data.unallocated.revenue) > 0 ? [{ label: 'Unallocated', amount: Number(data.unallocated.revenue), tone: 'warn' as const }] : [])]} />
          </div>
        )}
        <div className="card table-wrap" aria-live="polite">
          <table className={k.collapse}>
            <thead>
              <tr><th>Segment</th><th className="num">Revenue</th><th className={`num ${k.lo}`}>Expenses</th><th className="num">Profit</th><th className={`num ${k.lo}`}>Assets</th>
                <th className={k.lo}>Share (rev / profit / assets)</th><th>Reportable</th><th /></tr>
            </thead>
            <tbody>
              {data.segments.map((s) => (
                <tr key={s.id}>
                  <td><strong>{s.name}</strong><div className="muted">{s.cost_centers.map((c) => c.code).join(', ') || 'No cost centres'}</div></td>
                  <td className="num">{money(s.revenue)}</td>
                  <td className={`num ${k.lo}`}>{money(s.expenses)}</td>
                  <td className="num">{money(s.profit)}</td>
                  <td className={`num ${k.lo}`}>{money(s.assets)}</td>
                  <td className={`muted ${k.lo}`}>{pct(s.revenue_pct)} / {pct(s.profit_pct)} / {pct(s.assets_pct)}</td>
                  <td>{s.reportable ? <>Yes <span className="muted">({tests(s)})</span></> : <span className="muted">No</span>}</td>
                  <td className="num">
                    <button type="button" className="ghost small" aria-label={`Edit ${s.name}`} onClick={() => setForm({ id: s.id, name: s.name, centers: s.cost_centers.map((c) => c.id) })}>Edit</button>
                    <button type="button" className="ghost small danger" aria-label={`Delete ${s.name}`} onClick={() => remove(s)}>Delete</button>
                  </td>
                </tr>
              ))}
              <tr className="muted">
                <td>Unallocated <div className="muted">No cost centre, or one not in a segment</div></td>
                <td className="num">{money(data.unallocated.revenue)}</td>
                <td className={`num ${k.lo}`}>{money(data.unallocated.expenses)}</td>
                <td className="num">{money(data.unallocated.profit)}</td>
                <td className={`num ${k.lo}`}>{money(data.unallocated.assets || 0)}</td>
                <td colSpan={3} />
              </tr>
              <tr>
                <td><strong>Total</strong></td>
                <td className="num"><strong>{money(data.total.revenue)}</strong></td>
                <td className={`num ${k.lo}`}><strong>{money(data.total.expenses)}</strong></td>
                <td className="num"><strong>{money(data.total.profit)}</strong></td>
                <td colSpan={4} />
              </tr>
            </tbody>
          </table>
        </div>
        </>
      )}
    </div>
  );
}

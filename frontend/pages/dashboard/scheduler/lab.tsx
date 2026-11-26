import { useEffect, useState } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import SchedulerNav from '@/components/SchedulerNav';
import { toast } from '@/components/Toast';
import { ClinicGate, SAMPLE_BADGE, SAMPLE_STATUS, clinic, dateTimeText, useClinicOverview } from '@/components/ClinicKit';
import { money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import s from '@/styles/scheduler.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Lab() {
  return <AppShell><LabApp /></AppShell>;
}

// What a sample can move to next, by hand. Results and release happen on the report page.
const NEXT: Record<string, [string, string][]> = {
  ordered: [['collected', 'Mark collected']],
  collected: [['received', 'Received at lab']],
  received: [['testing', 'Start testing']],
  testing: [],
  resulted: []
};

function LabApp() {
  const { overview, error } = useClinicOverview();
  const [tab, setTab] = useState('samples');
  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <div><h1>Lab</h1><p className="muted">Track samples from collection to released report, and keep your list of tests with their reference ranges.</p></div>
      </div>
      <ClinicGate overview={overview} error={error}>
        <Segmented label="Lab view" value={tab} onChange={setTab} options={[{ value: 'samples', label: 'Samples' }, { value: 'tests', label: 'Tests and ranges' }]} />
        {tab === 'samples' && <Samples canWrite={!!overview?.can_write} />}
        {tab === 'tests' && <Tests canWrite={!!overview?.can_write} />}
      </ClinicGate>
    </div>
  );
}

function Samples({ canWrite }: { canWrite: boolean }) {
  const [rows, setRows] = useState<any[] | null>(null);
  const [status, setStatus] = useState('open');
  const [search, setSearch] = useState('');
  const [searched, setSearched] = useState('');
  const [loadError, setLoadError] = useState('');
  const [loading, setLoading] = useState(false);
  const load = (term = search) => {
    setLoading(true);
    return clinic<any[]>('lab_orders_list', { p_status: status || null, p_search: term || null })
      .then((list) => { setRows(list); setLoadError(''); setSearched(term); })
      .catch((err) => setLoadError(err.message))
      .finally(() => setLoading(false));
  };
  useEffect(() => { load(); }, [status]);
  const clearFilters = () => { setSearch(''); if (status === 'open') load(''); else setStatus('open'); };
  const { busy, run } = useSubmit();
  const move = (id: string, next: string) => run(async () => {
    try {
      await clinic('lab_status', { p_order: id, p_status: next });
      toast.success(next === 'cancelled' ? 'Order cancelled' : `Moved to ${SAMPLE_STATUS[next] || next}`);
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const list = rows || [];
  const urgent = list.filter((o) => o.priority === 'urgent' && !['reported', 'cancelled'].includes(o.status));
  const ready = list.filter((o) => o.status === 'resulted');
  const filtered = !!searched || status !== 'open';

  return (
    <div className="stack">
      {(urgent.length > 0 || ready.length > 0) && (
        <section className={`${s.attention} ${urgent.length ? s.danger : ''}`} aria-labelledby="lab-attention">
          <h2 id="lab-attention"><Icon name="warn" size={16} />Needs attention</h2>
          <ul>
            {urgent.length > 0 && <li><span className={s.num}>{urgent.length}</span> urgent {urgent.length === 1 ? 'order is' : 'orders are'} not released yet: {urgent.slice(0, 3).map((o) => o.order_number).join(', ')}.</li>}
            {ready.length > 0 && <li><span className={s.num}>{ready.length}</span> {ready.length === 1 ? 'order has' : 'orders have'} results in, waiting to be checked and released.</li>}
          </ul>
        </section>
      )}
      <div className="stats">
        <Stat label="Shown" value={<span className={s.num}>{list.length}</span>} />
        <Stat label="Urgent open" value={<span className={s.num}>{urgent.length}</span>} tone={urgent.length ? 'bad' : undefined} />
        <Stat label="Results to release" value={<span className={s.num}>{ready.length}</span>} tone={ready.length ? 'warn' : undefined} />
      </div>
      <form className={`${s.searchRow} ${s.phoneTargets}`} role="search" onSubmit={(e) => { e.preventDefault(); load(); }}>
        <input type="search" aria-label="Search by order, sample code or patient" placeholder="Order, sample code or patient" value={search} onChange={(e) => setSearch(e.target.value)} />
        <Segmented label="Status" value={['open', 'resulted', 'reported', ''].includes(status) ? status : 'open'} onChange={setStatus} options={[
          { value: 'open', label: 'In progress' }, { value: 'resulted', label: 'Results in' }, { value: 'reported', label: 'Released' }, { value: '', label: 'Everything' }
        ]} />
        <select value={status} onChange={(e) => setStatus(e.target.value)} aria-label="Exact status">
          <option value="open">In progress</option>
          {Object.entries(SAMPLE_STATUS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          <option value="">Everything</option>
        </select>
        <button disabled={loading} aria-busy={loading}>{loading ? 'Searching…' : 'Search'}</button>
        {filtered && <button type="button" className="link" onClick={clearFilters}>Clear filters</button>}
      </form>
      <ErrorNotice message={loadError} onRetry={() => load()} />
      <p className="sr-only" role="status" aria-live="polite">{rows ? `${list.length} ${list.length === 1 ? 'order' : 'orders'} shown` : ''}</p>
      {!rows && !loadError && <div role="status" aria-label="Loading samples"><SkeletonTable rows={5} columns={5} /></div>}
      {rows && <div className="card table-wrap">
        <table>
          <thead><tr><th>Order</th><th className={s.hidePhone}>Sample</th><th>Patient</th><th className={s.hidePhone}>Tests</th><th className={s.hidePhone}>Ordered</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {rows.length === 0 && <tr><td colSpan={7}>{filtered
              ? <EmptyState compact icon="search" title="No samples match" action={{ label: 'Clear filters', onClick: clearFilters }} />
              : <EmptyState compact tone="done" icon="scheduler" title="No samples in progress" line="Order tests from a patient's record, on the Lab tests tab." action={{ label: 'Open patients', href: '/dashboard/scheduler/patients' }} />}</td></tr>}
            {rows.map((o) => (
              <tr key={o.id}>
                <td>{o.order_number}{o.priority === 'urgent' && <> <span className="badge urgent">Urgent</span></>}</td>
                <td className={s.hidePhone}>{o.sample_code}{o.sample_type && <div className="muted">{o.sample_type}</div>}</td>
                <td><Link href={`/dashboard/scheduler/patient?id=${o.patient_id}&tab=lab`}>{o.patient_name}</Link></td>
                <td className={`wrap ${s.hidePhone}`}>{o.test_names}<div className="muted">{o.done} of {o.tests} entered</div></td>
                <td className={s.hidePhone}>{dateTimeText(o.ordered_at)}</td>
                <td><span className={`badge ${SAMPLE_BADGE[o.status]}`}>{SAMPLE_STATUS[o.status]}</span></td>
                <td className={`row-actions ${s.phoneTargets}`}>
                  {canWrite && (NEXT[o.status] || []).map(([next, label]) => <button key={next} disabled={busy} aria-label={`${label}: ${o.order_number}`} onClick={() => move(o.id, next)}>{label}</button>)}
                  <Link href={`/dashboard/scheduler/lab-report?id=${o.id}`}>{o.status === 'reported' ? 'Report' : canWrite ? 'Enter results' : 'Results'}</Link>
                  {canWrite && !['reported', 'cancelled'].includes(o.status) && <button className="danger" disabled={busy} aria-label={`Cancel ${o.order_number}`} onClick={async () => (await confirmDialog(`Cancel ${o.order_number}? This cannot be undone.`)) && move(o.id, 'cancelled')}>Cancel</button>}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>}
    </div>
  );
}

const blankTest = { name: '', code: '', sample_type: '', unit: '', ref_low: '', ref_high: '', ref_text: '', price: '', is_active: true };

function Tests({ canWrite }: { canWrite: boolean }) {
  const [rows, setRows] = useState<any[] | null>(null);
  const [editing, setEditing] = useState<any>(null);
  const [loadError, setLoadError] = useState('');
  const [query, setQuery] = useState('');
  const [show, setShow] = useState<'all' | 'on' | 'off'>('all');
  const load = () => clinic<any[]>('tests_list').then((list) => { setRows(list); setLoadError(''); }).catch((err) => setLoadError(err.message));
  useEffect(() => { load(); }, []);
  const { busy, run } = useSubmit();
  const save = (test: any) => run(async () => {
    try {
      await clinic('test_save', { p_test: test });
      toast.success('Test saved');
      setEditing(null);
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  const range = (t: any) => (t.ref_low != null || t.ref_high != null ? `${t.ref_low ?? ''} – ${t.ref_high ?? ''} ${t.unit || ''}` : t.ref_text || '—');

  const all = rows || [];
  const on = all.filter((t) => t.is_active).length;
  const needle = query.trim().toLowerCase();
  const shown = all.filter((t) => (show === 'all' || (show === 'on') === !!t.is_active) && (!needle || `${t.name} ${t.code || ''} ${t.sample_type || ''}`.toLowerCase().includes(needle)));
  const noRange = all.filter((t) => t.is_active && t.ref_low == null && t.ref_high == null && !t.ref_text).length;
  const clearFilters = () => { setQuery(''); setShow('all'); };

  return (
    <div className="stack">
      {canWrite && <div><button className="primary" onClick={() => setEditing({ ...blankTest })}><Icon name="plus" size={16} />Add a test</button></div>}
      {noRange > 0 && (
        <section className={s.attention} aria-labelledby="tests-attention">
          <h2 id="tests-attention"><Icon name="warn" size={16} />Needs attention</h2>
          <p><span className={s.num}>{noRange}</span> {noRange === 1 ? 'test has' : 'tests have'} no reference range, so results cannot be flagged low or high.</p>
        </section>
      )}
      <ErrorNotice message={loadError} onRetry={load} />
      {!rows && !loadError && <div role="status" aria-label="Loading tests"><SkeletonTable rows={5} columns={4} /></div>}
      {rows && <div className="card table-wrap">
        {all.length > 0 && (
          <div className={`${s.searchRow} ${s.phoneTargets}`} role="search">
            <input type="search" aria-label="Search tests" placeholder="Search tests" value={query} onChange={(e) => setQuery(e.target.value)} />
            <Segmented label="Show" value={show} onChange={setShow} options={[{ value: 'all', label: `All (${all.length})` }, { value: 'on', label: `On (${on})` }, { value: 'off', label: `Off (${all.length - on})` }]} />
            {(needle || show !== 'all') && <button type="button" className="link" onClick={clearFilters}>Clear filters</button>}
          </div>
        )}
        <p className="sr-only" role="status" aria-live="polite">{shown.length} tests shown</p>
        <table>
          <thead><tr><th>Test</th><th className={s.hidePhone}>Sample</th><th>Reference range</th><th className={`num ${s.hidePhone}`}>Price</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {all.length === 0 && <tr><td colSpan={6}><EmptyState compact icon="scheduler" title="No tests yet" line={'Add the tests you run, like "Haemoglobin, 12 to 16 g/dL".'} action={canWrite ? { label: 'Add a test', onClick: () => setEditing({ ...blankTest }) } : undefined} /></td></tr>}
            {all.length > 0 && shown.length === 0 && <tr><td colSpan={6}><EmptyState compact icon="search" title="No tests match" action={{ label: 'Clear filters', onClick: clearFilters }} /></td></tr>}
            {shown.map((t) => (
              <tr key={t.id}>
                <td>{t.name}{t.code && <span className="muted"> · {t.code}</span>}</td>
                <td className={s.hidePhone}>{t.sample_type || '—'}</td>
                <td className={s.num}>{range(t)}</td>
                <td className={`num ${s.hidePhone}`}>{t.price == null ? '—' : money(t.price)}</td>
                <td><span className={`badge ${t.is_active ? 'paid' : 'void'}`}>{t.is_active ? 'on' : 'off'}</span></td>
                <td>{canWrite && <button aria-label={`Edit ${t.name}`} onClick={() => setEditing({ ...blankTest, ...Object.fromEntries(Object.entries(t).map(([k, v]) => [k, v == null ? '' : v])) })}>Edit</button>}</td>
              </tr>
            ))}
          </tbody>
        </table>
        <p className="muted">Results outside the range are flagged low or high on the report. Use the text range for results that aren't numbers, like "Negative".</p>
      </div>}
      {editing && (
        <Modal title={editing.id ? `Edit ${editing.name}` : 'Add a test'} onClose={() => setEditing(null)}>
          <form onSubmit={(e) => { e.preventDefault(); save(editing); }}>
            <div className="form-grid">
              <label>Name<input required maxLength={200} value={editing.name} onChange={(e) => setEditing({ ...editing, name: e.target.value })} /></label>
              <label>Code<input maxLength={40} value={editing.code} onChange={(e) => setEditing({ ...editing, code: e.target.value })} /></label>
              <label>Sample<input maxLength={80} placeholder="Blood" value={editing.sample_type} onChange={(e) => setEditing({ ...editing, sample_type: e.target.value })} /></label>
              <label>Unit<input maxLength={40} placeholder="g/dL" value={editing.unit} onChange={(e) => setEditing({ ...editing, unit: e.target.value })} /></label>
              <label>Range from<input inputMode="decimal" value={editing.ref_low} onChange={(e) => setEditing({ ...editing, ref_low: e.target.value })} /></label>
              <label>Range to<input inputMode="decimal" value={editing.ref_high} onChange={(e) => setEditing({ ...editing, ref_high: e.target.value })} /></label>
              <label>Text range (optional)<input maxLength={200} placeholder="Negative" value={editing.ref_text} onChange={(e) => setEditing({ ...editing, ref_text: e.target.value })} /></label>
              <label>Price (optional)<input inputMode="decimal" value={editing.price} onChange={(e) => setEditing({ ...editing, price: e.target.value })} /></label>
            </div>
            <label className="check"><input type="checkbox" checked={editing.is_active !== false} onChange={(e) => setEditing({ ...editing, is_active: e.target.checked })} /> Can be ordered</label>
            <div className="form-actions"><button disabled={busy} aria-busy={busy} className="primary">{busy ? 'Saving…' : 'Save'}</button><button type="button" onClick={() => setEditing(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

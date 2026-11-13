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
        <div className="tabs" role="tablist">
          {[['samples', 'Samples'], ['tests', 'Tests and ranges']].map(([key, label]) => (
            <button key={key} role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
          ))}
        </div>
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
  const load = () => clinic<any[]>('lab_orders_list', { p_status: status || null, p_search: search || null }).then(setRows).catch((err) => toast.error(err.message));
  useEffect(() => { load(); }, [status]);
  const { run } = useSubmit();
  const move = (id: string, next: string) => run(async () => {
    try {
      await clinic('lab_status', { p_order: id, p_status: next });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  return (
    <div className="stack">
      <form className="row-actions" onSubmit={(e) => { e.preventDefault(); load(); }}>
        <input type="search" placeholder="Order, sample code or patient" value={search} onChange={(e) => setSearch(e.target.value)} />
        <select value={status} onChange={(e) => setStatus(e.target.value)} aria-label="Status">
          <option value="open">In progress</option>
          {Object.entries(SAMPLE_STATUS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          <option value="">Everything</option>
        </select>
        <button>Search</button>
      </form>
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Order</th><th>Sample</th><th>Patient</th><th>Tests</th><th>Ordered</th><th>Status</th><th /></tr></thead>
          <tbody>
            {rows && rows.length === 0 && <tr><td colSpan={7}><EmptyState compact icon="scheduler" title="No samples here" line="Order tests from a patient's record, on the Lab tests tab." /></td></tr>}
            {rows?.map((o) => (
              <tr key={o.id}>
                <td>{o.order_number}{o.priority === 'urgent' && <> <span className="badge urgent">Urgent</span></>}</td>
                <td>{o.sample_code}{o.sample_type && <div className="muted">{o.sample_type}</div>}</td>
                <td><Link href={`/saas/scheduler/patient?id=${o.patient_id}&tab=lab`}>{o.patient_name}</Link></td>
                <td className="wrap">{o.test_names}<div className="muted">{o.done} of {o.tests} entered</div></td>
                <td>{dateTimeText(o.ordered_at)}</td>
                <td><span className={`badge ${SAMPLE_BADGE[o.status]}`}>{SAMPLE_STATUS[o.status]}</span></td>
                <td className="row-actions">
                  {canWrite && (NEXT[o.status] || []).map(([next, label]) => <button key={next} onClick={() => move(o.id, next)}>{label}</button>)}
                  <Link href={`/saas/scheduler/lab-report?id=${o.id}`}>{o.status === 'reported' ? 'Report' : canWrite ? 'Enter results' : 'Results'}</Link>
                  {canWrite && !['reported', 'cancelled'].includes(o.status) && <button className="danger" onClick={() => window.confirm(`Cancel ${o.order_number}?`) && move(o.id, 'cancelled')}>Cancel</button>}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
}

const blankTest = { name: '', code: '', sample_type: '', unit: '', ref_low: '', ref_high: '', ref_text: '', price: '', is_active: true };

function Tests({ canWrite }: { canWrite: boolean }) {
  const [rows, setRows] = useState<any[]>([]);
  const [editing, setEditing] = useState<any>(null);
  const load = () => clinic<any[]>('tests_list').then(setRows).catch((err) => toast.error(err.message));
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

  return (
    <div className="stack">
      {canWrite && <div><button className="primary" onClick={() => setEditing({ ...blankTest })}><Icon name="plus" size={16} />Add a test</button></div>}
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Test</th><th>Sample</th><th>Reference range</th><th className="num">Price</th><th>Status</th><th /></tr></thead>
          <tbody>
            {rows.length === 0 && <tr><td colSpan={6}><EmptyState compact icon="scheduler" title="No tests yet" line={'Add the tests you run, like "Haemoglobin, 12 to 16 g/dL".'} /></td></tr>}
            {rows.map((t) => (
              <tr key={t.id}>
                <td>{t.name}{t.code && <span className="muted"> · {t.code}</span>}</td>
                <td>{t.sample_type || '—'}</td>
                <td>{range(t)}</td>
                <td className="num">{t.price == null ? '—' : money(t.price)}</td>
                <td><span className={`badge ${t.is_active ? 'paid' : 'void'}`}>{t.is_active ? 'on' : 'off'}</span></td>
                <td>{canWrite && <button onClick={() => setEditing({ ...blankTest, ...Object.fromEntries(Object.entries(t).map(([k, v]) => [k, v == null ? '' : v])) })}>Edit</button>}</td>
              </tr>
            ))}
          </tbody>
        </table>
        <p className="muted">Results outside the range are flagged low or high on the report. Use the text range for results that aren't numbers, like "Negative".</p>
      </div>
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
            <div className="form-actions"><button disabled={busy} className="primary">Save</button><button type="button" onClick={() => setEditing(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

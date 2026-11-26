import { useEffect, useState } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import SchedulerNav from '@/components/SchedulerNav';
import { toast } from '@/components/Toast';
import { CLAIM_BADGE, CLAIM_STATUS, ClinicGate, clinic, dateText, dateTimeText, useClinicOverview } from '@/components/ClinicKit';
import { money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import s from '@/styles/scheduler.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Clinical() {
  return <AppShell><ClinicalApp /></AppShell>;
}

function ClinicalApp() {
  const { overview, error, reload } = useClinicOverview();
  const [tab, setTab] = useState('due');
  const tabs: [string, string][] = [['due', 'Vaccines due'], ['claims', 'Insurance claims'], ['consents', 'Consent forms'], ...(overview?.can_manage ? [['access', 'Who has access'], ['log', 'Access log']] as [string, string][] : [])];
  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <div><h1>Clinical</h1><p className="muted">Reminders, insurance claims, consent forms and who can see patient records.</p></div>
      </div>
      <ClinicGate overview={overview} error={error}>
        <div className={`tabs ${s.subnav}`} role="tablist" aria-label="Clinical sections">
          {tabs.map(([key, label]) => <button key={key} type="button" role="tab" id={`clin-tab-${key}`} aria-controls="clin-panel" aria-selected={tab === key} tabIndex={tab === key ? 0 : -1} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>)}
        </div>
        <div id="clin-panel" role="tabpanel" aria-labelledby={`clin-tab-${tab}`}>
        {tab === 'due' && <VaccinesDue />}
        {tab === 'claims' && <Claims />}
        {tab === 'consents' && <ConsentTemplates canManage={!!overview?.can_manage} />}
        {tab === 'access' && overview && <Access overview={overview} reload={reload} />}
        {tab === 'log' && <AccessLog />}
        </div>
      </ClinicGate>
    </div>
  );
}

function VaccinesDue() {
  const [days, setDays] = useState('30');
  const [rows, setRows] = useState<any[] | null>(null);
  const [loadError, setLoadError] = useState('');
  const [query, setQuery] = useState('');
  const load = () => { setRows(null); clinic<any[]>('vaccinations_due', { p_days: Number(days) }).then((list) => { setRows(list); setLoadError(''); }).catch((err) => setLoadError(err.message)); };
  useEffect(() => { load(); }, [days]);
  const today = new Date().toISOString().slice(0, 10);
  const needle = query.trim().toLowerCase();
  const shown = (rows || []).filter((v) => !needle || `${v.patient_name} ${v.vaccine} ${v.owner_name || ''}`.toLowerCase().includes(needle));
  const overdue = (rows || []).filter((v) => v.due_on < today).length;
  return (
    <div className="stack">
      {overdue > 0 && (
        <section className={`${s.attention} ${s.danger}`} aria-labelledby="vac-attention">
          <h2 id="vac-attention"><Icon name="warn" size={16} />Needs attention</h2>
          <p><span className={s.num}>{overdue}</span> {overdue === 1 ? 'vaccination is' : 'vaccinations are'} overdue. Contact the owner and book the next dose.</p>
        </section>
      )}
      <div className={`${s.searchRow} ${s.phoneTargets}`} role="search">
        <input type="search" aria-label="Search by patient, vaccine or owner" placeholder="Search patient, vaccine or owner" value={query} onChange={(e) => setQuery(e.target.value)} />
        <Segmented label="Due within" value={days} onChange={setDays} options={[{ value: '7', label: '7 days' }, { value: '30', label: '30 days' }, { value: '90', label: '90 days' }]} />
        {needle && <button type="button" className="link" onClick={() => setQuery('')}>Clear filters</button>}
      </div>
      <ErrorNotice message={loadError} onRetry={load} />
      <p className="sr-only" role="status" aria-live="polite">{rows ? `${shown.length} due, ${overdue} overdue` : ''}</p>
      {!rows && !loadError && <div role="status" aria-label="Loading vaccinations"><SkeletonTable rows={4} columns={3} /></div>}
      {rows && <div className="card table-wrap">
        <table>
          <thead><tr><th>Patient</th><th>Vaccine</th><th>Due</th><th className={s.hidePhone}>Owner or contact</th></tr></thead>
          <tbody>
            {rows.length === 0 && <tr><td colSpan={4}><EmptyState compact tone="done" icon="scheduler" title="Nothing due" line="Vaccinations with a next-dose date show here when they come due." action={days !== '90' ? { label: 'Look 90 days ahead', onClick: () => setDays('90') } : undefined} /></td></tr>}
            {rows.length > 0 && shown.length === 0 && <tr><td colSpan={4}><EmptyState compact icon="search" title="No vaccinations match" action={{ label: 'Clear filters', onClick: () => setQuery('') }} /></td></tr>}
            {shown.map((v) => (
              <tr key={v.id}>
                <td><Link href={`/dashboard/scheduler/patient?id=${v.patient_id}&tab=vaccines`}>{v.patient_name}</Link>{v.species && <div className="muted">{v.species}</div>}</td>
                <td>{v.vaccine}</td>
                <td>{dateText(v.due_on)} {v.due_on < today && <span className="badge overdue">Overdue</span>}</td>
                <td className={s.hidePhone}>{v.owner_name || '—'}<div className="muted">{[v.owner_phone, v.owner_email].filter(Boolean).join(' · ')}</div></td>
              </tr>
            ))}
          </tbody>
        </table>
        <p className="muted">Book the next dose from <Link href="/dashboard/scheduler?new=1">Bookings</Link>.</p>
      </div>}
    </div>
  );
}

function Claims() {
  const [status, setStatus] = useState('open');
  const [rows, setRows] = useState<any[] | null>(null);
  const [loadError, setLoadError] = useState('');
  const load = () => { setRows(null); clinic<any[]>('claims_list', { p_status: status || null }).then((list) => { setRows(list); setLoadError(''); }).catch((err) => setLoadError(err.message)); };
  useEffect(() => { load(); }, [status]);
  const claimed = (rows || []).reduce((sum, c) => sum + Number(c.amount_claimed || 0), 0);
  return (
    <div className="stack">
      {rows && rows.length > 0 && (
        <div className="stats">
          <Stat label="Claims shown" value={<span className={s.num}>{rows.length}</span>} />
          <Stat label="Amount claimed" value={<span className={s.num}>{money(claimed)}</span>} />
        </div>
      )}
      <label style={{ maxWidth: 220 }} className={s.phoneTargets}>Show
        <select value={status} onChange={(e) => setStatus(e.target.value)}>
          <option value="open">Open claims</option>
          {Object.entries(CLAIM_STATUS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          <option value="">All claims</option>
        </select>
      </label>
      <ErrorNotice message={loadError} onRetry={load} />
      <p className="sr-only" role="status" aria-live="polite">{rows ? `${rows.length} claims shown` : ''}</p>
      {!rows && !loadError && <div role="status" aria-label="Loading claims"><SkeletonTable rows={4} columns={4} /></div>}
      {rows && <div className="card table-wrap">
        <table>
          <thead><tr><th>Patient</th><th className={s.hidePhone}>Insurer</th><th className={s.hidePhone}>Reference</th><th className="num">Claimed</th><th className={`num ${s.hidePhone}`}>Approved</th><th className={s.hidePhone}>Invoice</th><th>Status</th><th className={s.hidePhone}>Updated</th></tr></thead>
          <tbody>
            {rows.length === 0 && <tr><td colSpan={8}>{status !== 'open'
              ? <EmptyState compact icon="search" title="No claims with this status" action={{ label: 'Show open claims', onClick: () => setStatus('open') }} />
              : <EmptyState compact tone="done" icon="money" title="No open claims" line="Add claims from a patient's record, on the Insurance claims tab." />}</td></tr>}
            {rows.map((c) => (
              <tr key={c.id}>
                <td><Link href={`/dashboard/scheduler/patient?id=${c.patient_id}&tab=claims`}>{c.patient_name}</Link></td>
                <td className={s.hidePhone}>{c.insurer}</td><td className={s.hidePhone}>{c.claim_reference || '—'}</td>
                <td className="num">{money(c.amount_claimed)}</td><td className={`num ${s.hidePhone}`}>{c.amount_approved == null ? '—' : money(c.amount_approved)}</td>
                <td className={s.hidePhone}>{c.invoice_id ? <Link href={`/dashboard/accounting/invoice/${c.invoice_id}`}>{c.invoice_number}</Link> : '—'}</td>
                <td><span className={`badge ${CLAIM_BADGE[c.status]}`}>{CLAIM_STATUS[c.status]}</span></td>
                <td className={s.hidePhone}>{dateText(c.updated_at)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>}
    </div>
  );
}

function ConsentTemplates({ canManage }: { canManage: boolean }) {
  const [rows, setRows] = useState<any[]>([]);
  const [editing, setEditing] = useState<any>(null);
  const load = () => clinic<any[]>('consent_templates_list').then(setRows).catch((err) => toast.error(err.message));
  useEffect(() => { load(); }, []);
  const { busy, run } = useSubmit();
  const save = (t: any) => run(async () => {
    try {
      await clinic('consent_template_save', { p_template: t });
      toast.success('Consent form saved');
      setEditing(null);
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  return (
    <div className="stack">
      {canManage && <div><button className="primary" onClick={() => setEditing({ title: '', body: '', is_active: true })}><Icon name="plus" size={16} />Add a consent form</button></div>}
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Form</th><th className={s.hidePhone}>Updated</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {rows.length === 0 && <tr><td colSpan={4}><EmptyState compact icon="docs" title="No consent forms yet" line="Write the wording once, then patients sign it on their record by typing their name." action={canManage ? { label: 'Add a consent form', onClick: () => setEditing({ title: '', body: '', is_active: true }) } : undefined} /></td></tr>}
            {rows.map((t) => (
              <tr key={t.id}>
                <td className="wrap"><strong>{t.title}</strong><div className="muted">{t.body.slice(0, 140)}{t.body.length > 140 ? '…' : ''}</div></td>
                <td className={s.hidePhone}>{dateText(t.updated_at)}</td>
                <td><span className={`badge ${t.is_active ? 'paid' : 'void'}`}>{t.is_active ? 'in use' : 'off'}</span></td>
                <td>{canManage && <button aria-label={`Edit ${t.title}`} onClick={() => setEditing({ ...t })}>Edit</button>}</td>
              </tr>
            ))}
          </tbody>
        </table>
        <p className="muted">Changing a form never changes consent already signed: each signature keeps a copy of the exact wording. Only owners and admins can change forms.</p>
      </div>
      {editing && (
        <Modal title={editing.id ? `Edit ${editing.title}` : 'Add a consent form'} onClose={() => setEditing(null)}>
          <form onSubmit={(e) => { e.preventDefault(); save(editing); }}>
            <label>Title<input required maxLength={200} placeholder="Consent to tooth extraction" value={editing.title} onChange={(e) => setEditing({ ...editing, title: e.target.value })} /></label>
            <label>Wording<textarea required rows={10} maxLength={20000} value={editing.body} onChange={(e) => setEditing({ ...editing, body: e.target.value })} /></label>
            {editing.id && <label className="check"><input type="checkbox" checked={editing.is_active} onChange={(e) => setEditing({ ...editing, is_active: e.target.checked })} /> In use</label>}
            <div className="form-actions"><button disabled={busy} aria-busy={busy} className="primary">{busy ? 'Saving…' : 'Save'}</button><button type="button" onClick={() => setEditing(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

function Access({ overview, reload }: { overview: any; reload: () => any }) {
  const { busy, run } = useSubmit();
  const change = (work: () => Promise<any>, done: string) => run(async () => {
    try {
      await work();
      toast.success(done);
      await reload();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>Team member</th><th className={s.hidePhone}>Company role</th><th>Clinical access</th><th><span className="sr-only">Actions</span></th></tr></thead>
        <tbody>
          {(overview.team || []).map((m: any) => {
            const boss = m.role === 'owner' || m.role === 'admin';
            return (
              <tr key={m.user_id}>
                <td className="wrap">{m.email}</td>
                <td className={s.hidePhone}>{m.role}</td>
                <td>{boss ? 'Full (owner or admin)' : m.granted ? (m.can_write ? 'Read and write' : 'Read only') : <span className="muted">None</span>}
                  {m.granted_at && !boss && <div className="muted">Since {dateText(m.granted_at)}</div>}</td>
                <td className={`row-actions ${s.phoneTargets}`}>
                  {!boss && <>
                    {(!m.granted || !m.can_write) && m.role !== 'viewer' && <button disabled={busy} onClick={() => change(() => clinic('grant', { p_user: m.user_id, p_can_write: true }), 'Access given')}>Give read and write</button>}
                    {(!m.granted || m.can_write) && <button disabled={busy} onClick={() => change(() => clinic('grant', { p_user: m.user_id, p_can_write: false }), 'Access set to read only')}>Read only</button>}
                    {m.granted && <button disabled={busy} className="danger" onClick={async () => (await confirmDialog(`Remove clinical access for ${m.email}?`)) && change(() => clinic('revoke', { p_user: m.user_id }), 'Access removed')}>Remove</button>}
                  </>}
                </td>
              </tr>
            );
          })}
        </tbody>
      </table>
      <p className="muted">Patient records are private. Owners and admins always have access; everyone else needs it given here. Viewers can only ever read. Every change here is logged.</p>
    </div>
  );
}

function AccessLog() {
  const [rows, setRows] = useState<any[] | null>(null);
  const [loadError, setLoadError] = useState('');
  const [query, setQuery] = useState('');
  const load = () => clinic<any[]>('access_log_list', { p_patient: null }).then((list) => { setRows(list); setLoadError(''); }).catch((err) => setLoadError(err.message));
  useEffect(() => { load(); }, []);
  const needle = query.trim().toLowerCase();
  const shown = (rows || []).filter((a) => !needle || `${a.email || ''} ${a.action} ${a.patient_name || ''} ${a.detail || ''}`.toLowerCase().includes(needle));
  if (loadError) return <ErrorNotice message={loadError} onRetry={load} />;
  if (!rows) return <div role="status" aria-label="Loading access log"><SkeletonTable rows={6} columns={4} /></div>;
  return (
    <div className="card table-wrap">
      <div className={`${s.searchRow} ${s.phoneTargets}`} role="search">
        <input type="search" aria-label="Search the access log" placeholder="Search by person, action or patient" value={query} onChange={(e) => setQuery(e.target.value)} />
        {needle && <button type="button" className="link" onClick={() => setQuery('')}>Clear filters</button>}
      </div>
      <p className="sr-only" role="status" aria-live="polite">{shown.length} entries shown</p>
      <table>
        <thead><tr><th>When</th><th>Who</th><th>What</th><th className={s.hidePhone}>Patient</th><th className={s.hidePhone}>Detail</th></tr></thead>
        <tbody>
          {rows.length > 0 && shown.length === 0 && <tr><td colSpan={5}><EmptyState compact icon="search" title="No entries match" action={{ label: 'Clear filters', onClick: () => setQuery('') }} /></td></tr>}
          {rows.length === 0 && <tr><td colSpan={5}><EmptyState compact icon="governance" title="Nothing logged yet" line="Every time someone opens or changes a patient record it shows here." /></td></tr>}
          {shown.map((a, i) => (
            <tr key={i}>
              <td>{dateTimeText(a.at)}</td><td className="wrap">{a.email || '—'}</td><td>{a.action}</td>
              <td className={s.hidePhone}>{a.patient_id ? <Link href={`/dashboard/scheduler/patient?id=${a.patient_id}`}>{a.patient_name || 'Patient'}</Link> : '—'}</td>
              <td className={`wrap ${s.hidePhone}`}>{a.detail || ''}</td>
            </tr>
          ))}
        </tbody>
      </table>
      <p className="muted">The latest 300 entries.</p>
    </div>
  );
}

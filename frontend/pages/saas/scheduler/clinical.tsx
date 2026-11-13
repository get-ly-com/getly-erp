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
        <div className="tabs" role="tablist">
          {tabs.map(([key, label]) => <button key={key} role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>)}
        </div>
        {tab === 'due' && <VaccinesDue />}
        {tab === 'claims' && <Claims />}
        {tab === 'consents' && <ConsentTemplates canManage={!!overview?.can_manage} />}
        {tab === 'access' && overview && <Access overview={overview} reload={reload} />}
        {tab === 'log' && <AccessLog />}
      </ClinicGate>
    </div>
  );
}

function VaccinesDue() {
  const [days, setDays] = useState('30');
  const [rows, setRows] = useState<any[] | null>(null);
  useEffect(() => { clinic<any[]>('vaccinations_due', { p_days: Number(days) }).then(setRows).catch((err) => toast.error(err.message)); }, [days]);
  const today = new Date().toISOString().slice(0, 10);
  return (
    <div className="stack">
      <label style={{ maxWidth: 220 }}>Show due within
        <select value={days} onChange={(e) => setDays(e.target.value)}><option value="7">7 days</option><option value="30">30 days</option><option value="90">90 days</option></select>
      </label>
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Patient</th><th>Vaccine</th><th>Due</th><th>Owner or contact</th></tr></thead>
          <tbody>
            {rows && rows.length === 0 && <tr><td colSpan={4}><EmptyState compact icon="scheduler" title="Nothing due" line="Vaccinations with a next-dose date show here when they come due." /></td></tr>}
            {rows?.map((v) => (
              <tr key={v.id}>
                <td><Link href={`/saas/scheduler/patient?id=${v.patient_id}&tab=vaccines`}>{v.patient_name}</Link>{v.species && <div className="muted">{v.species}</div>}</td>
                <td>{v.vaccine}</td>
                <td>{dateText(v.due_on)} {v.due_on < today && <span className="badge overdue">Overdue</span>}</td>
                <td>{v.owner_name || '—'}<div className="muted">{[v.owner_phone, v.owner_email].filter(Boolean).join(' · ')}</div></td>
              </tr>
            ))}
          </tbody>
        </table>
        <p className="muted">Book the next dose from <Link href="/saas/scheduler?new=1">Bookings</Link>.</p>
      </div>
    </div>
  );
}

function Claims() {
  const [status, setStatus] = useState('open');
  const [rows, setRows] = useState<any[] | null>(null);
  useEffect(() => { clinic<any[]>('claims_list', { p_status: status || null }).then(setRows).catch((err) => toast.error(err.message)); }, [status]);
  return (
    <div className="stack">
      <label style={{ maxWidth: 220 }}>Show
        <select value={status} onChange={(e) => setStatus(e.target.value)}>
          <option value="open">Open claims</option>
          {Object.entries(CLAIM_STATUS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          <option value="">All claims</option>
        </select>
      </label>
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Patient</th><th>Insurer</th><th>Reference</th><th className="num">Claimed</th><th className="num">Approved</th><th>Invoice</th><th>Status</th><th>Updated</th></tr></thead>
          <tbody>
            {rows && rows.length === 0 && <tr><td colSpan={8}><EmptyState compact icon="money" title="No claims here" line="Add claims from a patient's record, on the Insurance claims tab." /></td></tr>}
            {rows?.map((c) => (
              <tr key={c.id}>
                <td><Link href={`/saas/scheduler/patient?id=${c.patient_id}&tab=claims`}>{c.patient_name}</Link></td>
                <td>{c.insurer}</td><td>{c.claim_reference || '—'}</td>
                <td className="num">{money(c.amount_claimed)}</td><td className="num">{c.amount_approved == null ? '—' : money(c.amount_approved)}</td>
                <td>{c.invoice_id ? <Link href={`/saas/accounting/invoice/${c.invoice_id}`}>{c.invoice_number}</Link> : '—'}</td>
                <td><span className={`badge ${CLAIM_BADGE[c.status]}`}>{CLAIM_STATUS[c.status]}</span></td>
                <td>{dateText(c.updated_at)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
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
          <thead><tr><th>Form</th><th>Updated</th><th>Status</th><th /></tr></thead>
          <tbody>
            {rows.length === 0 && <tr><td colSpan={4}><EmptyState compact icon="docs" title="No consent forms yet" line="Write the wording once, then patients sign it on their record by typing their name." /></td></tr>}
            {rows.map((t) => (
              <tr key={t.id}>
                <td className="wrap"><strong>{t.title}</strong><div className="muted">{t.body.slice(0, 140)}{t.body.length > 140 ? '…' : ''}</div></td>
                <td>{dateText(t.updated_at)}</td>
                <td><span className={`badge ${t.is_active ? 'paid' : 'void'}`}>{t.is_active ? 'in use' : 'off'}</span></td>
                <td>{canManage && <button onClick={() => setEditing({ ...t })}>Edit</button>}</td>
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
            <div className="form-actions"><button disabled={busy} className="primary">Save</button><button type="button" onClick={() => setEditing(null)}>Cancel</button></div>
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
        <thead><tr><th>Team member</th><th>Company role</th><th>Clinical access</th><th /></tr></thead>
        <tbody>
          {(overview.team || []).map((m: any) => {
            const boss = m.role === 'owner' || m.role === 'admin';
            return (
              <tr key={m.user_id}>
                <td>{m.email}</td>
                <td>{m.role}</td>
                <td>{boss ? 'Full (owner or admin)' : m.granted ? (m.can_write ? 'Read and write' : 'Read only') : <span className="muted">None</span>}
                  {m.granted_at && !boss && <div className="muted">Since {dateText(m.granted_at)}</div>}</td>
                <td className="row-actions">
                  {!boss && <>
                    {(!m.granted || !m.can_write) && m.role !== 'viewer' && <button disabled={busy} onClick={() => change(() => clinic('grant', { p_user: m.user_id, p_can_write: true }), 'Access given')}>Give read and write</button>}
                    {(!m.granted || m.can_write) && <button disabled={busy} onClick={() => change(() => clinic('grant', { p_user: m.user_id, p_can_write: false }), 'Access set to read only')}>Read only</button>}
                    {m.granted && <button disabled={busy} className="danger" onClick={() => window.confirm(`Remove clinical access for ${m.email}?`) && change(() => clinic('revoke', { p_user: m.user_id }), 'Access removed')}>Remove</button>}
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
  useEffect(() => { clinic<any[]>('access_log_list', { p_patient: null }).then(setRows).catch((err) => toast.error(err.message)); }, []);
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>When</th><th>Who</th><th>What</th><th>Patient</th><th>Detail</th></tr></thead>
        <tbody>
          {rows && rows.length === 0 && <tr><td colSpan={5}><EmptyState compact icon="governance" title="Nothing logged yet" line="Every time someone opens or changes a patient record it shows here." /></td></tr>}
          {rows?.map((a, i) => (
            <tr key={i}>
              <td>{dateTimeText(a.at)}</td><td>{a.email || '—'}</td><td>{a.action}</td>
              <td>{a.patient_id ? <Link href={`/saas/scheduler/patient?id=${a.patient_id}`}>{a.patient_name || 'Patient'}</Link> : '—'}</td>
              <td className="wrap">{a.detail || ''}</td>
            </tr>
          ))}
        </tbody>
      </table>
      <p className="muted">The latest 300 entries.</p>
    </div>
  );
}

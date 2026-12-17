import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';

export default function FieldCertificates() {
  return <AppShell><CertificatesApp /></AppShell>;
}

const STATE: Record<string, [string, string]> = { valid: ['active', 'Valid'], expiring: ['waiting', 'Expiring soon'], expired: ['overdue', 'Expired'] };

// Technicians' certificates (Gas Safe, electrical, working at height…) with expiry dates.
// Job types can require them; someone without a valid one cannot be booked on that job.
function CertificatesApp() {
  const manager = !!useAccount()?.isManager;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any | null>(null);
  const [typeEditing, setTypeEditing] = useState<any | null>(null);

  const load = async () => {
    try {
      setData(await rpc('field', 'list_certificates'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const all = useMemo(() => (data?.technicians || []).flatMap((t: any) => t.certificates), [data]);
  const count = (state: string) => all.filter((c: any) => c.state === state).length;
  const needing = (data?.job_types || []).filter((jt: any) => jt.required_certs?.length);

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Certificates</h1>
          <p className="muted">Who is qualified for what, and until when. Jobs that need a certificate can only be booked with someone who holds a valid one.</p>
        </div>
        {manager && data?.technicians?.length > 0 && <button className="primary" onClick={() => setEditing({})}><Icon name="plus" size={16} /> Add certificate</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {data && all.length > 0 && (
        <div className={s.tiles}>
          <Stat label="Valid" value={<span className={s.num}>{count('valid')}</span>} note="Certificates in date" tone="good" />
          <Stat label="Expiring soon" value={<span className={s.num}>{count('expiring')}</span>} note="In the next 30 days" tone={count('expiring') ? 'warn' : undefined} />
          <Stat label="Expired" value={<span className={s.num}>{count('expired')}</span>} note={count('expired') ? 'These people cannot be booked on jobs that need them' : 'Nothing out of date'} tone={count('expired') ? 'bad' : 'good'} />
        </div>
      )}

      {!data ? (error ? null : <SkeletonTable rows={3} columns={4} />) : data.technicians.length === 0 ? (
        <div className="card"><EmptyState icon="users" title="No technicians yet" line="Add your technicians in Field settings, then record their certificates here." /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Technician</th><th>Certificate</th><th className={s.hidePhone}>Number</th><th>Expires</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {data.technicians.map((t: any) => (t.certificates.length === 0 ? (
                <tr key={t.id}>
                  <td><strong>{t.name}</strong>{!t.active && <span className="badge" style={{ marginLeft: 6 }}>Inactive</span>}</td>
                  <td colSpan={3} className="muted">No certificates recorded</td>
                  <td className={s.rowActions}>{manager && <button className="small" onClick={() => setEditing({ technician_id: t.id })}>Add</button>}</td>
                </tr>
              ) : t.certificates.map((c: any, i: number) => {
                const [tone, label] = STATE[c.state] || ['', c.state];
                return (
                  <tr key={c.id}>
                    <td>{i === 0 ? <strong>{t.name}</strong> : <span className="sr-only">{t.name}</span>}</td>
                    <td>{c.name}{c.issued_by && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{c.issued_by}</div>}</td>
                    <td className={s.hidePhone}>{c.number || <span className="muted">—</span>}</td>
                    <td>{c.expires_on ? formatDate(c.expires_on) : <span className="muted">Never</span>}<div><span className={`badge ${tone}`}>{label}</span></div></td>
                    <td className={s.rowActions}>{manager && <button className="small ghost" onClick={() => setEditing(c)} aria-label={`Edit ${c.name} for ${t.name}`}>Edit</button>}</td>
                  </tr>
                );
              })))}
            </tbody>
          </table>
        </div>
      )}

      {data && data.job_types.length > 0 && (
        <section className="card" aria-labelledby="needs-head" style={{ display: 'grid', gap: 10 }}>
          <h2 id="needs-head" style={{ margin: 0, fontSize: 'var(--text-lg)' }}>Which jobs need a certificate</h2>
          <p className="muted" style={{ margin: 0 }}>New jobs of these types take the certificates below. {needing.length === 0 && 'None yet.'}</p>
          <div className={s.list}>
            {data.job_types.map((jt: any) => (
              <div key={jt.id} className={s.cell} style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8, padding: '8px 0' }}>
                <span><strong>{jt.name}</strong> <span className="muted">{jt.required_certs?.length ? `needs ${jt.required_certs.join(', ')}` : 'no certificate needed'}</span></span>
                {manager && <button className="small ghost" onClick={() => setTypeEditing(jt)}>Change</button>}
              </div>
            ))}
          </div>
        </section>
      )}

      {editing && <CertificateForm cert={editing} technicians={data.technicians} names={data.names} onClose={() => setEditing(null)} onSaved={load} />}
      {typeEditing && <JobTypeCertsForm jobType={typeEditing} names={data.names} onClose={() => setTypeEditing(null)} onSaved={load} />}
    </div>
  );
}

function CertificateForm({ cert, technicians, names, onClose, onSaved }: { cert: any; technicians: any[]; names: string[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({
    technician_id: cert.technician_id || technicians[0]?.id || '', name: cert.name || '', number: cert.number || '',
    issued_by: cert.issued_by || '', issued_on: cert.issued_on || '', expires_on: cert.expires_on || '', notes: cert.notes || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('field', 'save_certificate', { p_id: cert.id || null, p_data: form });
        toast.success(cert.id ? 'Certificate saved' : 'Certificate added', { detail: form.name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const remove = () => run(async () => {
    if (!window.confirm(`Delete the ${cert.name} certificate? Jobs that need it can no longer be booked with this person.`)) return;
    try {
      await rpc('field', 'delete_certificate', { p_id: cert.id });
      toast.success('Certificate deleted');
      await onSaved();
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <Modal title={cert.id ? 'Edit certificate' : 'Add certificate'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Technician
            <select required value={form.technician_id} onChange={(e) => set('technician_id', e.target.value)}>
              {technicians.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
            </select>
          </label>
          <label>Certificate<input required maxLength={80} list="cert-names" value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="For example: Gas Safe" /></label>
          <datalist id="cert-names">{names.map((n) => <option key={n} value={n} />)}</datalist>
          <label>Number<input maxLength={80} value={form.number} onChange={(e) => set('number', e.target.value)} /></label>
          <label>Issued by<input maxLength={120} value={form.issued_by} onChange={(e) => set('issued_by', e.target.value)} /></label>
          <label>Issued on<input type="date" value={form.issued_on} onChange={(e) => set('issued_on', e.target.value)} /></label>
          <label>Expires on<input type="date" value={form.expires_on} onChange={(e) => set('expires_on', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={2} maxLength={1000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        </div>
        <p className="muted">Leave the expiry empty if it never expires. Owners and admins are told 30 days before it does.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
          {cert.id && <button type="button" className="ghost danger" onClick={remove} disabled={busy}>Delete</button>}
        </div>
      </form>
    </Modal>
  );
}

function JobTypeCertsForm({ jobType, names, onClose, onSaved }: { jobType: any; names: string[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [value, setValue] = useState((jobType.required_certs || []).join(', '));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const certs = value.split(',').map((x: string) => x.trim()).filter(Boolean);
        await rpc('field', 'save_job_type_certs', { p_type: jobType.id, p_certs: certs });
        toast.success('Saved', { detail: certs.length ? `${jobType.name} needs ${certs.join(', ')}` : `${jobType.name} needs no certificate` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Certificates for ${jobType.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Certificates needed<input value={value} onChange={(e) => setValue(e.target.value)} placeholder="Separate with commas, for example: Gas Safe, Working at height" /></label>
        {names.length > 0 && <p className="muted">Already in use: {names.join(', ')}</p>}
        <p className="muted">Applies to new jobs of this type. Jobs already created keep what they had.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

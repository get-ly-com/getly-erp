import { FormEvent, useEffect, useMemo, useState } from 'react';
import { useRouter } from 'next/router';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Staff documents and right to work: passports, IDs, visas, work permits, right-to-work checks, licences and contracts,
// with expiry dates, who checked them and how, and follow-up checks. HR managers see everyone; everyone else sees and
// uploads their own, which wait for HR to verify. Files sit in the private hr-documents bucket like profile documents.
export default function StaffDocuments() {
  return <AppShell><DocumentsApp /></AppShell>;
}

type Tab = 'list' | 'people' | 'mine';
type Filter = 'all' | 'expiring' | 'expired' | 'checks' | 'pending' | 'verified' | 'rejected';

const BUCKET = 'hr-documents';
const MAX_BYTES = 5 * 1024 * 1024;
const FILE_TYPES: Record<string, string> = {
  pdf: 'application/pdf', jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png',
  doc: 'application/msword', docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
};

const TYPES: Record<string, string> = {
  passport: 'Passport',
  national_id: 'National ID or Emirates ID',
  visa: 'Visa or residence permit',
  work_permit: 'Work permit or labour card',
  right_to_work: 'Right-to-work check (UK share code)',
  driving_licence: 'Driving licence',
  professional_licence: 'Professional licence',
  contract: 'Employment contract',
  other: 'Other',
};
const SHORT_TYPES: Record<string, string> = {
  passport: 'Passport', national_id: 'National ID', visa: 'Visa', work_permit: 'Work permit', right_to_work: 'Right to work',
  driving_licence: 'Driving licence', professional_licence: 'Licence', contract: 'Contract', other: 'Other',
};
const METHODS: Record<string, string> = {
  original_seen: 'Original seen',
  online_check: 'Online check (share code)',
  employer_checking_service: 'Employer checking service',
};
const STATUS: Record<string, { label: string; badge: string }> = {
  pending: { label: 'To check', badge: 'waiting' },
  verified: { label: 'Verified', badge: 'active' },
  rejected: { label: 'Rejected', badge: 'overdue' },
};
const FILTERS: Record<Filter, string> = {
  all: 'All current', expiring: 'Expiring in 90 days', expired: 'Expired', checks: 'Checks due', pending: 'To check',
  verified: 'Verified', rejected: 'Rejected',
};

const extensionOf = (name: string) => (name.includes('.') ? name.split('.').pop()!.toLowerCase() : '');
const safeFileName = (name: string) =>
  name.normalize('NFKD').replace(/[^A-Za-z0-9._-]+/g, '-').replace(/-+/g, '-').replace(/^[-.]+/, '').slice(-100) || 'file';
const fileSize = (bytes: number) => (bytes >= 1024 * 1024 ? `${(bytes / 1024 / 1024).toFixed(1)} MB` : `${Math.max(1, Math.round(bytes / 1024))} KB`);
const docName = (d: any) => d.title || TYPES[d.doc_type] || 'Document';

function ExpiryCell({ d }: { d: any }) {
  if (!d.expires_on) return <span className="muted">No expiry</span>;
  const days = Number(d.days_left);
  return (
    <>
      {formatDate(d.expires_on)}
      {d.current && d.expiry_state === 'expired' && <span className="badge overdue" style={{ marginLeft: 6 }}>Expired</span>}
      {d.current && d.expiry_state === 'soon' && <span className="badge overdue" style={{ marginLeft: 6 }}>{days === 0 ? 'Today' : `${days} days`}</span>}
      {d.current && d.expiry_state === 'due' && <span className="badge pending" style={{ marginLeft: 6 }}>{days} days</span>}
      {!d.current && <span className="badge archived" style={{ marginLeft: 6 }}>Replaced</span>}
    </>
  );
}

function DocumentsApp() {
  const router = useRouter();
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab | null>(null);
  const [filter, setFilter] = useState<Filter>('all');
  const [type, setType] = useState('');
  const [q, setQ] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const result = await rpc('hr', 'staff_documents_overview');
      setData(result);
      setTab((t) => t || (result.role === 'admin' ? 'list' : 'mine'));
      setError('');
      return result;
    } catch (err: any) {
      setError(err.message);
      return null;
    }
  };
  useEffect(() => { load(); }, []);

  // Open a document from a bell link (?doc=)
  useEffect(() => {
    const id = router.query.doc;
    if (!data || typeof id !== 'string') return;
    const found = (data.documents || []).find((d: any) => d.id === id);
    if (found) setEditing(found);
  }, [data, router.query.doc]);

  const closeDrawer = () => {
    setEditing(null);
    if (router.query.doc) router.replace('/dashboard/hr/documents', undefined, { shallow: true });
  };

  const admin = data?.role === 'admin';
  const docs: any[] = data?.documents || [];
  const people: any[] = data?.people || [];
  const mine = docs.filter((d) => d.is_mine);
  const needle = q.trim().toLowerCase();

  const listed = useMemo(() => docs.filter((d) => {
    if (type && d.doc_type !== type) return false;
    if (needle && !`${d.employee} ${docName(d)} ${d.issuing_country || ''} ${d.number_masked || ''}`.toLowerCase().includes(needle)) return false;
    const live = d.current && !d.employee_left;
    switch (filter) {
      case 'expiring': return live && d.expires_on && Number(d.days_left) >= 0 && Number(d.days_left) <= 90;
      case 'expired': return live && d.expiry_state === 'expired';
      case 'checks': return live && d.follow_up_due;
      case 'pending': return d.status === 'pending';
      case 'verified': return d.status === 'verified';
      case 'rejected': return d.status === 'rejected';
      default: return d.current;
    }
  }), [docs, filter, type, needle]);

  const byPerson = useMemo(() => people.filter((p) => !needle || `${p.name} ${p.job_title || ''}`.toLowerCase().includes(needle)).map((p) => {
    const own = docs.filter((d) => d.employee_id === p.id && d.current);
    const next = own.filter((d) => d.expires_on).sort((a, b) => a.expires_on.localeCompare(b.expires_on))[0];
    return { ...p, docs: own, next, pending: own.filter((d) => d.status === 'pending').length };
  }), [people, docs, needle]);

  const save = (form: any, file: File | null, original: any) => run(async () => {
    const supabase = getSupabase();
    let uploaded = '';
    try {
      const payload: any = { ...form };
      if (file) {
        const tenant = await currentTenantId();
        const employee = original?.employee_id || form.employee_id || data.me;
        if (!employee) throw new Error('Choose the employee first.');
        uploaded = `${tenant}/${employee}/staff-documents/${crypto.randomUUID()}-${safeFileName(file.name)}`;
        const { error: upErr } = await supabase.storage.from(BUCKET).upload(uploaded, file, { upsert: false, contentType: FILE_TYPES[extensionOf(file.name)] });
        if (upErr) { uploaded = ''; throw new Error('The file could not be uploaded. Check it is a PDF, JPEG, PNG or Word file up to 5 MB and try again.'); }
        Object.assign(payload, { storage_path: uploaded, file_name: file.name.slice(0, 200), size_bytes: file.size, mime_type: FILE_TYPES[extensionOf(file.name)] });
      }
      const result = await rpc('hr', 'staff_document_save', { p_id: original?.id || null, p_data: payload });
      if (result?.old_path) await supabase.storage.from(BUCKET).remove([result.old_path]).catch(() => null);
      (result?.warnings || []).forEach((w: string) => toast.info(w));
      toast.success(original?.id ? 'Document saved' : admin ? 'Document added' : 'Sent to HR to check', { detail: TYPES[payload.doc_type] });
      closeDrawer();
      await load();
      return true;
    } catch (err: any) {
      // Don't leave a file behind that no record points to
      if (uploaded) await supabase.storage.from(BUCKET).remove([uploaded]).catch(() => null);
      toast.error('That did not go through', { detail: err.message });
      return false;
    }
  });

  const remove = async (d: any) => {
    if (!(await confirmDialog(`Delete ${docName(d)} for ${d.employee}? The file is deleted too. This cannot be undone.`))) return;
    run(async () => {
      try {
        const result = await rpc('hr', 'staff_document_delete', { p_id: d.id });
        if (result?.storage_path) await getSupabase().storage.from(BUCKET).remove([result.storage_path]).catch(() => null);
        toast.success('Document deleted', { detail: docName(d) });
        closeDrawer();
        await load();
      } catch (err: any) {
        toast.error('That did not go through', { detail: err.message });
      }
    });
  };

  const download = async (d: any) => {
    const ext = extensionOf(d.storage_path || '');
    const name = d.file_name && extensionOf(d.file_name) === ext ? d.file_name : `${docName(d)}.${ext}`;
    const { data: signed, error: urlErr } = await getSupabase().storage.from(BUCKET).createSignedUrl(d.storage_path, 60, { download: name });
    if (urlErr || !signed?.signedUrl) { toast.error('That file could not be opened', { detail: 'Please try again.' }); return; }
    window.location.assign(signed.signedUrl);
  };

  const toggleAlerts = (on: boolean) => run(async () => {
    try {
      await rpc('hr', 'staff_document_settings_save', { p_data: { expiry_alerts: on } });
      toast.success(on ? 'Expiry alerts are on' : 'Expiry alerts are off');
      await load();
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
    }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Staff documents</h1>
        <p className="muted">Passports, IDs, visas, work permits and right-to-work checks, when they expire, and who checked them.</p>
      </div>
      {data && (admin || data.me) && (
        <div className="row-actions">
          <button className="primary always" onClick={() => setEditing({ doc_type: 'passport', employee_id: admin ? '' : data.me })}>
            <Icon name="plus" size={15} /> {admin ? 'Add document' : 'Upload a document'}
          </button>
        </div>
      )}
    </div>
  );

  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="Staff documents didn’t load" message={error} onRetry={load} /> : <><SkeletonStats count={4} /><SkeletonTable rows={5} columns={5} /></>}</div>;

  const stats = data.stats;
  const tabs: [Tab, string][] = admin
    ? [['list', 'Documents'], ['people', 'By employee'], ...(data.me ? [['mine', 'My documents'] as [Tab, string]] : [])]
    : [['mine', 'My documents']];
  const pick = (f: Filter) => { setTab('list'); setFilter(f); };

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={load} />}

      {admin && stats && (
        <div className="stats">
          <button type="button" className="card" style={{ textAlign: 'left' }} onClick={() => pick('expiring')}>
            <div className="stat-label">Expiring in 90 days</div>
            <div className="stat-value" style={stats.expiring_30 ? { color: 'var(--warn)' } : undefined}>{stats.expiring_90}</div>
            <div className="muted">{stats.expiring_30} within 30 days</div>
          </button>
          <button type="button" className="card" style={{ textAlign: 'left' }} onClick={() => pick('expired')}>
            <div className="stat-label">Expired</div>
            <div className="stat-value" style={stats.expired ? { color: 'var(--bad)' } : undefined}>{stats.expired}</div>
            <div className="muted">Current documents for active staff</div>
          </button>
          <button type="button" className="card" style={{ textAlign: 'left' }} onClick={() => { setTab('people'); }}>
            <div className="stat-label">Missing right-to-work check</div>
            <div className="stat-value" style={stats.missing_rtw ? { color: 'var(--bad)' } : undefined}>{stats.missing_rtw}</div>
            <div className="muted">Active staff with no check, visa or permit</div>
          </button>
          <button type="button" className="card" style={{ textAlign: 'left' }} onClick={() => pick('checks')}>
            <div className="stat-label">Checks due</div>
            <div className="stat-value" style={stats.checks_overdue ? { color: 'var(--bad)' } : undefined}>{stats.checks_due}</div>
            <div className="muted">{stats.checks_overdue ? `${stats.checks_overdue} overdue` : 'Follow-up checks in 30 days'}</div>
          </button>
        </div>
      )}

      {admin && stats?.pending > 0 && (
        <p className="notice" role="status">
          {stats.pending} {stats.pending === 1 ? 'document is' : 'documents are'} waiting for you to check. <button type="button" className="link" onClick={() => pick('pending')}>Show them</button>
        </p>
      )}

      {tabs.length > 1 && (
        <div className="tabs" role="tablist">
          {tabs.map(([key, label]) => (
            <button key={key} role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
          ))}
        </div>
      )}

      {admin && tab !== 'mine' && (
        <div className="row-actions" style={{ flexWrap: 'wrap' }}>
          <input type="search" aria-label="Search" placeholder={tab === 'people' ? 'Search people' : 'Search person, document or country'} value={q} onChange={(e) => setQ(e.target.value)} style={{ maxWidth: 320 }} />
          {tab === 'list' && (
            <>
              <select aria-label="Show" value={filter} onChange={(e) => setFilter(e.target.value as Filter)}>
                {Object.entries(FILTERS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
              <select aria-label="Document type" value={type} onChange={(e) => setType(e.target.value)}>
                <option value="">All types</option>
                {Object.entries(TYPES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </>
          )}
        </div>
      )}

      {tab === 'list' && admin && (
        listed.length === 0 ? (
          <div className="card">
            {docs.length === 0
              ? <EmptyState icon="docs" title="No staff documents yet" line="Add passports, visas, work permits and right-to-work checks. You get a bell 90, 30 and 7 days before each one expires."
                  action={{ label: 'Add document', onClick: () => setEditing({ doc_type: 'passport', employee_id: '' }) }} />
              : <EmptyState compact icon="docs" title="Nothing matches" line="Try another filter or type." />}
          </div>
        ) : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Person</th><th>Document</th><th>Number</th><th>Expires</th><th>Checked</th><th /></tr></thead>
              <tbody>
                {listed.map((d) => (
                  <tr key={d.id}>
                    <td className="wrap"><b>{d.employee}</b>{d.job_title && <div className="muted small">{d.job_title}</div>}{d.employee_left && <span className="badge archived">Has left</span>}</td>
                    <td className="wrap">{docName(d)}<div className="muted small">{[d.title ? SHORT_TYPES[d.doc_type] : '', d.issuing_country].filter(Boolean).join(' · ')}</div></td>
                    <td className="tabular">{d.number_masked || <span className="muted">None</span>}</td>
                    <td><ExpiryCell d={d} />{d.follow_up_on && <div className={`small ${d.follow_up_due ? '' : 'muted'}`}>Re-check {formatDate(d.follow_up_on)}{d.follow_up_due && <span className="badge pending" style={{ marginLeft: 6 }}>Due</span>}</div>}</td>
                    <td className="wrap">
                      <span className={`badge ${STATUS[d.status]?.badge}`}>{STATUS[d.status]?.label}</span>
                      {d.status === 'verified' && <div className="muted small">{METHODS[d.verification_method]}, {formatDate(d.verified_on)}</div>}
                      {d.self_uploaded && d.status === 'pending' && <div className="muted small">Uploaded by {d.employee}</div>}
                    </td>
                    <td className="row-actions">
                      {d.storage_path && <button className="small" disabled={busy} onClick={() => download(d)}>File</button>}
                      <button className="small primary" disabled={busy} onClick={() => setEditing(d)}>{d.status === 'pending' ? 'Check' : 'Edit'}</button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )
      )}

      {tab === 'people' && admin && (
        byPerson.length === 0 ? <div className="card"><EmptyState compact icon="hr" title="No staff yet" line="Add people in HR first." /></div> : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Person</th><th>Right to work</th><th>Documents</th><th>Next expiry</th><th /></tr></thead>
              <tbody>
                {byPerson.map((p) => (
                  <tr key={p.id}>
                    <td className="wrap"><b>{p.name}</b>{p.job_title && <div className="muted small">{p.job_title}</div>}{!p.active && <span className="badge archived">Has left</span>}</td>
                    <td>{p.has_rtw ? <span className="badge active">On file</span> : p.active ? <span className="badge overdue">Missing</span> : <span className="muted">None</span>}</td>
                    <td className="wrap">
                      {p.docs.length === 0 ? <span className="muted">None</span> : p.docs.map((d: any) => (
                        <button key={d.id} type="button" className="chip" style={{ marginRight: 4, marginBottom: 4 }} onClick={() => setEditing(d)}>
                          {SHORT_TYPES[d.doc_type]}{d.status === 'pending' ? ' (to check)' : ''}{d.expiry_state === 'expired' ? ' (expired)' : ''}
                        </button>
                      ))}
                    </td>
                    <td>{p.next ? <ExpiryCell d={p.next} /> : <span className="muted">None</span>}</td>
                    <td className="row-actions"><button className="small" disabled={busy} onClick={() => setEditing({ doc_type: p.has_rtw ? 'passport' : 'right_to_work', employee_id: p.id })}>Add</button></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )
      )}

      {tab === 'mine' && (
        !data.me ? (
          <div className="card"><EmptyState icon="docs" title="You do not have an employee record here" line="Ask HR to add you, then you can upload your passport, visa or right-to-work check here." /></div>
        ) : mine.length === 0 ? (
          <div className="card"><EmptyState icon="docs" title="No documents yet" line="Upload your passport, ID, visa or right-to-work share code. HR checks it and lets you know when it needs renewing."
            action={{ label: 'Upload a document', onClick: () => setEditing({ doc_type: 'passport', employee_id: data.me }) }} /></div>
        ) : (
          <div className="card table-wrap">
            <h2 style={{ marginTop: 0 }}>My documents</h2>
            <table>
              <thead><tr><th>Document</th><th>Number</th><th>Expires</th><th>Status</th><th /></tr></thead>
              <tbody>
                {mine.map((d) => (
                  <tr key={d.id}>
                    <td className="wrap"><b>{docName(d)}</b>{d.issuing_country && <div className="muted small">{d.issuing_country}</div>}</td>
                    <td className="tabular">{d.number_masked || <span className="muted">None</span>}</td>
                    <td><ExpiryCell d={d} /></td>
                    <td className="wrap"><span className={`badge ${STATUS[d.status]?.badge}`}>{d.status === 'pending' ? 'With HR to check' : STATUS[d.status]?.label}</span>
                      {d.status === 'verified' && <div className="muted small">Checked {formatDate(d.verified_on)}</div>}</td>
                    <td className="row-actions">
                      {d.storage_path && <button className="small" disabled={busy} onClick={() => download(d)}>File</button>}
                      {(admin || d.can_edit) && <button className="small" disabled={busy} onClick={() => setEditing(d)}>Edit</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
            <p className="muted small">Numbers are shown with only the last 4 characters. Once HR has checked a document only HR can change it.</p>
          </div>
        )
      )}

      {admin && tab !== 'mine' && data.settings && (
        <div className="card">
          <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
            <input type="checkbox" checked={!!data.settings.expiry_alerts} disabled={busy} onChange={(e) => toggleAlerts(e.target.checked)} />
            <span><b>Expiry alerts</b> <span className="muted">Owners and admins get a bell 90, 30 and 7 days before a document expires, on the day it expires, and when a follow-up check is due.</span></span>
          </label>
        </div>
      )}

      {editing && <DocDrawer doc={editing} data={data} busy={busy} onClose={closeDrawer}
        onSave={(form, file) => save(form, file, editing.id ? editing : null)}
        onDelete={editing.id && editing.can_delete ? () => remove(editing) : undefined}
        onDownload={editing.storage_path ? () => download(editing) : undefined} />}
    </div>
  );
}

function DocDrawer({ doc, data, busy, onClose, onSave, onDelete, onDownload }: {
  doc: any; data: any; busy: boolean; onClose: () => void; onSave: (form: any, file: File | null) => void; onDelete?: () => void; onDownload?: () => void;
}) {
  const admin = data.role === 'admin';
  const readOnly = !!doc.id && !doc.can_edit;
  const [form, setForm] = useState<any>({
    employee_id: doc.employee_id || '', doc_type: doc.doc_type || 'passport', title: doc.title || '', issuing_country: doc.issuing_country || '',
    issued_on: doc.issued_on || '', expires_on: doc.expires_on || '', status: doc.status || (admin ? 'verified' : 'pending'),
    verified_on: doc.verified_on || data.today, verification_method: doc.verification_method || '', follow_up_on: doc.follow_up_on || '', notes: doc.notes || '',
  });
  // The number is only sent when it is typed or revealed, so a masked number is never saved over the real one
  const [number, setNumber] = useState('');
  const [numberTouched, setNumberTouched] = useState(!doc.id);
  const [file, setFile] = useState<File | null>(null);
  const [fileError, setFileError] = useState('');
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const people = (data.people || []).filter((p: any) => p.active || p.id === doc.employee_id);

  const reveal = async () => {
    try {
      const full = await rpc('hr', 'staff_document_reveal', { p_id: doc.id });
      setNumber(full || '');
      setNumberTouched(true);
    } catch (err: any) {
      toast.error('The number could not be shown', { detail: err.message });
    }
  };

  const choose = (chosen: File | null) => {
    setFileError('');
    setFile(null);
    if (!chosen) return;
    if (!FILE_TYPES[extensionOf(chosen.name)]) { setFileError('Choose a PDF, JPEG, PNG or Word file.'); return; }
    if (chosen.size > MAX_BYTES) { setFileError(`That file is ${fileSize(chosen.size)}. Files can be up to 5 MB.`); return; }
    if (chosen.size === 0) { setFileError('That file is empty.'); return; }
    setFile(chosen);
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!admin && !doc.storage_path && !file) { setFileError('Attach a photo or scan so HR can check it.'); return; }
    const payload: any = { ...form, title: form.title.trim(), issuing_country: form.issuing_country.trim(), notes: form.notes.trim() };
    if (numberTouched) payload.doc_number = number.trim();
    if (!admin) { delete payload.status; delete payload.verified_on; delete payload.verification_method; delete payload.follow_up_on; }
    if (admin && payload.status !== 'verified') payload.verification_method = '';
    onSave(payload, file);
  };

  const timeLimitedRtw = form.doc_type === 'right_to_work' && form.expires_on;

  return (
    <Drawer open title={doc.id ? docName(doc) : admin ? 'Add document' : 'Upload a document'}
      subtitle={doc.id ? doc.employee : admin ? 'A passport, visa, permit, licence or right-to-work check' : 'HR checks it and marks it verified'}
      onClose={onClose}
      footer={<>
        {onDelete && <button type="button" className="danger" disabled={busy} onClick={onDelete}>Delete</button>}
        <button type="button" onClick={onClose}>{readOnly ? 'Close' : 'Cancel'}</button>
        {!readOnly && <button className="primary" form="staff-doc" disabled={busy || (admin && !form.employee_id)}>{busy ? 'Saving…' : doc.id ? 'Save' : admin ? 'Add document' : 'Send to HR'}</button>}
      </>}>
      {readOnly && <p className="notice" role="status">HR has checked this document, so only HR can change it. Upload a new one if it has been renewed.</p>}
      <form id="staff-doc" className="form-grid" onSubmit={submit}>
        <fieldset disabled={readOnly} style={{ display: 'contents' }}>
          {admin && !doc.id && (
            <label style={{ gridColumn: '1 / -1' }}>Employee
              <select required value={form.employee_id} onChange={(e) => set({ employee_id: e.target.value })}>
                <option value="">Choose a person</option>
                {people.map((p: any) => <option key={p.id} value={p.id}>{p.name}{p.job_title ? `, ${p.job_title}` : ''}{p.has_rtw ? '' : ' (no right-to-work check)'}</option>)}
              </select>
            </label>
          )}
          <label style={{ gridColumn: '1 / -1' }}>Document type
            <select value={form.doc_type} onChange={(e) => set({ doc_type: e.target.value })}>
              {Object.entries(TYPES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>{form.doc_type === 'other' ? 'Name' : 'Name (optional)'}
            <input maxLength={200} required={form.doc_type === 'other'} placeholder={form.doc_type === 'professional_licence' ? 'Gas Safe registration' : form.doc_type === 'visa' ? 'UAE residence visa' : ''}
              value={form.title} onChange={(e) => set({ title: e.target.value })} />
          </label>
          <label>{form.doc_type === 'right_to_work' ? 'Share code or reference' : 'Document number'}
            <input maxLength={100} autoComplete="off" spellCheck={false}
              placeholder={!numberTouched && doc.has_number ? doc.number_masked : form.doc_type === 'right_to_work' ? 'W12 345 678' : ''}
              value={number} onChange={(e) => { setNumber(e.target.value); setNumberTouched(true); }} />
            {doc.id && doc.has_number && !numberTouched && (
              admin ? <button type="button" className="link small" onClick={reveal}>Show full number</button>
                : <span className="muted small">Leave blank to keep the number on file</span>
            )}
          </label>
          <label>Issuing country<input maxLength={80} placeholder="United Kingdom" value={form.issuing_country} onChange={(e) => set({ issuing_country: e.target.value })} /></label>
          <label>Issued on<input type="date" max={data.today} value={form.issued_on} onChange={(e) => set({ issued_on: e.target.value })} /></label>
          <label>Expires on<input type="date" min={form.issued_on || undefined} value={form.expires_on} onChange={(e) => set({ expires_on: e.target.value })} />
            {form.doc_type === 'right_to_work' && <span className="muted small">Leave blank for a permanent right to work</span>}
          </label>

          <div style={{ gridColumn: '1 / -1' }}>
            <label>File
              <input type="file" accept=".pdf,.jpg,.jpeg,.png,.doc,.docx" onChange={(e) => choose(e.target.files?.[0] || null)} />
            </label>
            {doc.storage_path && !file && (
              <div className="muted small" style={{ marginTop: 4 }}>
                On file: {doc.file_name || 'document'}{doc.size_bytes ? ` (${fileSize(Number(doc.size_bytes))})` : ''}
                {onDownload && <> · <button type="button" className="link small" onClick={onDownload}>Download</button></>}
                {!readOnly && ' · Choose a new file to replace it'}
              </div>
            )}
            {fileError && <div className="small" style={{ color: 'var(--bad)', marginTop: 4 }}>{fileError}</div>}
            <div className="muted small" style={{ marginTop: 4 }}>PDF, JPEG, PNG or Word, up to 5 MB. Private to HR and this person.</div>
          </div>

          {admin && (
            <>
              <label>Status
                <select value={form.status} onChange={(e) => set({ status: e.target.value })}>
                  <option value="pending">To check</option>
                  <option value="verified">Verified</option>
                  <option value="rejected">Rejected</option>
                </select>
              </label>
              {form.status === 'verified' && (
                <>
                  <label>Verified on<input type="date" required max={data.today} value={form.verified_on} onChange={(e) => set({ verified_on: e.target.value })} /></label>
                  <label style={{ gridColumn: '1 / -1' }}>How it was checked
                    <select required value={form.verification_method} onChange={(e) => set({ verification_method: e.target.value })}>
                      <option value="">Choose</option>
                      {Object.entries(METHODS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                    </select>
                    {doc.status === 'verified' && doc.verified_by && <span className="muted small">Verified by {doc.verified_by}</span>}
                  </label>
                </>
              )}
              <label style={{ gridColumn: '1 / -1' }}>Follow-up check
                <input type="date" value={form.follow_up_on} max={form.expires_on || undefined} onChange={(e) => set({ follow_up_on: e.target.value })} />
                <span className="muted small">{timeLimitedRtw ? 'This right to work is time-limited. Check again before it ends.' : 'Optional. You get a bell 30 days before and on the day.'}</span>
              </label>
            </>
          )}
          {!admin && doc.follow_up_on && <p className="muted small" style={{ gridColumn: '1 / -1' }}>HR will check this again on {formatDate(doc.follow_up_on)}.</p>}

          <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={3} maxLength={4000} value={form.notes} onChange={(e) => set({ notes: e.target.value })}
            placeholder={admin ? 'Limited to 20 hours a week in term time' : 'Anything HR should know'} /></label>
          {doc.id && <p className="muted small" style={{ gridColumn: '1 / -1' }}>Added {formatDate(doc.created_at)}{doc.uploaded_by ? ` by ${doc.uploaded_by}` : ''}.</p>}
        </fieldset>
      </form>
    </Drawer>
  );
}

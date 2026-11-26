import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Personal details (migration 882). Private to HR and the person: read and changed only through the hr.personal_* RPCs.
// Staff send change requests from My details; HR approves them, or edits directly from the employee page.

export const FIELDS: { key: string; label: string; type?: 'date' | 'select' | 'email' | 'tel'; options?: Record<string, string>; wide?: boolean }[] = [
  { key: 'date_of_birth', label: 'Date of birth', type: 'date' },
  { key: 'gender', label: 'Gender', type: 'select', options: { female: 'Female', male: 'Male', non_binary: 'Non-binary', another: 'Another gender', prefer_not_to_say: 'Prefer not to say' } },
  { key: 'marital_status', label: 'Marital status', type: 'select', options: { single: 'Single', married: 'Married', civil_partnership: 'Civil partnership', separated: 'Separated', divorced: 'Divorced', widowed: 'Widowed', prefer_not_to_say: 'Prefer not to say' } },
  { key: 'nationality', label: 'Nationality' },
  { key: 'personal_email', label: 'Personal email', type: 'email' },
  { key: 'personal_phone', label: 'Personal phone', type: 'tel' },
  { key: 'address_line1', label: 'Address line 1', wide: true },
  { key: 'address_line2', label: 'Address line 2', wide: true },
  { key: 'city', label: 'Town or city' },
  { key: 'region', label: 'County, state or region' },
  { key: 'postcode', label: 'Postcode' },
  { key: 'country', label: 'Country' },
];
const LABEL: Record<string, string> = Object.fromEntries(FIELDS.map((f) => [f.key, f.label]));
const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

export const STATUS: Record<string, { label: string; badge: string }> = {
  pending: { label: 'Waiting for HR', badge: 'waiting' },
  approved: { label: 'Approved', badge: 'approved' },
  declined: { label: 'Declined', badge: 'overdue' },
  withdrawn: { label: 'Withdrawn', badge: 'cancelled' },
  applied: { label: 'Changed by HR', badge: 'paid' },
};

export const shown = (key: string, value: any) => {
  if (value === null || value === undefined || value === '') return '';
  const f = FIELDS.find((x) => x.key === key);
  if (f?.type === 'date') return formatDate(value);
  if (f?.options) return f.options[value] || value;
  return String(value);
};

const blankContact = () => ({ name: '', relationship: '', phone: '', alt_phone: '', email: '' });

// The record as a read-only list
export function PersonalView({ record }: { record: any }) {
  const d = record?.details || {};
  const contacts: any[] = record?.contacts || [];
  const address = [d.address_line1, d.address_line2, d.city, d.region, d.postcode, d.country].filter(Boolean).join(', ');
  const bday = record?.calendar_birthday;
  return (
    <div className="stack">
      <div className="card">
        <h2>Personal details</h2>
        <dl className="small" style={{ display: 'grid', gridTemplateColumns: 'minmax(130px, auto) 1fr', gap: '6px 12px', margin: '12px 0 0' }}>
          {['date_of_birth', 'gender', 'marital_status', 'nationality', 'personal_email', 'personal_phone'].map((k) => (
            <div key={k} style={{ display: 'contents' }}>
              <dt className="muted">{LABEL[k]}</dt>
              <dd style={{ margin: 0 }}>{shown(k, d[k]) || <span className="muted">Not given</span>}</dd>
            </div>
          ))}
          <dt className="muted">Home address</dt><dd style={{ margin: 0 }}>{address || <span className="muted">Not given</span>}</dd>
        </dl>
        {!d.date_of_birth && bday && <p className="muted small" style={{ marginBottom: 0 }}>The team calendar has a birthday of {bday.day} {MONTHS[bday.month - 1]}. Adding a date of birth here keeps the two in step.</p>}
        {record?.updated_at && <p className="muted small" style={{ marginBottom: 0 }}>Last changed {formatDate(record.updated_at)}{record.updated_by ? ` by ${record.updated_by}` : ''}</p>}
      </div>
      <div className="card">
        <h2>Emergency contacts</h2>
        {contacts.length === 0
          ? <p className="muted small">No emergency contacts yet.</p>
          : (
            <div className="table-wrap" style={{ marginTop: 12 }}>
              <table>
                <thead><tr><th>Name</th><th>Relationship</th><th>Phone</th><th>Email</th></tr></thead>
                <tbody>
                  {contacts.map((c, n) => (
                    <tr key={n}>
                      <td className="wrap"><b>{c.name}</b>{n === 0 && contacts.length > 1 && <div className="muted small">Call first</div>}</td>
                      <td>{c.relationship || <span className="muted">—</span>}</td>
                      <td className="wrap"><a href={`tel:${c.phone}`}>{c.phone}</a>{c.alt_phone && <div><a href={`tel:${c.alt_phone}`}>{c.alt_phone}</a></div>}</td>
                      <td className="wrap">{c.email ? <a href={`mailto:${c.email}`}>{c.email}</a> : <span className="muted">—</span>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
      </div>
    </div>
  );
}

// What a change request or HR edit changed, field by field
export function ChangeDiff({ change }: { change: any }) {
  const keys = Object.keys(change.changes || {});
  return (
    <div className="small">
      {keys.length > 0 && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Field</th><th>Was</th><th>Now</th></tr></thead>
            <tbody>
              {keys.map((k) => (
                <tr key={k}>
                  <td>{LABEL[k] || k}</td>
                  <td className="wrap muted">{shown(k, change.before?.[k]) || 'Blank'}</td>
                  <td className="wrap"><b>{shown(k, change.changes[k]) || 'Blank'}</b></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {change.contacts && (
        <div style={{ marginTop: keys.length ? 10 : 0 }}>
          <div className="muted">Emergency contacts</div>
          <div>{(change.contacts_before || []).length ? (change.contacts_before || []).map((c: any) => c.name).join(', ') : 'None'} <span className="muted">to</span> <b>{change.contacts.length ? change.contacts.map((c: any) => `${c.name} (${c.phone})`).join(', ') : 'None'}</b></div>
        </div>
      )}
    </div>
  );
}

export function ChangeHistory({ rows, showPerson = false }: { rows: any[]; showPerson?: boolean }) {
  if (!rows.length) return <p className="muted small">No changes yet.</p>;
  return (
    <ul style={{ listStyle: 'none', padding: 0, margin: 0, display: 'grid', gap: 12 }}>
      {rows.map((c) => (
        <li key={c.id} className="card" style={{ padding: 12 }}>
          <div className="row-actions" style={{ justifyContent: 'space-between', flexWrap: 'wrap', marginBottom: 8 }}>
            <div className="small">
              {showPerson && <b>{c.employee} </b>}
              <span className="muted">{c.kind === 'hr_edit' ? `Changed by ${c.requested_by || 'HR'}` : `Asked by ${c.requested_by || 'them'}`}, {formatDate(c.requested_at)}</span>
            </div>
            <span className={`badge ${STATUS[c.status]?.badge}`}>{STATUS[c.status]?.label}</span>
          </div>
          <ChangeDiff change={c} />
          {c.note && <p className="small" style={{ margin: '8px 0 0' }}>“{c.note}”</p>}
          {c.decided_at && c.kind === 'request' && c.status !== 'withdrawn' && (
            <p className="muted small" style={{ margin: '6px 0 0' }}>{STATUS[c.status]?.label} by {c.decided_by || 'HR'}, {formatDate(c.decided_at)}{c.decision_note ? `. ${c.decision_note}` : ''}</p>
          )}
          {c.status === 'withdrawn' && c.decision_note && <p className="muted small" style={{ margin: '6px 0 0' }}>{c.decision_note}</p>}
        </li>
      ))}
    </ul>
  );
}

// The form for a change request (staff) or a direct edit (HR). Sends every field; the server keeps only what changed.
export function PersonalForm({ record, mode, busy, onClose, onSave }: {
  record: any; mode: 'request' | 'hr'; busy: boolean; onClose: () => void; onSave: (data: any) => void;
}) {
  const start = record?.pending && mode === 'request' ? { ...record.details, ...record.pending.changes } : record?.details || {};
  const startContacts = (record?.pending?.contacts && mode === 'request' ? record.pending.contacts : record?.contacts) || [];
  const [form, setForm] = useState<any>(Object.fromEntries(FIELDS.map((f) => [f.key, start[f.key] ?? ''])));
  const [contacts, setContacts] = useState<any[]>(startContacts.length ? startContacts.map((c: any) => ({ ...blankContact(), ...c })) : [blankContact()]);
  const [note, setNote] = useState('');
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const setContact = (n: number, patch: any) => setContacts((list) => list.map((c, i) => (i === n ? { ...c, ...patch } : c)));
  const move = (n: number, by: number) => setContacts((list) => {
    const next = [...list];
    const [c] = next.splice(n, 1);
    next.splice(n + by, 0, c);
    return next;
  });
  const submit = (event: FormEvent) => {
    event.preventDefault();
    onSave({ details: form, contacts: contacts.filter((c) => Object.values(c).some((v) => String(v || '').trim())), note });
  };
  return (
    <Drawer open width={620} title={mode === 'hr' ? `Edit personal details: ${record?.name || ''}` : 'Change my details'}
      subtitle={mode === 'hr' ? 'Saved straight away and kept in the history' : 'HR checks the change before it is saved'}
      onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" form="personal-form" disabled={busy}>{mode === 'hr' ? 'Save' : 'Send to HR'}</button>
      </>}>
      <form id="personal-form" className="form-grid" onSubmit={submit}>
        {mode === 'request' && record?.pending && <p className="small" style={{ gridColumn: '1 / -1', margin: 0 }}>You already have a request waiting. Sending this one replaces it.</p>}
        {FIELDS.map((f) => (
          <label key={f.key} style={f.wide ? { gridColumn: '1 / -1' } : undefined}>{f.label}
            {f.type === 'select'
              ? (
                <select value={form[f.key]} onChange={(e) => set({ [f.key]: e.target.value })}>
                  <option value="">Not given</option>
                  {Object.entries(f.options || {}).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                </select>
              )
              : <input type={f.type || 'text'} value={form[f.key]} max={f.type === 'date' ? new Date().toISOString().slice(0, 10) : undefined}
                  maxLength={f.key === 'postcode' ? 20 : f.key === 'personal_phone' ? 40 : f.type === 'email' ? 254 : f.wide ? 200 : 100}
                  autoComplete={{ address_line1: 'address-line1', address_line2: 'address-line2', city: 'address-level2', region: 'address-level1', postcode: 'postal-code', country: 'country-name', personal_email: 'email', personal_phone: 'tel', date_of_birth: 'bday' }[f.key] || 'off'}
                  inputMode={f.type === 'tel' ? 'tel' : undefined}
                  onChange={(e) => set({ [f.key]: e.target.value })} />}
            {f.key === 'gender' && <span className="muted small">Optional. Used only for anonymous equality reports</span>}
            {f.key === 'date_of_birth' && <span className="muted small">The day and month show as your birthday on the team calendar, unless you hide it there</span>}
          </label>
        ))}

        <fieldset style={{ gridColumn: '1 / -1', border: 0, padding: 0, margin: '8px 0 0' }}>
          <legend><b>Emergency contacts</b> <span className="muted small">Up to five, in the order to call them</span></legend>
          <div className="stack" style={{ gap: 12, marginTop: 8 }}>
            {contacts.map((c, n) => (
              <div key={n} className="card" style={{ padding: 12 }}>
                <div className="form-grid">
                  <label>Name<input value={c.name} maxLength={200} onChange={(e) => setContact(n, { name: e.target.value })} /></label>
                  <label>Relationship<input value={c.relationship || ''} maxLength={100} placeholder="Partner, parent, friend" onChange={(e) => setContact(n, { relationship: e.target.value })} /></label>
                  <label>Phone<input type="tel" inputMode="tel" value={c.phone} maxLength={40} onChange={(e) => setContact(n, { phone: e.target.value })} /></label>
                  <label>Other phone<input type="tel" inputMode="tel" value={c.alt_phone || ''} maxLength={40} placeholder="Optional" onChange={(e) => setContact(n, { alt_phone: e.target.value })} /></label>
                  <label style={{ gridColumn: '1 / -1' }}>Email<input type="email" value={c.email || ''} maxLength={254} placeholder="Optional" onChange={(e) => setContact(n, { email: e.target.value })} /></label>
                </div>
                <div className="row-actions" style={{ marginTop: 8, flexWrap: 'wrap' }}>
                  {n > 0 && <button type="button" className="small ghost" onClick={() => move(n, -1)}>Move up</button>}
                  {n < contacts.length - 1 && <button type="button" className="small ghost" onClick={() => move(n, 1)}>Move down</button>}
                  <button type="button" className="small ghost" onClick={() => setContacts((list) => list.filter((_, i) => i !== n))}>Remove</button>
                </div>
              </div>
            ))}
            {contacts.length < 5 && <button type="button" className="small" style={{ justifySelf: 'start' }} onClick={() => setContacts((list) => [...list, blankContact()])}>Add a contact</button>}
          </div>
        </fieldset>

        <label style={{ gridColumn: '1 / -1' }}>{mode === 'hr' ? 'Note for the history' : 'Note for HR'}
          <textarea rows={2} maxLength={1000} value={note} placeholder="Optional, for example moved house on 1 March" onChange={(e) => setNote(e.target.value)} />
        </label>
      </form>
    </Drawer>
  );
}

// The Personal tab on the employee page. HR sees and edits; the person sees their own and is sent to My details.
export function EmployeePersonal({ employeeId }: { employeeId: string }) {
  const [record, setRecord] = useState<any>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(false);
  const { busy, run } = useSubmit();
  const load = async () => {
    try { setRecord(await rpc('hr', 'personal_get', { p_employee: employeeId })); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, [employeeId]);

  if (error) return <ErrorNotice title="Personal details didn’t load" message={error} onRetry={load} />;
  if (!record) return <SkeletonTable rows={4} columns={2} />;
  const hr = record.access === 'hr';
  const erase = async () => {
    if (!(await confirmDialog(`Erase ${record.name}’s personal details, emergency contacts and change history? This cannot be undone.`))) return;
    run(async () => {
      try { await rpc('hr', 'personal_erase', { p_employee: employeeId }); toast.success('Personal details erased'); await load(); } catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
    });
  };
  return (
    <div className="stack">
      <div className="row-actions" style={{ justifyContent: 'space-between', flexWrap: 'wrap' }}>
        <p className="muted small" style={{ margin: 0 }}>Private. Only HR and {hr ? 'the person' : 'you'} can see this.</p>
        <div className="row-actions">
          {hr && <button className="ghost" disabled={busy} onClick={erase}>Erase</button>}
          {hr ? <button className="primary" disabled={busy} onClick={() => setEditing(true)}>Edit</button>
            : <Link className="button primary" href="/dashboard/hr/my-details">Change my details</Link>}
        </div>
      </div>
      {record.pending && (
        <div className="notice" role="status">
          <strong>Change waiting:</strong> {record.name} asked for a change on {formatDate(record.pending.requested_at)}. {hr ? <Link href="/dashboard/hr/my-details">Review it</Link> : 'HR will look at it soon.'}
        </div>
      )}
      <PersonalView record={record} />
      <div className="card">
        <h2>History</h2>
        <div style={{ marginTop: 12 }}><ChangeHistory rows={record.history || []} /></div>
      </div>
      {editing && <PersonalForm record={record} mode="hr" busy={busy} onClose={() => setEditing(false)}
        onSave={(data) => run(async () => {
          try {
            const res = await rpc('hr', 'personal_save', { p_employee: employeeId, p_data: data });
            toast.success(res.changed ? 'Personal details saved' : 'Nothing has changed');
            setEditing(false);
            await load();
          } catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
        })} />}
    </div>
  );
}

export function NoRecord() {
  return <div className="card"><EmptyState icon="hr" title="No employee record" line="You do not have an employee record in this company yet, so there are no personal details to keep. Ask HR to add you." /></div>;
}

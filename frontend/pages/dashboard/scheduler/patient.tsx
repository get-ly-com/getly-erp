import { FormEvent, ReactNode, useEffect, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/router';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import SchedulerNav from '@/components/SchedulerNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import PatientForm from '@/components/ClinicPatientForm';
import { CLAIM_BADGE, CLAIM_STATUS, LOWER, SAMPLE_BADGE, SAMPLE_STATUS, UPPER, ageText, clinic, dateText, dateTimeText } from '@/components/ClinicKit';
import { money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import s from '@/styles/scheduler.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';
const hidePhone = s.hidePhone;

export default function PatientPage() {
  return <AppShell><PatientRecord /></AppShell>;
}

const TABS: [string, string][] = [
  ['record', 'Record'], ['visits', 'Visit notes'], ['files', 'Files'], ['consents', 'Consent forms'], ['teeth', 'Tooth chart'],
  ['plans', 'Treatment plans'], ['vaccines', 'Vaccinations'], ['lab', 'Lab tests'], ['claims', 'Insurance claims'], ['access', 'Who opened this']
];

function PatientRecord() {
  const router = useRouter();
  const id = typeof router.query.id === 'string' ? router.query.id : '';
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState('record');
  const [editing, setEditing] = useState(false);

  const load = () => clinic('patient_get', { p_patient: id }).then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => {
    if (id) load();
  }, [id]);

  useEffect(() => {
    const wanted = typeof router.query.tab === 'string' ? router.query.tab : '';
    if (wanted) setTab(wanted);
  }, [router.query.tab]);

  const { busy: saving, run } = useSubmit();
  const act = (work: () => Promise<any>, done?: string) => run(async () => {
    try {
      await work();
      if (done) toast.success(done);
      await load();
      return true;
    } catch (err: any) {
      toast.error(err.message);
      return false;
    }
  });

  if (error) return <div className="stack"><SchedulerNav /><ErrorNotice title="Could not open this record" message={error} onRetry={() => { setError(''); load(); }} /><Link href="/dashboard/scheduler/patients">Back to patients</Link></div>;
  if (router.isReady && !id) return <div className="stack"><SchedulerNav /><EmptyState icon="scheduler" title="No patient chosen" line="Open a patient from the Patients page." action={{ label: 'Go to patients', href: '/dashboard/scheduler/patients' }} /></div>;
  if (!data) return <div className="stack"><SchedulerNav /><div className="card" role="status" aria-label="Loading patient record"><SkeletonTable rows={6} columns={3} /></div></div>;

  const p = data.patient;
  const canWrite = data.level === 'manage' || data.level === 'write';
  const ctx = { data, canWrite, act, saving, reload: load, patientId: p.id };
  const animal = p.kind === 'animal';
  const todayIso = new Date().toISOString().slice(0, 10);
  const vaccinations: any[] = data.vaccinations || [];
  const overdueVaccines = vaccinations.filter((v) => v.due_on && v.due_on < todayIso
    && !vaccinations.some((n) => n.vaccine.toLowerCase() === v.vaccine.toLowerCase() && n.given_on && n.given_on >= v.due_on));
  const openLab = (data.lab_orders || []).filter((o: any) => !['reported', 'cancelled'].includes(o.status));
  const shown = TABS.filter(([key]) => (key === 'access' ? data.level === 'manage' : true));

  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <div>
          <p className="muted"><Link href="/dashboard/scheduler/patients">Patients</Link></p>
          <h1>{p.name}</h1>
          <p className="muted">
            {animal ? [p.species, p.breed, p.colour].filter(Boolean).join(', ') || 'Animal' : 'Person'}
            {p.date_of_birth ? ` · ${ageText(p.date_of_birth)} (born ${dateText(p.date_of_birth)})` : ''}
            {p.contact_name ? ` · ${animal ? 'Owner' : 'Contact'}: ${p.contact_name}` : ''}
          </p>
        </div>
        {canWrite && <button onClick={() => setEditing(true)}>Edit record</button>}
      </div>
      {(p.allergies || overdueVaccines.length > 0 || openLab.length > 0) && (
        <section className={`${s.attention} ${p.allergies ? s.danger : ''}`} aria-labelledby="pt-attention">
          <h2 id="pt-attention"><Icon name="warn" size={16} />Needs attention</h2>
          <ul>
            {p.allergies && <li><strong>Allergies:</strong> {p.allergies}</li>}
            {overdueVaccines.length > 0 && <li><span className={s.num}>{overdueVaccines.length}</span> {overdueVaccines.length === 1 ? 'vaccination is' : 'vaccinations are'} overdue: {overdueVaccines.map((v) => v.vaccine).join(', ')}. <button type="button" className="link" onClick={() => setTab('vaccines')}>See vaccinations</button></li>}
            {openLab.length > 0 && <li><span className={s.num}>{openLab.length}</span> lab {openLab.length === 1 ? 'order is' : 'orders are'} not released yet. <button type="button" className="link" onClick={() => setTab('lab')}>See lab tests</button></li>}
          </ul>
        </section>
      )}
      <div className={`tabs ${s.subnav}`} role="tablist" aria-label="Patient record sections">
        {shown.map(([key, label]) => (
          <button key={key} type="button" role="tab" id={`pt-tab-${key}`} aria-controls="pt-panel" tabIndex={tab === key ? 0 : -1} aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
        ))}
      </div>
      <div id="pt-panel" role="tabpanel" aria-labelledby={`pt-tab-${tab}`} className="stack">
      {tab === 'record' && <RecordTab {...ctx} />}
      {tab === 'visits' && <VisitsTab {...ctx} />}
      {tab === 'files' && <FilesTab {...ctx} />}
      {tab === 'consents' && <ConsentsTab {...ctx} />}
      {tab === 'teeth' && <TeethTab {...ctx} />}
      {tab === 'plans' && <PlansTab {...ctx} />}
      {tab === 'vaccines' && <VaccinesTab {...ctx} />}
      {tab === 'lab' && <LabTab {...ctx} />}
      {tab === 'claims' && <ClaimsTab {...ctx} />}
      {tab === 'access' && <AccessTab {...ctx} />}
      </div>
      {editing && <PatientForm initial={p} onClose={() => setEditing(false)} onSaved={() => load()} />}
    </div>
  );
}

type Ctx = { data: any; canWrite: boolean; act: (work: () => Promise<any>, done?: string) => Promise<boolean | undefined>; saving: boolean; reload: () => any; patientId: string };

const Field = ({ label, children }: { label: string; children: ReactNode }) => (
  <div><div className="stat-label">{label}</div><div style={{ whiteSpace: 'pre-wrap' }}>{children || <span className="muted">None recorded</span>}</div></div>
);

function RecordTab({ data }: Ctx) {
  const p = data.patient;
  return (
    <div className="card stack">
      <div className="form-grid">
        <Field label="Allergies">{p.allergies}</Field>
        <Field label="Conditions">{p.conditions}</Field>
        <Field label="Medications">{p.medications}</Field>
        <Field label="Other notes">{p.notes}</Field>
        <Field label="Sex">{p.sex}</Field>
        <Field label="Weight">{p.weight_kg ? `${p.weight_kg} kg` : ''}</Field>
        {p.kind === 'animal' && <Field label="Microchip">{p.microchip}</Field>}
        <Field label={p.kind === 'animal' ? 'Owner' : 'Contact'}>
          {p.contact_id ? <>{p.contact_name}{p.contact_phone ? ` · ${p.contact_phone}` : ''}{p.contact_email ? ` · ${p.contact_email}` : ''}</> : ''}
        </Field>
      </div>
      <div>
        <div className="stat-label">Appointments</div>
        {data.bookings.length === 0 ? <p className="muted">No bookings for this {p.kind === 'animal' ? 'owner' : 'contact'} yet. <Link href="/dashboard/scheduler?new=1">Book one</Link></p> : (
          <ul>{data.bookings.slice(0, 8).map((b: any) => <li key={b.id}>{dateTimeText(b.starts_at)} · {b.service_name || 'Booking'} · {b.status}</li>)}</ul>
        )}
      </div>
    </div>
  );
}

function VisitsTab({ data, canWrite, act, saving, patientId }: Ctx) {
  const [editing, setEditing] = useState<any>(null);
  return (
    <div className="stack">
      {canWrite && <div><button className="primary" onClick={() => setEditing({ reason: '', findings: '', diagnosis: '', plan: '', booking_id: '' })}><Icon name="plus" size={16} />Write a visit note</button></div>}
      {data.visits.length === 0 && <div className="card"><EmptyState compact icon="scheduler" title="No visit notes yet" line="Write a note for each appointment: why they came, what you found and what happens next." /></div>}
      {data.visits.map((v: any) => (
        <div className="card stack" key={v.id}>
          <div className="row-actions" style={{ justifyContent: 'space-between' }}>
            <strong>{dateTimeText(v.visit_at)}{v.service_name ? ` · ${v.service_name}` : ''}</strong>
            <span className="muted">{v.written_by_email}</span>
          </div>
          {v.reason && <Field label="Reason">{v.reason}</Field>}
          {v.findings && <Field label="Findings">{v.findings}</Field>}
          {v.diagnosis && <Field label="Diagnosis">{v.diagnosis}</Field>}
          {v.plan && <Field label="Plan">{v.plan}</Field>}
          {canWrite && <div><button onClick={() => setEditing({ ...v, booking_id: v.booking_id || '' })}>Edit</button></div>}
        </div>
      ))}
      {editing && (
        <Modal title={editing.id ? 'Edit visit note' : 'Visit note'} onClose={() => setEditing(null)}>
          <form onSubmit={(e: FormEvent) => { e.preventDefault(); act(() => clinic('visit_save', { p_visit: { ...editing, patient_id: patientId } }), 'Visit note saved').then((ok) => { if (ok) setEditing(null); }); }}>
            <label>Appointment
              <select value={editing.booking_id} onChange={(e) => setEditing({ ...editing, booking_id: e.target.value })}>
                <option value="">Not linked to a booking (now)</option>
                {data.bookings.map((b: any) => <option key={b.id} value={b.id}>{dateTimeText(b.starts_at)} · {b.service_name || 'Booking'}</option>)}
              </select>
            </label>
            <label>Reason for visit<input maxLength={1000} value={editing.reason || ''} onChange={(e) => setEditing({ ...editing, reason: e.target.value })} /></label>
            <label>Findings<textarea rows={4} value={editing.findings || ''} onChange={(e) => setEditing({ ...editing, findings: e.target.value })} /></label>
            <label>Diagnosis<input maxLength={2000} value={editing.diagnosis || ''} onChange={(e) => setEditing({ ...editing, diagnosis: e.target.value })} /></label>
            <label>Plan<textarea rows={3} value={editing.plan || ''} onChange={(e) => setEditing({ ...editing, plan: e.target.value })} /></label>
            <div className="form-actions"><button className="primary" disabled={saving} aria-busy={saving || undefined}>{saving ? 'Saving…' : 'Save'}</button><button type="button" onClick={() => setEditing(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

function FilesTab({ data, canWrite, act, saving, patientId }: Ctx) {
  const [picking, setPicking] = useState(false);
  const [docs, setDocs] = useState<any[]>([]);
  const [search, setSearch] = useState('');
  const [label, setLabel] = useState('');
  const find = () => clinic<any[]>('documents', { p_search: search || null }).then(setDocs).catch((err) => toast.error(err.message));
  useEffect(() => { if (picking) find(); }, [picking]);
  return (
    <div className="stack">
      <div className="card table-wrap">
        <table>
          <thead><tr><th>File</th><th className={hidePhone}>Label</th><th className={hidePhone}>Added</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {data.files.length === 0 && <tr><td colSpan={4}><EmptyState compact icon="docs" title="No files yet" line="Upload scans, X-rays or letters in Documents, then attach them here." /></td></tr>}
            {data.files.map((f: any) => (
              <tr key={f.id}>
                <td><Link href={`/dashboard/docs?doc=${f.document_id}`}>{f.name}</Link></td>
                <td className={hidePhone}>{f.label || '—'}</td>
                <td className={hidePhone}>{dateText(f.added_at)}</td>
                <td>{canWrite && <button className="danger" onClick={async () => (await confirmDialog('Remove this file from the record? The file stays in Documents.')) && act(() => clinic('file_remove', { p_file: f.id }), 'File removed from the record')}>Remove</button>}</td>
              </tr>
            ))}
          </tbody>
        </table>
        <p className="muted">Files live in <Link href="/dashboard/docs">Documents</Link>. Keep clinical files in a folder only clinical staff can see.</p>
      </div>
      {canWrite && <div><button className="primary" onClick={() => setPicking(true)}>Attach a file</button></div>}
      {picking && (
        <Modal title="Attach a file" onClose={() => setPicking(false)}>
          <form className="row-actions" onSubmit={(e) => { e.preventDefault(); find(); }}>
            <input type="search" placeholder="Search Documents" value={search} onChange={(e) => setSearch(e.target.value)} />
            <button>Search</button>
          </form>
          <label>Label (optional)<input maxLength={200} placeholder="X-ray, referral letter" value={label} onChange={(e) => setLabel(e.target.value)} /></label>
          {docs.length === 0 && <p className="muted">No files found. <Link href="/dashboard/docs">Upload one in Documents</Link>.</p>}
          <ul>
            {docs.map((d) => (
              <li key={d.id} className="row-actions">
                <span>{d.name}</span>
                <button onClick={() => act(() => clinic('file_add', { p_patient: patientId, p_document: d.id, p_label: label || null }), 'File attached').then((ok) => { if (ok) setPicking(false); })}>Attach</button>
              </li>
            ))}
          </ul>
        </Modal>
      )}
    </div>
  );
}

function ConsentsTab({ data, canWrite, act, saving, patientId }: Ctx) {
  const [templates, setTemplates] = useState<any[]>([]);
  const [signing, setSigning] = useState<any>(null);
  const [viewing, setViewing] = useState<any>(null);
  useEffect(() => { clinic<any[]>('consent_templates_list').then((list) => setTemplates(list.filter((t) => t.is_active))).catch(() => setTemplates([])); }, []);
  return (
    <div className="stack">
      {canWrite && (
        <div className="row-actions">
          {templates.length === 0 ? <p className="muted">No consent forms yet. An owner or admin can add them on the <Link href="/dashboard/scheduler/clinical">Clinical</Link> page.</p>
            : templates.map((t) => <button key={t.id} onClick={() => setSigning({ template: t, name: data.patient.kind === 'animal' ? data.patient.contact_name || '' : data.patient.name, relation: data.patient.kind === 'animal' ? 'owner' : 'patient', agree: false })}>Sign: {t.title}</button>)}
        </div>
      )}
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Form</th><th className={hidePhone}>Signed by</th><th className={hidePhone}>When</th><th className={hidePhone}>Witness</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {data.consents.length === 0 && <tr><td colSpan={6}><EmptyState compact icon="docs" title="No signed consent yet" line="Pick a consent form above and have the patient type their name to sign." /></td></tr>}
            {data.consents.map((c: any) => (
              <tr key={c.id}>
                <td>{c.title}</td>
                <td className={hidePhone}>{c.signed_name} <span className="muted">({c.signer_relation})</span></td>
                <td className={hidePhone}>{dateTimeText(c.signed_at)}</td>
                <td className={hidePhone}>{c.witnessed_by_email || '—'}</td>
                <td>{c.revoked_at ? <span className="badge void">Withdrawn {dateText(c.revoked_at)}</span> : <span className="badge paid">Signed</span>}</td>
                <td className="row-actions">
                  <button onClick={() => setViewing(c)}>View</button>
                  {canWrite && !c.revoked_at && <button className="danger" onClick={() => { const reason = window.prompt('Why is consent being withdrawn? (optional)'); if (reason !== null) act(() => clinic('consent_revoke', { p_consent: c.id, p_reason: reason || null }), 'Consent marked as withdrawn'); }}>Withdraw</button>}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {signing && (
        <Modal title={signing.template.title} onClose={() => setSigning(null)}>
          <form onSubmit={(e) => { e.preventDefault(); act(() => clinic('consent_sign', { p_patient: patientId, p_template: signing.template.id, p_signed_name: signing.name, p_relation: signing.relation, p_agree: signing.agree }), 'Consent signed').then((ok) => { if (ok) setSigning(null); }); }}>
            <div className="card" style={{ whiteSpace: 'pre-wrap', maxHeight: 300, overflow: 'auto' }}>{signing.template.body}</div>
            <div className="form-grid" style={{ marginTop: 12 }}>
              <label>Type your full name to sign<input required minLength={2} maxLength={200} value={signing.name} onChange={(e) => setSigning({ ...signing, name: e.target.value })} style={{ fontFamily: 'cursive', fontSize: 18 }} /></label>
              <label>Signing as
                <select value={signing.relation} onChange={(e) => setSigning({ ...signing, relation: e.target.value })}>
                  <option value="patient">The patient</option><option value="parent">Parent or guardian</option><option value="owner">The animal's owner</option><option value="representative">Legal representative</option>
                </select>
              </label>
            </div>
            <label className="check"><input type="checkbox" checked={signing.agree} onChange={(e) => setSigning({ ...signing, agree: e.target.checked })} /> I have read this form and I agree to it</label>
            <p className="muted">The typed name, the date and time, you as witness and a fingerprint of this exact wording are kept with the record.</p>
            <div className="form-actions"><button className="primary" disabled={!signing.agree || saving} aria-busy={saving || undefined}>{saving ? 'Signing…' : 'Sign'}</button><button type="button" onClick={() => setSigning(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}
      {viewing && (
        <Modal title={viewing.title} onClose={() => setViewing(null)}>
          <div style={{ whiteSpace: 'pre-wrap' }}>{viewing.body}</div>
          <p><strong>Signed:</strong> <span style={{ fontFamily: 'cursive' }}>{viewing.signed_name}</span> ({viewing.signer_relation}), {dateTimeText(viewing.signed_at)}</p>
          <p className="muted">Wording fingerprint (SHA-256): {viewing.body_sha256}</p>
          {viewing.revoked_at && <p>Withdrawn {dateTimeText(viewing.revoked_at)}{viewing.revoke_reason ? `: ${viewing.revoke_reason}` : ''}</p>}
          <div className="form-actions"><button onClick={() => window.print()}>Print</button><button onClick={() => setViewing(null)}>Close</button></div>
        </Modal>
      )}
    </div>
  );
}

const TOOTH_STATUS: Record<string, string> = { existing: 'Found', planned: 'Planned', done: 'Done' };

function TeethTab({ data, canWrite, act, saving, patientId }: Ctx) {
  const [selected, setSelected] = useState<string>('');
  const [entry, setEntry] = useState<any>(null);
  const byTooth: Record<string, any[]> = {};
  data.teeth.forEach((t: any) => { (byTooth[t.tooth] = byTooth[t.tooth] || []).push(t); });
  const colour = (tooth: string) => {
    const list = byTooth[tooth] || [];
    if (list.some((t) => t.status === 'planned')) return 'var(--warning, #d97706)';
    if (list.some((t) => t.kind === 'condition' && t.status === 'existing')) return 'var(--danger, #dc2626)';
    if (list.length) return 'var(--success, #16a34a)';
    return 'var(--border)';
  };
  const row = (teeth: string[]) => (
    <div style={{ display: 'grid', gridTemplateColumns: 'repeat(16, minmax(0, 1fr))', gap: 4 }}>
      {teeth.map((t) => (
        <button key={t} type="button" onClick={() => setSelected(t)} aria-pressed={selected === t}
          style={{ padding: '8px 0', minWidth: 0, border: `2px solid ${colour(t)}`, background: selected === t ? 'var(--sunken)' : undefined, fontWeight: 600 }}>
          {t}
        </button>
      ))}
    </div>
  );
  const list = selected ? byTooth[selected] || [] : data.teeth;
  return (
    <div className="stack">
      <div className="card stack" style={{ overflowX: 'auto' }}>
        <div className="stat-label">Upper jaw (patient's right on the left)</div>
        {row(UPPER)}
        {row(LOWER)}
        <div className="stat-label">Lower jaw</div>
        <p className="muted">Tooth numbers use the FDI system. Red: problem found. Amber: treatment planned. Green: treated. Click a tooth to see or add entries.</p>
      </div>
      <div className="row-actions">
        <strong>{selected ? `Tooth ${selected}` : 'All teeth'}</strong>
        {selected && <button onClick={() => setSelected('')}>Show all</button>}
        {canWrite && <button className="primary" onClick={() => setEntry({ tooth: selected || '11', kind: 'condition', label: '', surfaces: '', status: 'existing', notes: '' })}>Add to the chart</button>}
      </div>
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Tooth</th><th className={hidePhone}>Type</th><th>What</th><th className={hidePhone}>Surfaces</th><th>Status</th><th className={hidePhone}>Recorded</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {list.length === 0 && <tr><td colSpan={7}><EmptyState compact icon="scheduler" title="Nothing charted" line="Record conditions like caries, and procedures like fillings, per tooth." /></td></tr>}
            {list.map((t: any) => (
              <tr key={t.id}>
                <td>{t.tooth}</td><td className={hidePhone}>{t.kind === 'condition' ? 'Condition' : 'Procedure'}</td><td className="wrap">{t.label}{t.notes && <div className="muted">{t.notes}</div>}</td>
                <td className={hidePhone}>{t.surfaces || '—'}</td><td>{TOOTH_STATUS[t.status]}</td><td className={hidePhone}>{dateText(t.recorded_at)}</td>
                <td className="row-actions">{canWrite && <>
                  <button onClick={() => setEntry({ ...t, surfaces: t.surfaces || '', notes: t.notes || '' })}>Edit</button>
                  <button className="danger" onClick={async () => (await confirmDialog('Remove this chart entry?')) && act(() => clinic('tooth_remove', { p_entry: t.id }), 'Entry removed')}>Remove</button>
                </>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {entry && (
        <Modal title={entry.id ? `Tooth ${entry.tooth}` : 'Add to the tooth chart'} onClose={() => setEntry(null)}>
          <form onSubmit={(e) => { e.preventDefault(); act(() => clinic('tooth_save', { p_entry: { ...entry, patient_id: patientId } }), 'Chart updated').then((ok) => { if (ok) setEntry(null); }); }}>
            <div className="form-grid">
              <label>Tooth<select value={entry.tooth} onChange={(e) => setEntry({ ...entry, tooth: e.target.value })}>{[...UPPER, ...LOWER].map((t) => <option key={t}>{t}</option>)}</select></label>
              <label>Type<select value={entry.kind} onChange={(e) => setEntry({ ...entry, kind: e.target.value })}><option value="condition">Condition</option><option value="procedure">Procedure</option></select></label>
              <label>What<input required maxLength={200} placeholder={entry.kind === 'condition' ? 'Caries' : 'Composite filling'} value={entry.label} onChange={(e) => setEntry({ ...entry, label: e.target.value })} /></label>
              <label>Surfaces (M, O, D, B, L)<input maxLength={10} value={entry.surfaces} onChange={(e) => setEntry({ ...entry, surfaces: e.target.value.toUpperCase() })} /></label>
              <label>Status<select value={entry.status} onChange={(e) => setEntry({ ...entry, status: e.target.value })}>{Object.entries(TOOTH_STATUS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
            </div>
            <label>Notes<textarea rows={2} value={entry.notes} onChange={(e) => setEntry({ ...entry, notes: e.target.value })} /></label>
            <div className="form-actions"><button className="primary" disabled={saving} aria-busy={saving || undefined}>{saving ? 'Saving…' : 'Save'}</button><button type="button" onClick={() => setEntry(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

const blankStep = () => ({ description: '', tooth: '', fee: '' });

function PlansTab({ data, canWrite, act, saving, reload, patientId }: Ctx) {
  const [editing, setEditing] = useState<any>(null);
  const { busy, run } = useSubmit();
  const invoice = async (plan: any) => {
    const accepted = plan.steps.filter((s: any) => s.decision === 'accepted' && !s.invoice_id);
    const total = accepted.reduce((sum: number, s: any) => sum + Number(s.fee || 0), 0);
    if (!(await confirmDialog(`Make a draft invoice for ${accepted.length} accepted step${accepted.length === 1 ? '' : 's'}, ${money(total)} in total? It stays a draft until someone issues it in Invoicing.`))) return;
    return run(async () => {
      try {
        const out = await clinic('plan_invoice', { p_plan: plan.id });
        toast.success(`Invoice ${out.invoice_number} drafted`, { action: { label: 'Open', onClick: () => { window.location.href = `/dashboard/accounting/invoice/${out.invoice_id}`; } } });
        await reload();
      } catch (err: any) {
        toast.error(err.message);
      }
    });
  };
  return (
    <div className="stack">
      {canWrite && <div><button className="primary" onClick={() => setEditing({ title: '', notes: '', steps: [blankStep()] })}><Icon name="plus" size={16} />New treatment plan</button></div>}
      {data.plans.length === 0 && <div className="card"><EmptyState compact icon="money" title="No treatment plans" line="List the steps and fees, record what the patient accepts, then turn the accepted steps into an invoice." /></div>}
      {data.plans.map((plan: any) => {
        const total = plan.steps.reduce((s: number, x: any) => s + Number(x.fee || 0), 0);
        const accepted = plan.steps.filter((x: any) => x.decision === 'accepted');
        const waiting = accepted.filter((x: any) => !x.invoice_id);
        return (
          <div className="card stack" key={plan.id}>
            <div className="row-actions" style={{ justifyContent: 'space-between' }}>
              <div><strong>{plan.title}</strong><div className="muted">{dateText(plan.created_at)} · {money(accepted.reduce((s: number, x: any) => s + Number(x.fee || 0), 0))} accepted of {money(total)}</div></div>
              {canWrite && <div className="row-actions">
                <button onClick={() => setEditing({ ...plan, notes: plan.notes || '', steps: plan.steps.map((s: any) => ({ ...s, tooth: s.tooth || '', fee: String(s.fee) })) })}>Edit</button>
                <button className="primary" disabled={busy || waiting.length === 0} onClick={() => invoice(plan)}>Invoice accepted steps</button>
              </div>}
            </div>
            {plan.notes && <p className="muted">{plan.notes}</p>}
            <div className="table-wrap">
              <table>
                <thead><tr><th className={hidePhone}>#</th><th>Step</th><th className={hidePhone}>Tooth</th><th className="num">Fee</th><th>Answer</th><th className={hidePhone}>Invoice</th></tr></thead>
                <tbody>
                  {plan.steps.map((s: any, i: number) => (
                    <tr key={s.id}>
                      <td className={hidePhone}>{i + 1}</td><td className="wrap">{s.description}</td><td className={hidePhone}>{s.tooth || '—'}</td><td className="num">{money(s.fee)}</td>
                      <td>
                        {s.invoice_id || !canWrite ? <span className={`badge ${s.decision}`}>{s.decision}</span> : (
                          <div className="row-actions">
                            <button className={s.decision === 'accepted' ? 'primary' : ''} onClick={() => act(() => clinic('plan_decide', { p_step: s.id, p_decision: s.decision === 'accepted' ? 'pending' : 'accepted' }))}>Accepted</button>
                            <button className={s.decision === 'declined' ? 'danger' : ''} onClick={() => act(() => clinic('plan_decide', { p_step: s.id, p_decision: s.decision === 'declined' ? 'pending' : 'declined' }))}>Declined</button>
                          </div>
                        )}
                      </td>
                      <td className={hidePhone}>{s.invoice_id ? <Link href={`/dashboard/accounting/invoice/${s.invoice_id}`}>{s.invoice_number}</Link> : '—'}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>
        );
      })}
      {editing && (
        <Modal title={editing.id ? 'Edit treatment plan' : 'New treatment plan'} onClose={() => setEditing(null)}>
          <form onSubmit={(e) => { e.preventDefault(); act(() => clinic('plan_save', { p_plan: { ...editing, patient_id: patientId } }), 'Plan saved').then((ok) => { if (ok) setEditing(null); }); }}>
            <label>Plan name<input required maxLength={200} placeholder="Upper right restoration" value={editing.title} onChange={(e) => setEditing({ ...editing, title: e.target.value })} /></label>
            {editing.steps.map((s: any, i: number) => (
              <div className="form-grid" key={s.id || `n${i}`}>
                <label>Step {i + 1}<input required maxLength={300} disabled={!!s.invoice_id} value={s.description} onChange={(e) => setEditing({ ...editing, steps: editing.steps.map((x: any, j: number) => (j === i ? { ...x, description: e.target.value } : x)) })} /></label>
                <label>Tooth (optional)<select disabled={!!s.invoice_id} value={s.tooth} onChange={(e) => setEditing({ ...editing, steps: editing.steps.map((x: any, j: number) => (j === i ? { ...x, tooth: e.target.value } : x)) })}><option value="">—</option>{[...UPPER, ...LOWER].map((t) => <option key={t}>{t}</option>)}</select></label>
                <label>Fee<input inputMode="decimal" disabled={!!s.invoice_id} value={s.fee} onChange={(e) => setEditing({ ...editing, steps: editing.steps.map((x: any, j: number) => (j === i ? { ...x, fee: e.target.value } : x)) })} /></label>
                {!s.invoice_id && editing.steps.length > 1 && <button type="button" className="danger" style={{ alignSelf: 'end' }} onClick={() => setEditing({ ...editing, steps: editing.steps.filter((_: any, j: number) => j !== i) })}>Remove</button>}
              </div>
            ))}
            <button type="button" onClick={() => setEditing({ ...editing, steps: [...editing.steps, blankStep()] })}>Add a step</button>
            <label style={{ marginTop: 12 }}>Notes<textarea rows={2} value={editing.notes} onChange={(e) => setEditing({ ...editing, notes: e.target.value })} /></label>
            <p className="muted">Steps already on an invoice can't be changed.</p>
            <div className="form-actions"><button className="primary" disabled={saving} aria-busy={saving || undefined}>{saving ? 'Saving…' : 'Save'}</button><button type="button" onClick={() => setEditing(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

function VaccinesTab({ data, canWrite, act, saving, patientId }: Ctx) {
  const [entry, setEntry] = useState<any>(null);
  const today = new Date().toISOString().slice(0, 10);
  return (
    <div className="stack">
      {canWrite && <div><button className="primary" onClick={() => setEntry({ vaccine: '', given_on: today, due_on: '', batch: '', notes: '' })}><Icon name="plus" size={16} />Record a vaccination</button></div>}
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Vaccine</th><th className={hidePhone}>Given</th><th>Next due</th><th className={hidePhone}>Batch</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {data.vaccinations.length === 0 && <tr><td colSpan={5}><EmptyState compact icon="scheduler" title="No vaccinations recorded" line="Record what was given and when the next dose is due. Due dates show on the Clinical page." /></td></tr>}
            {data.vaccinations.map((v: any) => {
              const overdue = v.due_on && v.due_on < today && !data.vaccinations.some((n: any) => n.vaccine.toLowerCase() === v.vaccine.toLowerCase() && n.given_on && n.given_on >= v.due_on);
              return (
                <tr key={v.id}>
                  <td>{v.vaccine}{v.notes && <div className="muted">{v.notes}</div>}</td>
                  <td className={hidePhone}>{dateText(v.given_on)}</td>
                  <td>{dateText(v.due_on)} {overdue && <span className="badge overdue">Overdue</span>}</td>
                  <td className={hidePhone}>{v.batch || '—'}</td>
                  <td className="row-actions">{canWrite && <>
                    <button onClick={() => setEntry({ ...v, given_on: v.given_on || '', due_on: v.due_on || '', batch: v.batch || '', notes: v.notes || '' })}>Edit</button>
                    <button className="danger" aria-label={`Remove ${v.vaccine}`} onClick={async () => (await confirmDialog(`Remove the ${v.vaccine} vaccination from this record?`)) && act(() => clinic('vaccination_remove', { p_entry: v.id }), 'Removed')}>Remove</button>
                  </>}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
      {entry && (
        <Modal title="Vaccination" onClose={() => setEntry(null)}>
          <form onSubmit={(e) => { e.preventDefault(); act(() => clinic('vaccination_save', { p_entry: { ...entry, patient_id: patientId } }), 'Vaccination saved').then((ok) => { if (ok) setEntry(null); }); }}>
            <div className="form-grid">
              <label>Vaccine<input required maxLength={200} placeholder="Rabies" value={entry.vaccine} onChange={(e) => setEntry({ ...entry, vaccine: e.target.value })} /></label>
              <label>Given on<input type="date" value={entry.given_on} onChange={(e) => setEntry({ ...entry, given_on: e.target.value })} /></label>
              <label>Next dose due<input type="date" value={entry.due_on} onChange={(e) => setEntry({ ...entry, due_on: e.target.value })} /></label>
              <label>Batch<input maxLength={80} value={entry.batch} onChange={(e) => setEntry({ ...entry, batch: e.target.value })} /></label>
            </div>
            <label>Notes<input maxLength={1000} value={entry.notes} onChange={(e) => setEntry({ ...entry, notes: e.target.value })} /></label>
            <div className="form-actions"><button className="primary" disabled={saving} aria-busy={saving || undefined}>{saving ? 'Saving…' : 'Save'}</button><button type="button" onClick={() => setEntry(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

function LabTab({ data, canWrite, act, saving, patientId }: Ctx) {
  const [ordering, setOrdering] = useState(false);
  const [tests, setTests] = useState<any[]>([]);
  const [chosen, setChosen] = useState<string[]>([]);
  const [priority, setPriority] = useState('routine');
  const [notes, setNotes] = useState('');
  useEffect(() => { if (ordering) clinic<any[]>('tests_list').then((list) => setTests(list.filter((t) => t.is_active))).catch((err) => toast.error(err.message)); }, [ordering]);
  return (
    <div className="stack">
      {canWrite && <div><button className="primary" onClick={() => { setChosen([]); setOrdering(true); }}><Icon name="plus" size={16} />Order tests</button></div>}
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Order</th><th className={hidePhone}>Sample</th><th>Tests</th><th className={hidePhone}>Ordered</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {data.lab_orders.length === 0 && <tr><td colSpan={6}><EmptyState compact icon="scheduler" title="No lab orders" line="Order tests to get a sample label, track the sample and release a report." /></td></tr>}
            {data.lab_orders.map((o: any) => (
              <tr key={o.id}>
                <td>{o.order_number}</td><td className={hidePhone}>{o.sample_code}</td><td className="wrap">{o.tests}</td><td className={hidePhone}>{dateText(o.ordered_at)}</td>
                <td><span className={`badge ${SAMPLE_BADGE[o.status]}`}>{SAMPLE_STATUS[o.status]}</span></td>
                <td><Link href={`/dashboard/scheduler/lab-report?id=${o.id}`}>{o.status === 'reported' ? 'Report' : 'Results'}</Link></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {ordering && (
        <Modal title="Order tests" onClose={() => setOrdering(false)}>
          <form onSubmit={(e) => { e.preventDefault(); act(() => clinic('lab_order_create', { p_patient: patientId, p_tests: chosen, p_priority: priority, p_notes: notes || null, p_booking: null }), 'Tests ordered').then((ok) => { if (ok) setOrdering(false); }); }}>
            {tests.length === 0 && <p className="muted">No tests set up yet. Add them on the <Link href="/dashboard/scheduler/lab">Lab</Link> page.</p>}
            {tests.map((t) => (
              <label className="check" key={t.id}>
                <input type="checkbox" checked={chosen.includes(t.id)} onChange={() => setChosen(chosen.includes(t.id) ? chosen.filter((x) => x !== t.id) : [...chosen, t.id])} />
                {' '}{t.name}{t.sample_type ? ` (${t.sample_type})` : ''}
              </label>
            ))}
            <div className="form-grid">
              <label>Priority<select value={priority} onChange={(e) => setPriority(e.target.value)}><option value="routine">Routine</option><option value="urgent">Urgent</option></select></label>
              <label>Notes for the lab<input maxLength={2000} value={notes} onChange={(e) => setNotes(e.target.value)} /></label>
            </div>
            <div className="form-actions"><button className="primary" disabled={chosen.length === 0 || saving} aria-busy={saving || undefined}>{saving ? 'Ordering…' : 'Order'}</button><button type="button" onClick={() => setOrdering(false)}>Cancel</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

const blankClaim = { insurer: '', policy_number: '', claim_reference: '', invoice_id: '', amount_claimed: '', amount_approved: '', status: 'draft', notes: '' };

function ClaimsTab({ data, canWrite, act, saving, patientId }: Ctx) {
  const [editing, setEditing] = useState<any>(null);
  const invoices: { id: string; number: string }[] = [];
  data.plans.forEach((pl: any) => pl.steps.forEach((s: any) => { if (s.invoice_id && !invoices.some((i) => i.id === s.invoice_id)) invoices.push({ id: s.invoice_id, number: s.invoice_number }); }));
  return (
    <div className="stack">
      {canWrite && <div><button className="primary" onClick={() => setEditing({ ...blankClaim })}><Icon name="plus" size={16} />New claim</button> <Link href="/dashboard/scheduler/insurance">Policies, eligibility and coded claims</Link></div>}
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Insurer</th><th className={hidePhone}>Policy</th><th className={hidePhone}>Reference</th><th className="num">Claimed</th><th className={`num ${hidePhone}`}>Approved</th><th className={hidePhone}>Invoice</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {data.claims.length === 0 && <tr><td colSpan={8}><EmptyState compact icon="money" title="No insurance claims" line="Keep track of what was claimed from the insurer and where it stands." /></td></tr>}
            {data.claims.map((c: any) => (
              <tr key={c.id}>
                <td>{c.insurer}</td><td className={hidePhone}>{c.policy_number || '—'}</td><td className={hidePhone}>{c.claim_reference || '—'}</td>
                <td className="num">{money(c.amount_claimed)}</td><td className={`num ${hidePhone}`}>{c.amount_approved == null ? '—' : money(c.amount_approved)}</td>
                <td className={hidePhone}>{c.invoice_id ? <Link href={`/dashboard/accounting/invoice/${c.invoice_id}`}>{c.invoice_number}</Link> : '—'}</td>
                <td><span className={`badge ${CLAIM_BADGE[c.status]}`}>{CLAIM_STATUS[c.status]}</span></td>
                <td>{canWrite && <button onClick={() => setEditing({ ...blankClaim, ...Object.fromEntries(Object.entries(c).map(([k, v]) => [k, v == null ? '' : String(v)])) })}>Edit</button>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {editing && (
        <Modal title={editing.id ? 'Edit claim' : 'New insurance claim'} onClose={() => setEditing(null)}>
          <form onSubmit={(e) => { e.preventDefault(); act(() => clinic('claim_save', { p_claim: { ...editing, patient_id: patientId } }), 'Claim saved').then((ok) => { if (ok) setEditing(null); }); }}>
            <div className="form-grid">
              <label>Insurer<input required maxLength={200} value={editing.insurer} onChange={(e) => setEditing({ ...editing, insurer: e.target.value })} /></label>
              <label>Policy number<input maxLength={80} value={editing.policy_number} onChange={(e) => setEditing({ ...editing, policy_number: e.target.value })} /></label>
              <label>Claim reference<input maxLength={80} value={editing.claim_reference} onChange={(e) => setEditing({ ...editing, claim_reference: e.target.value })} /></label>
              <label>Invoice<select value={editing.invoice_id} onChange={(e) => setEditing({ ...editing, invoice_id: e.target.value })}><option value="">None</option>{invoices.map((i) => <option key={i.id} value={i.id}>{i.number}</option>)}</select></label>
              <label>Amount claimed<input inputMode="decimal" value={editing.amount_claimed} onChange={(e) => setEditing({ ...editing, amount_claimed: e.target.value })} /></label>
              <label>Amount approved<input inputMode="decimal" value={editing.amount_approved} onChange={(e) => setEditing({ ...editing, amount_approved: e.target.value })} /></label>
              <label>Status<select value={editing.status} onChange={(e) => setEditing({ ...editing, status: e.target.value })}>{Object.entries(CLAIM_STATUS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
            </div>
            <label>Notes<textarea rows={2} value={editing.notes} onChange={(e) => setEditing({ ...editing, notes: e.target.value })} /></label>
            <div className="form-actions"><button className="primary" disabled={saving} aria-busy={saving || undefined}>{saving ? 'Saving…' : 'Save'}</button><button type="button" onClick={() => setEditing(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

function AccessTab({ data }: Ctx) {
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>When</th><th className={hidePhone}>Who</th><th>What</th></tr></thead>
        <tbody>
          {(data.recent_access || []).map((a: any, i: number) => <tr key={i}><td>{dateTimeText(a.at)}</td><td className={hidePhone}>{a.email || '—'}</td><td>{a.action}</td></tr>)}
        </tbody>
      </table>
      <p className="muted">The last 20 times this record was opened or changed. The full log is on the <Link href="/dashboard/scheduler/clinical">Clinical</Link> page.</p>
    </div>
  );
}

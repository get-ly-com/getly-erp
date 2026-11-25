import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import { act, copyText, Field, origin, Table, Tabs, useRpc } from '@/components/IndustryTools';
import Modal from '@/components/Modal';
import SchedulerNav from '@/components/SchedulerNav';
import { AnswerList } from '@/components/SchedulerForms';
import { SkeletonTable } from '@/components/Skeleton';
import Stat from '@/components/ui/Stat';
import { FREQUENCY_LABEL, KIND_LABEL, METHOD_LABEL, WaiverData, WaiverFill, WaiverForm } from '@/components/WaiverSign';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import sc from '@/styles/scheduler.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Waivers and intake forms for studio classes and service bookings. A form is questions plus agreement text and
// a signature. Each change to the questions or agreement is a new version, and a new version is signed again.
// Rules say which service or class needs it, how often, and whether a missing form only warns or blocks check-in.
// Clients sign when they book online, from their booking link (also emailed if switched on), or on a tablet here.
export default function Forms() {
  return <AppShell><FormsPage /></AppShell>;
}

const TABS: [string, string][] = [['forms', 'Forms'], ['todo', 'To sign'], ['signed', 'Signed forms'], ['settings', 'Settings']];
const when = (iso: string) => new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' });

function FormsPage() {
  const router = useRouter();
  const tab = typeof router.query.tab === 'string' && TABS.some(([k]) => k === router.query.tab) ? router.query.tab : 'forms';
  const booking = typeof router.query.booking === 'string' ? router.query.booking : '';
  const contact = typeof router.query.contact === 'string' ? router.query.contact : '';
  const setTab = (k: string) => router.replace({ pathname: router.pathname, query: contact && k === 'signed' ? { tab: k, contact } : { tab: k } }, undefined, { shallow: true });
  const data = useRpc<any>('scheduler', 'waiver_overview');
  const [tablet, setTablet] = useState('');
  useEffect(() => { if (booking) setTablet(booking); }, [booking]);
  const closeTablet = () => {
    setTablet('');
    if (booking) router.replace({ pathname: router.pathname, query: { tab: 'todo' } }, undefined, { shallow: true });
    data.reload();
  };
  const d = data.data;
  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <div><h1>Forms and waivers</h1><p className="muted">Waivers and intake forms clients sign before a class or appointment. Clients sign when they book, from their booking link, or on a tablet at check-in.</p></div>
      </div>
      <ErrorNotice message={data.error} onRetry={data.reload} />
      {d && (
        <div className="stats">
          <Stat label="Forms in use" value={<span className={sc.num}>{d.forms.filter((f: any) => f.is_active).length}</span>} />
          <Stat label="Signed copies" value={<span className={sc.num}>{d.signatures.filter((s: any) => !s.revoked_at).length}</span>} />
          <Stat label="Bookings missing a form" value={<span className={sc.num}>{d.missing.length}</span>} tone={d.missing.length ? 'warn' : 'good'} note="Next 14 days" />
          <Stat label="Would block check-in" value={<span className={sc.num}>{d.missing.filter((m: any) => m.blocks_check_in).length}</span>} tone={d.missing.some((m: any) => m.blocks_check_in) ? 'warn' : 'good'} />
        </div>
      )}
      <Tabs tabs={TABS} value={tab} onChange={setTab} label="Forms sections" panelId="forms-panel" />
      <div id="forms-panel" role="tabpanel">
        {!d ? (data.error ? null : <div role="status" aria-label="Loading forms"><SkeletonTable rows={4} columns={4} /></div>) : <>
          {tab === 'forms' && <Templates d={d} reload={data.reload} />}
          {tab === 'todo' && <ToSign d={d} onSign={setTablet} />}
          {tab === 'signed' && <Signed d={d} contact={contact} reload={data.reload} />}
          {tab === 'settings' && <Settings d={d} reload={data.reload} />}
        </>}
      </div>
      {tablet && <Tablet bookingId={tablet} onClose={closeTablet} />}
    </div>
  );
}

// ---------- Templates and rules ----------
function Templates({ d, reload }: { d: any; reload: () => void }) {
  const [edit, setEdit] = useState<any>(null);
  const [rules, setRules] = useState<any>(null);
  const { busy, run } = useSubmit();
  const remove = (f: any) => run(async () => {
    if (!(await confirmDialog(`Delete ${f.title}? This cannot be undone.`))) return;
    if (await act('scheduler', 'waiver_form_delete', { p_form: f.id }, 'Form deleted')) reload();
  });
  const open = (id: string) => setRules(d.forms.find((f: any) => f.id === id) || null);
  useEffect(() => { if (rules) open(rules.id); }, [d]); // eslint-disable-line react-hooks/exhaustive-deps
  return (
    <div className="stack">
      {d.can_manage && <div className={sc.phoneTargets} style={{ display: 'flex', gap: 8 }}><button className="primary" onClick={() => setEdit({ kind: 'waiver', questions: [], agreement: '', is_active: true })}><Icon name="plus" size={16} />New form</button></div>}
      {d.forms.length === 0
        ? <EmptyState icon="quote" title="No forms yet" line="Add a waiver or intake form, then say which services or classes need it." action={d.can_manage ? { label: 'New form', onClick: () => setEdit({ kind: 'waiver', questions: [], agreement: '', is_active: true }) } : undefined} />
        : <Table empty="" search="Search forms" rows={d.forms} columns={[
          { label: 'Form', render: (f) => <><strong>{f.title}</strong>{!f.is_active && <span className="badge">Off</span>}<div className="muted small">{KIND_LABEL[f.kind]}, {f.questions.length} question{f.questions.length === 1 ? '' : 's'}</div></> },
          { label: 'Version', right: true, render: (f) => <span className={sc.num}>{f.current_version}</span> },
          { label: 'Needed for', render: (f) => f.rules.length ? f.rules.map((r: any) => <div key={r.id} className="small">{r.target}: {FREQUENCY_LABEL[r.frequency].toLowerCase()}{r.on_missing === 'block' ? ', blocks check-in' : ''}</div>) : <span className="muted">Not attached yet</span> },
          { label: 'Signed', right: true, hidePhone: true, render: (f) => <span className={sc.num}>{f.signed_current}{f.signed_count > f.signed_current ? <span className="muted small"> (+{f.signed_count - f.signed_current} older)</span> : null}</span> },
          { label: 'Actions', render: (f) => (
            <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
              <button onClick={() => setRules(f)}>{d.can_manage ? 'Where it is needed' : 'View'}</button>
              {d.can_manage && <button onClick={() => setEdit({ ...f, questions: f.questions.map((q: any) => ({ ...q, options: q.options || [] })) })}>Edit</button>}
              {d.can_manage && f.signed_count === 0 && <button className="danger" disabled={busy} onClick={() => remove(f)}>Delete</button>}
            </div>) }
        ]} />}
      {edit && <FormEditor form={edit} onClose={() => setEdit(null)} onDone={() => { setEdit(null); reload(); }} />}
      {rules && <Rules form={rules} d={d} onClose={() => setRules(null)} reload={reload} />}
    </div>
  );
}

const ANSWER_KINDS: Record<string, string> = { text: 'Short answer', long: 'Long answer', choice: 'Pick one', yes_no: 'Yes or no' };

function FormEditor({ form, onClose, onDone }: { form: any; onClose: () => void; onDone: () => void }) {
  const [f, setF] = useState<any>({ ...form, change_note: '' });
  const [preview, setPreview] = useState(false);
  const { busy, run } = useSubmit();
  const editing = !!form.id;
  const set = (k: string, v: any) => setF((x: any) => ({ ...x, [k]: v }));
  const save = (e: FormEvent) => run(async () => {
    e.preventDefault();
    const payload = { id: f.id, title: f.title, kind: f.kind, description: f.description, agreement: f.agreement, is_active: f.is_active !== false, change_note: f.change_note,
      questions: f.questions.map((q: any) => ({ ...q, options: q.kind === 'choice' ? (q.options || []).filter((o: string) => o.trim()) : [] })) };
    const r = await act<any>('scheduler', 'waiver_form_save', { p_data: payload });
    if (r) {
      const { toast } = await import('@/components/Toast');
      toast.success(r.new_version && editing ? `Saved as version ${r.version}` : 'Form saved', { detail: r.new_version && editing ? 'Clients sign this new version at their next booking.' : undefined });
      onDone();
    }
  });
  const change = (i: number, k: string, v: any) => set('questions', f.questions.map((q: any, n: number) => (n === i ? { ...q, [k]: v } : q)));
  const move = (i: number, by: number) => { const next = [...f.questions]; const [row] = next.splice(i, 1); next.splice(i + by, 0, row); set('questions', next); };
  return (
    <Modal title={editing ? `Edit ${form.title}` : 'New form'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <div className="form-grid">
          <Field label="Title"><input required maxLength={200} value={f.title || ''} onChange={(e) => set('title', e.target.value)} placeholder="Climbing waiver" /></Field>
          <Field label="Type"><select value={f.kind} onChange={(e) => set('kind', e.target.value)}>{Object.entries(KIND_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
        </div>
        <Field label="Short note shown above the form (optional)"><textarea rows={2} maxLength={1000} value={f.description || ''} onChange={(e) => set('description', e.target.value)} placeholder="Please fill this in before your first class." /></Field>
        <div>
          <div className="stat-label">Questions (optional)</div>
          {f.questions.length === 0 && <p className="muted">None yet. Add questions like &quot;Any injuries or health conditions?&quot;</p>}
          {f.questions.map((q: any, i: number) => (
            <div className="card sched-question" key={q.id || `new-${i}`}>
              <div className="form-grid">
                <label>Question<input required maxLength={200} value={q.label} onChange={(e) => change(i, 'label', e.target.value)} /></label>
                <label>Answer<select value={q.kind || 'text'} onChange={(e) => change(i, 'kind', e.target.value)}>{Object.entries(ANSWER_KINDS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
              </div>
              {q.kind === 'choice' && <label>Options, one per line (2 to 10)<textarea rows={3} value={(q.options || []).join('\n')} onChange={(e) => change(i, 'options', e.target.value.split('\n').slice(0, 10))} /></label>}
              <div className="row-actions">
                <label className="check" style={{ marginTop: 0 }}><input type="checkbox" checked={q.required === true} onChange={(e) => change(i, 'required', e.target.checked)} /> Must be answered</label>
                <button type="button" disabled={i === 0} onClick={() => move(i, -1)} aria-label={`Move question ${i + 1} up`}>↑</button>
                <button type="button" disabled={i === f.questions.length - 1} onClick={() => move(i, 1)} aria-label={`Move question ${i + 1} down`}>↓</button>
                <button type="button" className="danger" aria-label={`Remove question ${i + 1}`} onClick={() => set('questions', f.questions.filter((_: any, n: number) => n !== i))}>Remove</button>
              </div>
            </div>
          ))}
          {f.questions.length < 30 && <button type="button" onClick={() => set('questions', [...f.questions, { label: '', kind: 'text', required: false, options: [] }])}>Add a question</button>}
        </div>
        <Field label="Agreement text the client signs"><textarea required rows={8} maxLength={20000} value={f.agreement || ''} onChange={(e) => set('agreement', e.target.value)} placeholder="I understand that climbing carries a risk of injury..." /></Field>
        {editing && <Field label="What changed (optional, kept with the new version)"><input maxLength={500} value={f.change_note} onChange={(e) => set('change_note', e.target.value)} /></Field>}
        {editing && <p className="muted small" style={{ margin: 0 }}>Changing the questions or the agreement saves version {form.current_version + 1}. Everyone who signed version {form.current_version} is asked to sign again. Renaming alone keeps the version.</p>}
        <label className="check"><input type="checkbox" checked={f.is_active !== false} onChange={(e) => set('is_active', e.target.checked)} /> In use (turn off to stop asking for it)</label>
        <button type="button" className="ghost" style={{ justifySelf: 'start' }} onClick={() => setPreview(!preview)}>{preview ? 'Hide preview' : 'Preview what the client sees'}</button>
        {preview && <div className="card"><WaiverFill form={{ form_id: 'preview', title: f.title, kind: f.kind, description: f.description, version: 1, signed: false, questions: f.questions.map((q: any, i: number) => ({ ...q, id: q.id || `q${i}` })), agreement: f.agreement }} onSubmit={() => undefined} submitLabel="Preview only" busy /></div>}
        <div className="actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save form'}</button></div>
      </form>
    </Modal>
  );
}

function Rules({ form, d, onClose, reload }: { form: any; d: any; onClose: () => void; reload: () => void }) {
  const [r, setR] = useState<any>({ target: 'service', service_id: '', class_id: '', frequency: 'once', on_missing: 'warn' });
  const { busy, run } = useSubmit();
  const add = (e: FormEvent) => run(async () => {
    e.preventDefault();
    const data = { form_id: form.id, service_id: r.target === 'service' ? r.service_id : null, class_id: r.target === 'class' ? r.class_id : null, frequency: r.frequency, on_missing: r.on_missing };
    if (await act('scheduler', 'waiver_rule_save', { p_data: data }, 'Saved')) { setR({ ...r, service_id: '', class_id: '' }); reload(); }
  });
  const remove = (rule: any) => run(async () => {
    if (!(await confirmDialog(`Stop asking for ${form.title} on ${rule.target}?`))) return;
    if (await act('scheduler', 'waiver_rule_delete', { p_rule: rule.id }, 'Removed')) reload();
  });
  return (
    <Modal title={`Where ${form.title} is needed`} onClose={onClose}>
      <div className="stack">
        <p className="muted" style={{ margin: 0 }}>Pick a service (every booking of it, including its classes) or one class on the timetable. When a form is set more than once for a booking, the strictest setting is used.</p>
        <Table empty="Not attached to any service or class yet" rows={form.rules} columns={[
          { label: 'Service or class', render: (x) => x.target },
          { label: 'How often', render: (x) => FREQUENCY_LABEL[x.frequency] },
          { label: 'If missing at check-in', render: (x) => x.on_missing === 'block' ? <span className="badge failed">Block</span> : <span className="badge draft">Warn</span> },
          { label: 'Actions', render: (x) => d.can_manage ? <button className="danger" disabled={busy} onClick={() => remove(x)}>Remove</button> : null }
        ]} />
        {d.can_manage && (
          <form className="stack card" onSubmit={add}>
            <h3 style={{ margin: 0 }}>Add or change</h3>
            <div className="form-grid">
              <Field label="For"><select value={r.target} onChange={(e) => setR({ ...r, target: e.target.value })}><option value="service">A service</option><option value="class">One class</option></select></Field>
              {r.target === 'service'
                ? <Field label="Service"><select required value={r.service_id} onChange={(e) => setR({ ...r, service_id: e.target.value })}><option value="">Choose…</option>{d.services.map((s: any) => <option key={s.id} value={s.id}>{s.name}{s.capacity > 1 ? ' (class)' : ''}{s.is_active ? '' : ' (off)'}</option>)}</select></Field>
                : <Field label="Class"><select required value={r.class_id} onChange={(e) => setR({ ...r, class_id: e.target.value })}><option value="">Choose…</option>{d.classes.map((c: any) => <option key={c.id} value={c.id}>{c.label}</option>)}</select></Field>}
              <Field label="How often"><select value={r.frequency} onChange={(e) => setR({ ...r, frequency: e.target.value })}>{Object.entries(FREQUENCY_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
              <Field label="If missing at check-in"><select value={r.on_missing} onChange={(e) => setR({ ...r, on_missing: e.target.value })}><option value="warn">Warn, but allow check-in</option><option value="block">Block check-in until signed</option></select></Field>
            </div>
            {r.target === 'class' && d.classes.length === 0 && <p className="muted small" style={{ margin: 0 }}>No classes in the next 60 days. Add them on the Studio timetable.</p>}
            <div className="actions"><button className="primary" disabled={busy} aria-busy={busy}>Save</button></div>
          </form>
        )}
        {form.versions?.length > 1 && (
          <section aria-labelledby="versions-head"><h3 id="versions-head">Versions</h3>
            <ul>{form.versions.map((v: any) => <li key={v.version}>Version {v.version}, {when(v.published_at)}{v.change_note ? `: ${v.change_note}` : ''}</li>)}</ul>
          </section>
        )}
        <div className="actions"><button onClick={onClose}>Close</button></div>
      </div>
    </Modal>
  );
}

// ---------- Bookings still to sign ----------
function ToSign({ d, onSign }: { d: any; onSign: (id: string) => void }) {
  const link = async (m: any) => {
    try {
      const s = await rpc<any>('scheduler', 'waiver_booking_status', { p_booking: m.booking_id });
      if (s.link) copyText(`${origin()}${s.link}`, 'Signing link');
    } catch (err: any) {
      const { toast } = await import('@/components/Toast');
      toast.error(err.message);
    }
  };
  return (
    <div className="stack">
      <p className="muted" style={{ margin: 0 }}>Bookings in the next 14 days with a form still to sign. Send the client their signing link, or open the form on a tablet when they arrive.</p>
      <Table empty="Every upcoming booking has its forms signed" search="Search bookings" rows={d.missing.map((m: any) => ({ ...m, id: m.booking_id }))} columns={[
        { label: 'Client', render: (m) => <>{m.contact_id ? <Link href={`/dashboard/crm/contact/${m.contact_id}`}>{m.customer_name}</Link> : m.customer_name}<div className="muted small">{m.customer_email}</div></> },
        { label: 'Booking', render: (m) => <>{m.service}<div className="muted small">{m.when_text}</div></> },
        { label: 'Forms', render: (m) => <>{(m.forms || []).join(', ')}{m.blocks_check_in && <span className="badge failed">Blocks check-in</span>}</> },
        { label: 'Actions', render: (m) => (
          <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            {d.can_edit && <button className="primary" onClick={() => onSign(m.booking_id)}>Sign on tablet</button>}
            <button onClick={() => link(m)}>Copy link</button>
          </div>) }
      ]} />
    </div>
  );
}

// The check-in tablet: hand the device to the client. The signed-in staff member is recorded as the witness.
function Tablet({ bookingId, onClose }: { bookingId: string; onClose: () => void }) {
  const status = useRpc<any>('scheduler', 'waiver_booking_status', { p_booking: bookingId }, [bookingId]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const forms: WaiverForm[] = status.data?.forms || [];
  const todo = forms.filter((f) => !f.signed);
  const sign = (form: WaiverForm, data: WaiverData) => run(async () => {
    setError('');
    try {
      await rpc('scheduler', 'waiver_sign_tablet', { p_booking: bookingId, p_form: form.form_id, p_data: data });
      const { toast } = await import('@/components/Toast');
      toast.success(`${form.title} signed`);
      await status.reload();
    } catch (err: any) {
      setError(err.message);
    }
  });
  const b = status.data?.booking;
  return (
    <Modal title={b ? `Forms for ${b.customer_name}` : 'Forms'} onClose={onClose}>
      <div className="stack">
        <ErrorNotice message={status.error} onRetry={status.reload} />
        {b && <p className="muted" style={{ margin: 0 }}>{b.service}, {b.when_text}. Hand the device to the client to read and sign.</p>}
        {status.data && forms.length === 0 && <p>This booking does not need any forms.</p>}
        {status.data && forms.length > 0 && todo.length === 0 && <p><span className="badge paid">All signed</span> They are ready to check in.</p>}
        {todo[0] && (
          <section className="card" aria-labelledby="tablet-form">
            <h2 id="tablet-form" style={{ marginTop: 0 }}>{todo[0].title} <span className="muted small">version {todo[0].version}</span></h2>
            <WaiverFill key={todo[0].form_id} form={todo[0]} defaultName={b?.customer_name || ''} busy={busy || !status.data?.can_sign} error={error} showRelation submitLabel="Sign" onSubmit={(data) => sign(todo[0], data)} />
          </section>
        )}
        {todo.length > 1 && <p className="muted small" style={{ margin: 0 }}>{todo.length - 1} more after this one.</p>}
        <div className="actions"><button onClick={onClose}>{todo.length ? 'Close' : 'Done'}</button></div>
      </div>
    </Modal>
  );
}

// ---------- Signed copies ----------
function Signed({ d, contact, reload }: { d: any; contact: string; reload: () => void }) {
  const [open, setOpen] = useState('');
  const rows = contact ? d.signatures.filter((s: any) => s.contact_id === contact) : d.signatures;
  if (!d.can_edit) return <EmptyState icon="info" title="Signed forms are for the team" line="Viewers can see the forms in use but not the signed copies." />;
  return (
    <div className="stack">
      {contact && <p className="muted" style={{ margin: 0 }}>Showing one client. <Link href="/dashboard/scheduler/forms?tab=signed">Show everyone</Link></p>}
      <Table empty="Nothing signed yet" search="Search signed forms" rows={rows} columns={[
        { label: 'Client', render: (s) => <>{s.contact_id ? <Link href={`/dashboard/crm/contact/${s.contact_id}`}>{s.client || s.signed_name}</Link> : (s.client || s.signed_name)}<div className="muted small">Signed by {s.signed_name}</div></> },
        { label: 'Form', render: (s) => <>{s.title}<div className="muted small">Version {s.version}{!s.is_current && <span className="badge draft">older version</span>}</div></> },
        { label: 'Signed', render: (s) => <>{when(s.signed_at)}<div className="muted small">{METHOD_LABEL[s.method]}{s.witnessed_by_name ? `, witnessed by ${s.witnessed_by_name}` : ''}</div></> },
        { label: 'Status', hidePhone: true, render: (s) => s.revoked_at ? <span className="badge overdue">Withdrawn</span> : <span className="badge paid">Valid</span> },
        { label: 'Actions', render: (s) => <button onClick={() => setOpen(s.id)}>Open</button> }
      ]} />
      {open && <SignedCopy id={open} onClose={() => setOpen('')} onChanged={() => { setOpen(''); reload(); }} />}
    </div>
  );
}

function SignedCopy({ id, onClose, onChanged }: { id: string; onClose: () => void; onChanged?: () => void }) {
  const copy = useRpc<any>('scheduler', 'waiver_signature_get', { p_signature: id }, [id]);
  const { busy, run } = useSubmit();
  const s = copy.data;
  const revoke = () => run(async () => {
    const reason = window.prompt('Withdraw this signed form? It stays on file but no longer counts. Reason (optional):', '');
    if (reason === null) return;
    if (await act('scheduler', 'waiver_signature_revoke', { p_signature: id, p_reason: reason }, 'Withdrawn')) onChanged?.();
  });
  const remove = () => run(async () => {
    if (!(await confirmDialog('Delete this signed copy for good? This cannot be undone. Withdrawing keeps a record instead.'))) return;
    if (await act('scheduler', 'waiver_signature_delete', { p_signature: id }, 'Deleted')) onChanged?.();
  });
  return (
    <Modal title={s ? `${s.title}, version ${s.version}` : 'Signed form'} onClose={onClose}>
      <div className="stack">
        <ErrorNotice message={copy.error} onRetry={copy.reload} />
        {!s && !copy.error && <SkeletonTable rows={3} columns={2} />}
        {s && <>
          {s.version !== s.current_version && <p className="muted small" style={{ margin: 0 }}>The form is now on version {s.current_version}, so this copy no longer counts for new bookings.</p>}
          {s.revoked_at && <p className="error" style={{ margin: 0 }}>Withdrawn {when(s.revoked_at)}{s.revoked_by_name ? ` by ${s.revoked_by_name}` : ''}{s.revoke_reason ? `: ${s.revoke_reason}` : ''}</p>}
          <div className="facts">
            <div><div className="stat-label">Client</div>{s.contact_id ? <Link href={`/dashboard/crm/contact/${s.contact_id}`}>{s.client}</Link> : s.client}{s.signer_email && <div className="muted">{s.signer_email}</div>}</div>
            <div><div className="stat-label">Signed by</div>{s.signed_name}{s.signer_relation !== 'self' ? ` (${s.signer_relation})` : ''}</div>
            <div><div className="stat-label">When</div>{when(s.signed_at)}<div className="muted">{METHOD_LABEL[s.method]}{s.witnessed_by_name ? `, witnessed by ${s.witnessed_by_name}` : ''}</div></div>
            {s.booking_when && <div><div className="stat-label">Booking</div>{s.service}, {s.booking_when}</div>}
          </div>
          <AnswerList answers={s.answers} />
          <div className="card" style={{ maxHeight: 260, overflowY: 'auto', whiteSpace: 'pre-wrap' }} tabIndex={0} aria-label="Agreement text as signed">{s.agreement}</div>
          {s.signature_png
            ? <img src={s.signature_png} alt={`Signature of ${s.signed_name}`} style={{ maxWidth: '100%', maxHeight: 140, background: '#fff', border: '1px solid var(--border, #ddd)', borderRadius: 8 }} />
            : <p className="muted small" style={{ margin: 0 }}>Signed by typing their full name.</p>}
          <p className="muted small" style={{ margin: 0, wordBreak: 'break-all' }}>Wording fingerprint (SHA-256): {s.body_sha256}{s.sign_ip ? `. From ${s.sign_ip}` : ''}{s.sign_agent ? `, ${s.sign_agent}` : ''}</p>
          <div className="actions">
            {!s.revoked_at && <button className="danger ghost" disabled={busy} onClick={revoke}>Withdraw</button>}
            {s.can_delete && <button className="danger" disabled={busy} onClick={remove}>Delete</button>}
            <button onClick={() => window.print()}>Print</button>
            <button onClick={onClose}>Close</button>
          </div>
        </>}
      </div>
    </Modal>
  );
}

// ---------- Settings ----------
function Settings({ d, reload }: { d: any; reload: () => void }) {
  const [emailLink, setEmailLink] = useState<boolean>(!!d.settings.email_link);
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('scheduler', 'waiver_settings_save', { p_data: { email_link: emailLink } }, 'Settings saved')) reload();
  });
  return (
    <form className="stack card" onSubmit={save}>
      <h2 style={{ margin: 0 }}>How clients get their forms</h2>
      <ul className="muted" style={{ margin: 0 }}>
        <li>Online bookings: the forms show straight after booking, on the confirmation.</li>
        <li>Every booking has its own signing link. Copy it from To sign, or share the booking link.</li>
        <li>At the front desk: open To sign, choose Sign on tablet, and hand the device over.</li>
      </ul>
      <label className="check"><input type="checkbox" disabled={!d.can_manage} checked={emailLink} onChange={(e) => setEmailLink(e.target.checked)} /> Email the signing link after each booking that needs a form</label>
      {!d.email_connected && <p className="muted small" style={{ margin: 0 }}>Email is not connected yet, so nothing is sent. It uses the same sender as booking reminders.</p>}
      {d.can_manage ? <div className="actions"><button className="primary" disabled={busy} aria-busy={busy}>Save</button></div> : <p className="muted small" style={{ margin: 0 }}>Only owners and admins can change this.</p>}
    </form>
  );
}

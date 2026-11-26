import Link from 'next/link';
import { FormEvent, PointerEvent, useEffect, useRef, useState } from 'react';
import { Answers } from '@/components/SchedulerForms';
import { rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';

// Signed waivers and intake forms for bookings (Scheduler, Forms). One fill-and-sign form is shared by the
// public booking pages (no sign-in, the booking link is the key) and the check-in tablet (staff signed in).
// Signing follows Documents e-sign: type your full name and tick that you agree; drawing a signature is optional.

export type WaiverForm = {
  form_id: string; title: string; kind: string; description?: string | null; version: number; signed: boolean;
  signed_at?: string | null; older_version_signed?: boolean; on_missing?: string; frequency?: string;
  questions?: any[]; agreement?: string;
};

export type WaiverData = { answers: Record<string, string>; signed_name: string; agree: boolean; signature: string | null; relation: string };

export const KIND_LABEL: Record<string, string> = { waiver: 'Waiver', intake: 'Intake form', consent: 'Consent form' };
export const FREQUENCY_LABEL: Record<string, string> = { once: 'Once', yearly: 'Every year', every_booking: 'Every booking' };
export const METHOD_LABEL: Record<string, string> = { online: 'When booking online', link: 'From the booking link', tablet: 'On the tablet at check-in' };

// A small drawing pad. It hands back a PNG data URL, or null when it is empty.
export function SignaturePad({ onChange, disabled }: { onChange: (png: string | null) => void; disabled?: boolean }) {
  const canvas = useRef<HTMLCanvasElement>(null);
  const drawing = useRef(false);
  const [empty, setEmpty] = useState(true);

  useEffect(() => {
    const el = canvas.current;
    if (!el) return;
    const ratio = window.devicePixelRatio || 1;
    el.width = el.offsetWidth * ratio;
    el.height = el.offsetHeight * ratio;
    const ctx = el.getContext('2d');
    if (ctx) { ctx.scale(ratio, ratio); ctx.lineWidth = 2.2; ctx.lineCap = 'round'; ctx.lineJoin = 'round'; ctx.strokeStyle = '#111'; }
  }, []);

  const point = (e: PointerEvent<HTMLCanvasElement>) => {
    const box = e.currentTarget.getBoundingClientRect();
    return { x: e.clientX - box.left, y: e.clientY - box.top };
  };
  const down = (e: PointerEvent<HTMLCanvasElement>) => {
    if (disabled) return;
    const ctx = e.currentTarget.getContext('2d');
    if (!ctx) return;
    e.currentTarget.setPointerCapture(e.pointerId);
    drawing.current = true;
    const { x, y } = point(e);
    ctx.beginPath();
    ctx.moveTo(x, y);
  };
  const move = (e: PointerEvent<HTMLCanvasElement>) => {
    if (!drawing.current) return;
    const ctx = e.currentTarget.getContext('2d');
    if (!ctx) return;
    const { x, y } = point(e);
    ctx.lineTo(x, y);
    ctx.stroke();
  };
  const up = () => {
    if (!drawing.current || !canvas.current) return;
    drawing.current = false;
    setEmpty(false);
    onChange(canvas.current.toDataURL('image/png'));
  };
  const clear = () => {
    const el = canvas.current;
    const ctx = el?.getContext('2d');
    if (!el || !ctx) return;
    ctx.clearRect(0, 0, el.width, el.height);
    setEmpty(true);
    onChange(null);
  };

  return (
    <div className="stack" style={{ gap: 6 }}>
      <canvas ref={canvas} aria-label="Draw your signature (optional)" role="img"
        style={{ width: '100%', height: 140, border: '1px dashed var(--border, #c8c8c8)', borderRadius: 8, background: '#fff', touchAction: 'none', cursor: 'crosshair' }}
        onPointerDown={down} onPointerMove={move} onPointerUp={up} onPointerLeave={up} />
      <div className="row-actions">
        <span className="muted small">{empty ? 'Draw with your finger or mouse (optional).' : 'Signature drawn.'}</span>
        {!empty && <button type="button" className="small" onClick={clear}>Clear</button>}
      </div>
    </div>
  );
}

// Fill in one form and sign it
export function WaiverFill({ form, defaultName = '', busy, error, onSubmit, submitLabel = 'Sign', showRelation = false }: {
  form: WaiverForm; defaultName?: string; busy?: boolean; error?: string; submitLabel?: string; showRelation?: boolean;
  onSubmit: (data: WaiverData) => void;
}) {
  const [answers, setAnswers] = useState<Record<string, string>>({});
  const [name, setName] = useState(defaultName);
  const [agree, setAgree] = useState(false);
  const [signature, setSignature] = useState<string | null>(null);
  const [relation, setRelation] = useState('self');
  const submit = (event: FormEvent) => {
    event.preventDefault();
    onSubmit({ answers, signed_name: name.trim(), agree, signature, relation });
  };
  return (
    <form className="stack" onSubmit={submit} aria-label={`Sign ${form.title}`}>
      {form.older_version_signed && <p className="muted small" style={{ margin: 0 }}>This form has changed since you last signed it, so please read it again and sign the new version.</p>}
      {form.description && <p style={{ margin: 0, whiteSpace: 'pre-wrap' }}>{form.description}</p>}
      <Answers online questions={form.questions || []} value={answers} onChange={setAnswers} />
      {form.agreement && (
        <div className="card" style={{ maxHeight: 280, overflowY: 'auto', whiteSpace: 'pre-wrap' }} tabIndex={0} aria-label="Agreement text">{form.agreement}</div>
      )}
      <label className="check"><input type="checkbox" checked={agree} onChange={(e) => setAgree(e.target.checked)} required /> I have read this and agree, and I am signing it electronically</label>
      <div className="form-grid">
        <label>Your full name<input required minLength={2} maxLength={200} autoComplete="name" value={name} onChange={(e) => setName(e.target.value)} /></label>
        {showRelation && (
          <label>Signing as
            <select value={relation} onChange={(e) => setRelation(e.target.value)}>
              <option value="self">The client</option>
              <option value="parent or guardian">Parent or guardian</option>
              <option value="carer">Carer</option>
            </select>
          </label>
        )}
      </div>
      <SignaturePad onChange={setSignature} disabled={busy} />
      {error && <p className="error" role="alert">{error}</p>}
      <div className="actions"><button className="primary" disabled={busy || !agree} aria-busy={busy}>{busy ? 'Signing…' : submitLabel}</button></div>
    </form>
  );
}

const publicCall = async (name: string, args: Record<string, unknown>) => {
  const { data, error } = await getSupabase().rpc(name, args);
  if (error) throw new Error(error.message || 'That didn’t work. Please try again.');
  return data;
};

// The client's own forms for one booking, reached by the booking link. Used on /book/forms/[token] and right
// after booking on the public page (onBooking). Renders nothing when the booking needs no forms.
export function BookingForms({ token, onBooking = false, compact = false }: { token: string; onBooking?: boolean; compact?: boolean }) {
  const [info, setInfo] = useState<any>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState('');
  const [signError, setSignError] = useState('');
  const { busy, run } = useSubmit();

  const load = () => publicCall('booking_forms', { p_token: token }).then((data) => { setInfo(data); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { if (token) load(); }, [token]); // eslint-disable-line react-hooks/exhaustive-deps

  const forms: WaiverForm[] = info?.forms || [];
  const todo = forms.filter((f) => !f.signed);
  useEffect(() => { if (!open && todo.length) setOpen(todo[0].form_id); }, [info]); // eslint-disable-line react-hooks/exhaustive-deps

  if (error && !compact) return <p className="error" role="alert">{error}</p>;
  if (!info || forms.length === 0) return null;

  const sign = (form: WaiverForm, data: WaiverData) => run(async () => {
    setSignError('');
    try {
      await publicCall('booking_form_sign', { p_token: token, p_form: form.form_id, p_data: { ...data, on_booking: onBooking } });
      setOpen('');
      await load();
    } catch (err: any) {
      setSignError(err.message);
    }
  });

  return (
    <section className="stack" aria-labelledby="forms-head" style={{ textAlign: 'left' }}>
      <h2 id="forms-head" style={{ marginBottom: 0 }}>{todo.length ? `${todo.length === 1 ? 'One form' : `${todo.length} forms`} to sign before your visit` : 'Your forms are signed'}</h2>
      {todo.length > 0 && <p className="muted" style={{ margin: 0 }}>{info.company} asks you to sign {todo.length === 1 ? 'this' : 'these'} before {info.service} on {info.when}. You can do it now or later from your booking link.</p>}
      {!info.open && <p className="muted">This booking is cancelled, so there is nothing to sign.</p>}
      <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
        {forms.map((form) => (
          <li key={form.form_id} className="card">
            <div className="row-actions" style={{ justifyContent: 'space-between' }}>
              <strong>{form.title}</strong>
              {form.signed
                ? <span className="badge paid">Signed</span>
                : info.open && open !== form.form_id && <button type="button" className="small" onClick={() => { setSignError(''); setOpen(form.form_id); }}>Read and sign</button>}
            </div>
            <span className="muted small">{KIND_LABEL[form.kind] || 'Form'}, version {form.version}</span>
            {!form.signed && info.open && open === form.form_id && (
              <div style={{ marginTop: 12 }}>
                <WaiverFill form={form} defaultName={info.name || ''} busy={busy} error={signError} showRelation onSubmit={(data) => sign(form, data)} />
              </div>
            )}
          </li>
        ))}
      </ul>
    </section>
  );
}

// One line for staff on a booking: which forms it needs and whether they are signed, with a way to sign on the tablet
export function BookingFormsLine({ bookingId }: { bookingId: string }) {
  const [data, setData] = useState<any>(null);
  useEffect(() => {
    let live = true;
    rpc<any>('scheduler', 'waiver_booking_status', { p_booking: bookingId }).then((d) => { if (live) setData(d); }).catch(() => undefined);
    return () => { live = false; };
  }, [bookingId]);
  const forms: WaiverForm[] = data?.forms || [];
  if (!forms.length) return null;
  const missing = forms.filter((f) => !f.signed);
  return (
    <div>
      <div className="stat-label">Forms</div>
      {forms.map((f) => (
        <div key={f.form_id}>
          {f.title} <span className={`badge ${f.signed ? 'paid' : f.on_missing === 'block' ? 'failed' : 'draft'}`}>{f.signed ? 'signed' : f.on_missing === 'block' ? 'needed to check in' : 'not signed'}</span>
        </div>
      ))}
      {missing.length > 0 && data.can_sign && <Link href={`/dashboard/scheduler/forms?booking=${bookingId}`}>Sign on the tablet</Link>}
    </div>
  );
}

// Signed forms on a client record (CRM contact). Shows nothing for companies that use no forms.
export function ClientForms({ contactId }: { contactId: string }) {
  const [data, setData] = useState<any>(null);
  useEffect(() => {
    let live = true;
    rpc<any>('scheduler', 'waiver_client_forms', { p_contact: contactId }).then((d) => { if (live) setData(d); }).catch(() => undefined);
    return () => { live = false; };
  }, [contactId]);
  if (!data || (!data.has_forms && !data.signatures.length)) return null;
  const rows: any[] = data.signatures;
  return (
    <div className="card table-wrap">
      <div className="row-actions" style={{ justifyContent: 'space-between' }}>
        <h2 style={{ margin: 0 }}>Signed forms</h2>
        {data.can_open && rows.length > 0 && <Link href={`/dashboard/scheduler/forms?tab=signed&contact=${contactId}`}>Open signed copies</Link>}
      </div>
      {rows.length === 0 ? <p className="muted">No waivers or intake forms signed yet.</p> : (
        <table>
          <tbody>
            {rows.map((s) => (
              <tr key={s.id}>
                <td className="wrap">{s.title} <span className="muted small">version {s.version}</span></td>
                <td>{new Date(s.signed_at).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' })}<div className="muted small">{METHOD_LABEL[s.method]}</div></td>
                <td>{s.revoked_at ? <span className="badge overdue">withdrawn</span> : s.is_current ? <span className="badge paid">current</span> : <span className="badge draft">older version</span>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  );
}

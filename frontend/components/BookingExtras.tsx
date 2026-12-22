import { FormEvent, useState } from 'react';
import Link from 'next/link';
import Attachments from '@/components/Attachments';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Extra pieces for bookings (migration 9100): approve or decline, CRM task or lead, files, stars.

export const Stars = ({ value }: { value: number }) => (
  <span role="img" aria-label={`${value} of 5 stars`} style={{ letterSpacing: 1, whiteSpace: 'nowrap' }}>
    <span aria-hidden="true">{'★'.repeat(value)}<span className="muted">{'★'.repeat(5 - value).replace(/★/g, '☆')}</span></span>
  </span>
);

export const VIDEO_NAMES: Record<string, string> = { zoom: 'Zoom', google_meet: 'Google Meet', teams: 'Microsoft Teams', custom_link: 'Your meeting room' };

// What the customer needs to know about a video link. The built-in rooms run on Jitsi Meet.
export const videoNote = (url: string) => (/^https:\/\/meet\.jit\.si\//.test(url) ? 'Calls run on Jitsi Meet, a free video service. ' : '');

// The time is held until someone answers. Declining cancels it and tells the customer.
export function ApprovalBar({ booking, onDone }: { booking: any; onDone: () => void }) {
  const [note, setNote] = useState('');
  const [declining, setDeclining] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const decide = (approve: boolean) => run(async () => {
    try {
      await rpc('scheduler', 'decide_booking', { p_booking: booking.id, p_approve: approve, p_note: approve ? null : note });
      toast.success(approve ? `${booking.customer_name} is approved` : `${booking.customer_name} was declined`);
      onDone();
    } catch (err: any) {
      setError(err.message);
    }
  });
  return (
    <div className="stack" style={{ gap: 8 }}>
      {declining && (
        <label>Message to the customer (optional)
          <textarea rows={2} maxLength={500} autoFocus value={note} onChange={(e) => setNote(e.target.value)} />
        </label>
      )}
      <div className="row-actions">
        {!declining && <button type="button" className="primary" disabled={busy} aria-label={`Approve ${booking.customer_name}`} onClick={() => decide(true)}>Approve</button>}
        {!declining && <button type="button" disabled={busy} aria-label={`Decline ${booking.customer_name}`} onClick={() => setDeclining(true)}>Decline</button>}
        {declining && <button type="button" className="danger" disabled={busy} onClick={() => decide(false)}>Decline and free the time</button>}
        {declining && <button type="button" disabled={busy} onClick={() => setDeclining(false)}>Back</button>}
      </div>
      {error && <p className="error" role="alert">{error}</p>}
    </div>
  );
}

// A CRM task or lead from a booking, and private files for the team
export function BookingFollowOn({ booking, canEdit }: { booking: any; canEdit: boolean }) {
  const [task, setTask] = useState<{ subject: string; due: string } | null>(null);
  const [leadId, setLeadId] = useState<string>(booking.lead_id || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const act = (work: () => Promise<void>) => run(async () => {
    try { setError(''); await work(); } catch (err: any) { setError(err.message); }
  });
  const addTask = (event: FormEvent) => {
    event.preventDefault();
    act(async () => {
      await rpc('scheduler', 'booking_task', { p_booking: booking.id, p_subject: task?.subject, p_due: task?.due || null });
      setTask(null);
      toast.success('Task added to CRM');
    });
  };
  const addLead = () => act(async () => {
    const made: any = await rpc('scheduler', 'booking_lead', { p_booking: booking.id });
    setLeadId(made.id);
    toast.success(made.existing ? 'Already a lead, now linked' : 'Lead added to CRM');
  });
  return (
    <>
      {canEdit && (
        <div className="row-actions" style={{ marginTop: 12 }}>
          {!task && <button type="button" onClick={() => setTask({ subject: `Follow up with ${booking.customer_name}`, due: '' })}>Add a task</button>}
          {leadId ? <Link className="button" href="/dashboard/crm/leads">Open leads</Link>
            : <button type="button" disabled={busy} onClick={addLead}>Make a lead</button>}
        </div>
      )}
      {task && (
        <form onSubmit={addTask} className="card" style={{ marginTop: 12 }}>
          <div className="form-grid">
            <label>What needs doing<input required maxLength={300} value={task.subject} onChange={(e) => setTask({ ...task, subject: e.target.value })} /></label>
            <label>Due (optional)<input type="date" value={task.due} onChange={(e) => setTask({ ...task, due: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button className="primary" disabled={busy}>Add task</button>
            <button type="button" onClick={() => setTask(null)}>Cancel</button>
          </div>
        </form>
      )}
      {error && <p className="error" role="alert">{error}</p>}
      <Attachments recordType="booking" recordId={booking.id} comments={false} />
    </>
  );
}

// The customer's own stars and comment, on their booking link
export function ReviewForm({ booking, onSend }: { booking: any; onSend: (rating: number, comment: string) => Promise<void> }) {
  const [rating, setRating] = useState<number>(booking.review?.rating || 0);
  const [comment, setComment] = useState<string>(booking.review?.comment || '');
  const [error, setError] = useState('');
  const [saved, setSaved] = useState(false);
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!rating) { setError('Choose 1 to 5 stars'); return; }
    run(async () => {
      try { await onSend(rating, comment); setError(''); setSaved(true); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <form onSubmit={submit} className="stack" style={{ gap: 10 }}>
      <fieldset style={{ border: 0, margin: 0, padding: 0 }}>
        <legend style={{ fontWeight: 650, padding: 0, marginBottom: 6 }}>How was it?</legend>
        <div className="row-actions" style={{ justifyContent: 'flex-start' }}>
          {[1, 2, 3, 4, 5].map((n) => (
            <button key={n} type="button" aria-pressed={rating === n} aria-label={`${n} star${n === 1 ? '' : 's'}`}
              style={{ fontSize: 22, lineHeight: 1, padding: '8px 10px', minWidth: 44 }} onClick={() => { setRating(n); setSaved(false); }}>
              {n <= rating ? '★' : '☆'}
            </button>
          ))}
        </div>
      </fieldset>
      <label>Anything to add? (optional)<textarea rows={3} maxLength={1000} value={comment} onChange={(e) => { setComment(e.target.value); setSaved(false); }} /></label>
      {error && <p className="error" role="alert">{error}</p>}
      {saved ? <p className="notice" role="status" style={{ margin: 0 }}>Thank you, {booking.company} can see your review.</p>
        : <div><button className="primary" disabled={busy}>{booking.review ? 'Change my review' : 'Send review'}</button></div>}
    </form>
  );
}

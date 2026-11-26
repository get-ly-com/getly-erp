import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { plainError } from '@/lib/plainError';
import useSubmit from '@/lib/useSubmit';

// One "Email" button for customer documents (migration 910). It shows the email before it goes, lets you change the
// address and add a short note, and lists what was already sent. Emails go out within 5 minutes through the same
// queue as payment receipts. Remittance advice goes to every supplier in a paid payment run at once.

export type DocumentEmailKind = 'invoice' | 'quote' | 'statement' | 'credit_note' | 'remittance';

type Sent = { to: string; status: string; error: string | null; at: string; subject: string };
type Recipient = { vendor_id: string; name: string; to: string | null; total: number; currency: string | null };
type Compose = {
  to?: string | null; name?: string | null; subject: string; body: string; blocked: string | null;
  marks_sent?: boolean; history: Sent[]; recipients?: Recipient[];
};

const STATUS: Record<string, string> = { queued: 'Waiting to send', sending: 'Sending', sent: 'Sent', failed: 'Failed' };
const NOUN: Record<DocumentEmailKind, string> = {
  invoice: 'invoice', quote: 'quote', statement: 'statement', credit_note: 'credit note', remittance: 'remittance advice'
};

export default function DocumentEmail({ kind, refId, from, to, label, className, onSent }: {
  kind: DocumentEmailKind; refId: string; from?: string; to?: string; label?: string; className?: string; onSent?: () => void;
}) {
  const [open, setOpen] = useState(false);
  return (
    <>
      <button type="button" className={className} onClick={() => setOpen(true)}>{label || 'Email'}</button>
      {open && <EmailDialog kind={kind} refId={refId} from={from} to={to} onClose={() => setOpen(false)} onSent={onSent} />}
    </>
  );
}

function EmailDialog({ kind, refId, from, to, onClose, onSent }: {
  kind: DocumentEmailKind; refId: string; from?: string; to?: string; onClose: () => void; onSent?: () => void;
}) {
  const [data, setData] = useState<Compose | null>(null);
  const [error, setError] = useState('');
  const [address, setAddress] = useState('');
  const [note, setNote] = useState('');
  const { busy, run } = useSubmit();
  const noun = NOUN[kind];

  const load = () => rpc<Compose>('accounting', 'doc_email_compose', { p_kind: kind, p_ref: refId, p_from: from || null, p_to: to || null })
    .then((res) => { setData(res); setAddress((current) => current || res.to || ''); setError(''); })
    .catch((err) => setError(err.message));
  useEffect(() => { load(); }, [kind, refId, from, to]);

  const send = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        if (kind === 'remittance') {
          const res = await rpc<{ queued: number; skipped: { name: string; reason: string }[] }>('accounting', 'remittance_send', { p_run: refId, p_message: note || null });
          const skipped = res.skipped.map((s) => `${s.name} (${s.reason.toLowerCase()})`).join(', ');
          if (res.queued) toast.success(`Remittance advice queued for ${res.queued} ${res.queued === 1 ? 'supplier' : 'suppliers'}`, { detail: skipped ? `Not sent: ${skipped}.` : 'It goes out within 5 minutes.' });
          else toast.error(skipped ? `Nothing sent. ${skipped}.` : 'Nothing to send');
        } else {
          const res = await rpc<{ to: string; marked_sent: boolean }>('accounting', 'doc_email_send', {
            p_kind: kind, p_ref: refId, p_to: address, p_message: note || null, p_from: from || null, p_to_date: to || null
          });
          toast.success(`${noun.charAt(0).toUpperCase()}${noun.slice(1)} queued`, { detail: `It goes to ${res.to} within 5 minutes.${res.marked_sent ? ' The quote is now marked sent.' : ''}` });
        }
        onSent?.();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const preview = data ? (note.trim() ? data.body.replace(/^(Dear [^\n]*\n\n)[^\n]*/, `$1${note.trim()}`) : data.body) : '';
  const noAddress = kind === 'remittance' ? !(data?.recipients || []).some((r) => r.to) : !address.trim();

  return (
    <Modal title={`Email ${noun}`} onClose={onClose}>
      {!data && !error && <SkeletonText lines={6} />}
      {!data && error && <ErrorNotice title="The email could not be prepared" message={error} onRetry={() => { setError(''); load(); }} />}
      {data && (
        <form onSubmit={send}>
          {data.blocked && <p className="muted" role="note">{data.blocked}</p>}
          {kind === 'remittance' ? (
            <div>
              <p className="muted">One email goes to each supplier in this run.</p>
              <ul>
                {(data.recipients || []).map((r) => (
                  <li key={r.vendor_id} className="wrap">{r.name}: {money(r.total, r.currency || undefined)}, {r.to ? r.to : <span className="muted">no email address, so it is skipped</span>}</li>
                ))}
              </ul>
            </div>
          ) : (
            <label>To<input type="email" required value={address} onChange={(e) => setAddress(e.target.value)} placeholder="name@example.com" /></label>
          )}
          <label style={{ marginTop: 12 }}>Your note (optional, replaces the opening line)
            <textarea rows={2} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} />
          </label>
          <p style={{ marginTop: 12 }}><strong>Subject:</strong> <span className="wrap">{data.subject}</span></p>
          <pre className="wrap" style={{ whiteSpace: 'pre-wrap', maxHeight: 260, overflow: 'auto', fontFamily: 'inherit', margin: 0 }}>{preview}</pre>
          {data.marks_sent && <p className="muted">Sending this quote marks it sent.</p>}
          {data.history.length > 0 && (
            <>
              <p style={{ marginTop: 12 }}><strong>Already sent</strong></p>
              <ul>
                {data.history.map((m, n) => (
                  <li key={n} className="muted wrap">{STATUS[m.status] || m.status} to {m.to}, {formatDate(m.at)}{m.error ? `: ${plainError(m.error)}` : ''}</li>
                ))}
              </ul>
            </>
          )}
          <ErrorNotice message={error} />
          <div className="form-actions">
            <button className="primary" disabled={busy || Boolean(data.blocked) || noAddress}>Send</button>
            <button type="button" onClick={onClose}>Cancel</button>
          </div>
        </form>
      )}
    </Modal>
  );
}

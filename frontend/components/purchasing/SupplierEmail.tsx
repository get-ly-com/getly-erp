import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { plainError } from '@/lib/plainError';
import { isMissingFunction } from '@/lib/purchaseOrder';
import useSubmit from '@/lib/useSubmit';

// Emails a purchase order or a request for quotes to suppliers (migration 9162). Shows the email first, lets you fill in a
// missing address, and lists what was already sent. Each supplier gets their own private link.

type Kind = 'purchase_order' | 'rfq';
type Recipient = { vendor_id: string; name: string; to: string | null; quoted: boolean; emailed: boolean };
type Compose = {
  subject: string;
  body: string;
  blocked: string | null;
  recipients: Recipient[];
  history: { to: string; status: string; error: string | null; at: string }[];
};
type Choice = { on: boolean; to: string };

const STATUS: Record<string, string> = {
  queued: 'Waiting to send',
  sending: 'Sending',
  sent: 'Sent',
  failed: 'Failed',
};
const message = (err: unknown) => (err instanceof Error ? err.message : String(err));

export default function SupplierEmail({
  kind,
  refId,
  title,
  onClose,
  onSent,
}: {
  kind: Kind;
  refId: string;
  title: string;
  onClose: () => void;
  onSent?: () => void;
}) {
  const [data, setData] = useState<Compose | null>(null);
  const [choices, setChoices] = useState<Record<string, Choice>>({});
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = () =>
    rpc<Compose>('accounting', 'supplier_email_compose', { p_kind: kind, p_ref: refId })
      .then((res) => {
        setData(res);
        setError('');
        const single = res.recipients.length === 1;
        setChoices(
          Object.fromEntries(
            res.recipients.map((r) => [
              r.vendor_id,
              { on: single || (Boolean(r.to) && !r.quoted && !r.emailed), to: r.to || '' },
            ]),
          ),
        );
      })
      .catch((err) => setError(isMissingFunction(err) ? 'Emailing suppliers isn’t switched on yet.' : message(err)));
  useEffect(() => {
    load();
  }, [kind, refId]);

  const chosen = (data?.recipients || []).filter((r) => choices[r.vendor_id]?.on);
  const change = (id: string, patch: Partial<Choice>) =>
    setChoices((old) => ({ ...old, [id]: { ...old[id], ...patch } }));

  const send = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const res = await rpc<{ queued: number }>('accounting', 'supplier_email_send', {
          p_kind: kind,
          p_ref: refId,
          p_message: note.trim() || null,
          p_recipients: chosen.map((r) => ({ vendor_id: r.vendor_id, to: choices[r.vendor_id].to.trim() })),
        });
        toast.success(`Email queued for ${res.queued} ${res.queued === 1 ? 'supplier' : 'suppliers'}`, {
          detail: 'It goes out within 5 minutes.',
        });
        onSent?.();
        onClose();
      } catch (err) {
        setError(message(err));
      }
    });
  };

  const preview = data
    ? note.trim()
      ? data.body.replace(/^(Dear [^\n]*\n\n)[^\n]*/, (_all, dear: string) => `${dear}${note.trim()}`)
      : data.body
    : '';

  return (
    <Modal title={title} onClose={onClose}>
      {!data && !error && <SkeletonText lines={6} />}
      {!data && error && (
        <ErrorNotice
          title="The email could not be prepared"
          message={error}
          onRetry={() => {
            setError('');
            load();
          }}
        />
      )}
      {data && (
        <form onSubmit={send}>
          {data.blocked && (
            <p className="muted" role="note">
              {data.blocked}
            </p>
          )}
          <div className="stack" style={{ gap: 8 }}>
            {data.recipients.map((r) => {
              const choice = choices[r.vendor_id] || { on: false, to: '' };
              return (
                <div
                  key={r.vendor_id}
                  style={{
                    display: 'grid',
                    gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))',
                    gap: 8,
                    alignItems: 'center',
                  }}
                >
                  <label className="check">
                    <input
                      type="checkbox"
                      checked={choice.on}
                      onChange={(e) => change(r.vendor_id, { on: e.target.checked })}
                    />
                    <span>
                      {r.name}
                      {(r.quoted || r.emailed) && (
                        <span className="muted small"> {r.quoted ? 'has quoted' : 'already emailed'}</span>
                      )}
                    </span>
                  </label>
                  <input
                    type="email"
                    aria-label={`Email address for ${r.name}`}
                    placeholder="name@example.com"
                    maxLength={200}
                    required={choice.on}
                    value={choice.to}
                    onChange={(e) => change(r.vendor_id, { to: e.target.value, on: true })}
                  />
                </div>
              );
            })}
          </div>
          <label style={{ marginTop: 12 }}>
            Your note (optional, replaces the opening line)
            <textarea rows={2} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} />
          </label>
          <p style={{ marginTop: 12 }}>
            <strong>Subject:</strong> <span className="wrap">{data.subject}</span>
          </p>
          <pre
            className="wrap"
            style={{ whiteSpace: 'pre-wrap', maxHeight: 260, overflow: 'auto', fontFamily: 'inherit', margin: 0 }}
          >
            {preview}
          </pre>
          {data.history.length > 0 && (
            <>
              <p style={{ marginTop: 12 }}>
                <strong>Already sent</strong>
              </p>
              <ul>
                {data.history.map((m, n) => (
                  <li key={n} className="muted wrap">
                    {STATUS[m.status] || m.status} to {m.to}, {formatDate(m.at)}
                    {m.error ? `: ${plainError(m.error)}` : ''}
                  </li>
                ))}
              </ul>
            </>
          )}
          <ErrorNotice message={error} />
          <div className="form-actions">
            <button className="primary" disabled={busy || Boolean(data.blocked) || chosen.length === 0}>
              {chosen.length > 1 ? `Send ${chosen.length} emails` : 'Send'}
            </button>
            <button type="button" onClick={onClose}>
              Cancel
            </button>
          </div>
        </form>
      )}
    </Modal>
  );
}

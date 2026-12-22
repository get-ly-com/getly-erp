import { useState } from 'react';
import SecureCompose, { SecureModal, SecurePayload, SecureResult, SecureRules, Unsaved } from '@/components/SecureCompose';

// Secure messages in the customer portal (migration 8790): the page of its own, the button on a request, and the
// record of what was sent. The record says who and when, never the link or the message.

export type SecureLog = { ticket: number | null; at: string; mine: boolean; line: string; state: 'active' | 'read' | 'expired' | 'deleted' };
export type PortalSecureInfo = {
  page: boolean; tickets: boolean; email_full_link: boolean; default_days: number | null; default_burn: boolean;
  page_rules: SecureRules; ticket_rules: SecureRules; recipients: { id: string; name: string | null; email: string }[]; log: SecureLog[];
};
type Post = (body: Record<string, unknown>) => Promise<any>;

const STATE: Record<SecureLog['state'], string> = { active: 'link still works', read: 'read and deleted', expired: 'ran out', deleted: 'deleted' };
const when = (iso: string) => new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });

export function SecureLines({ log }: { log: SecureLog[] }) {
  if (!log.length) return null;
  return <>{log.map((l, i) => <div key={i} className="muted small">{l.line} {when(l.at)}, {STATE[l.state]}</div>)}</>;
}

const compose = (info: PortalSecureInfo, rules: SecureRules, post: Post, extra: Record<string, unknown>) => ({
  rules, defaultDays: info.default_days, defaultBurn: info.default_burn, emailFullLink: info.email_full_link,
  send: (payload: SecurePayload): Promise<SecureResult> => post({ action: 'secure', ...payload, ...extra })
});

export function SecurePage({ info, company, post, onSent, onUnsaved }: { info: PortalSecureInfo; company: string; post: Post; onSent: () => void; onUnsaved: (what: Unsaved) => void }) {
  const [recipient, setRecipient] = useState(info.recipients[0]?.id || '');
  const [reference, setReference] = useState('');
  const mine = info.log.filter((l) => l.ticket === null);
  return (
    <div style={{ display: 'grid', gap: 'var(--s-4)', maxWidth: 640 }}>
      <section className="card">
        <h3 style={{ marginTop: 0 }}>Send {company} a secure message</h3>
        <p className="muted">Use this for passwords, keys and other details that shouldn’t sit in an email.</p>
        <SecureCompose {...compose(info, info.page_rules, post, { recipient, reference })} onDone={onSent} onUnsaved={onUnsaved} before={(
          <>
            <label>Who should get it?
              <select required value={recipient} onChange={(e) => setRecipient(e.target.value)}>
                {info.recipients.map((r) => <option key={r.id} value={r.id}>{r.name ? `${r.name} (${r.email})` : r.email}</option>)}
              </select>
            </label>
            <label>What is it about? (optional)
              <input maxLength={200} value={reference} onChange={(e) => setReference(e.target.value)} />
              <span className="muted small">This line isn’t encrypted, so don’t put the secret here.</span>
            </label>
          </>
        )} />
      </section>
      {mine.length > 0 && <section className="card"><h3 style={{ marginTop: 0 }}>Sent before</h3><SecureLines log={mine} /></section>}
    </div>
  );
}

export function SecureTicketModal({ info, ticket, post, onClose }: { info: PortalSecureInfo; ticket: { number: number; subject: string }; post: Post; onClose: () => void }) {
  return (
    <SecureModal title={`Secure message for request #${ticket.number}`} onClose={onClose} {...compose(info, info.ticket_rules, post, { ticket: String(ticket.number) })}
      before={<p style={{ margin: 0 }}>This goes to the person handling “{ticket.subject}”.</p>} />
  );
}

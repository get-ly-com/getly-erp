import { Fragment, useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { post } from '@/lib/connectClient';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/crm.module.css';

// Emails sent to one contact or lead from the CRM, with what happened to each: opened, clicked,
// replied (migration 872). Replies found in Gmail, Outlook or the shared inbox also land on the
// timeline below as a "Reply" entry and stop the contact's sequences.

type Ev = { kind: 'opened' | 'clicked' | 'replied'; at: string; url: string | null; source: string | null };
type Email = {
  id: string; subject: string; to_address: string; status: string; created_at: string; sent_at: string | null; tracked: boolean;
  opened_at: string | null; open_count: number; clicked_at: string | null; click_count: number; replied_at: string | null; reply_source: string | null; events: Ev[];
};
type Data = { tracking: { track_opens: boolean; track_clicks: boolean; detect_replies: boolean }; emails: Email[] };

const SOURCE: Record<string, string> = { gmail: 'in Gmail', outlook: 'in Outlook', inbox: 'in the shared inbox', manual: 'marked by hand' };

const when = (value: string | null) => {
  if (!value) return '';
  const d = new Date(value);
  return `${formatDate(value)} ${d.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}`;
};

export function EmailBadges({ email }: { email: Pick<Email, 'opened_at' | 'clicked_at' | 'replied_at' | 'open_count' | 'click_count' | 'tracked' | 'status'> }) {
  if (email.status === 'failed') return <span className="badge failed">Not sent</span>;
  return (
    <span className="row-actions" style={{ gap: 4, flexWrap: 'wrap' }}>
      {email.replied_at && <span className="badge won">Replied</span>}
      {email.clicked_at && <span className="badge active">Clicked{email.click_count > 1 ? ` ${email.click_count}x` : ''}</span>}
      {email.opened_at && <span className="badge open" title="Opens are a hint only. Some mail apps open every email on their own.">Opened{email.open_count > 1 ? ` ${email.open_count}x` : ''}</span>}
      {!email.replied_at && !email.clicked_at && !email.opened_at && <span className="badge">{email.tracked ? 'No opens yet' : 'Sent'}</span>}
    </span>
  );
}

export default function EmailTracking({ contactId, leadId }: { contactId?: string; leadId?: string }) {
  const [data, setData] = useState<Data | null>(null);
  const [open, setOpen] = useState<string | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc<Data>('crm', 'record_emails', { p_contact: contactId || null, p_lead: leadId || null }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [contactId, leadId]);
  useEffect(() => { load(); }, [load]);

  const markReplied = (email: Email) => run(async () => {
    try {
      await rpc('crm', 'mark_email_replied', { p_email: email.id });
      toast.success('Marked as replied', { detail: 'Their sequences have stopped.' });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const check = () => run(async () => {
    try {
      const r = await post<any>('/api/crm/email-replies');
      if (r.off) toast.info('Reply detection is off in CRM settings');
      else if (!r.connected) toast.info('Connect Gmail or Outlook to look for replies', { detail: 'Integrations, Connectors. Until then, use Mark replied.' });
      else if (!r.checked) toast.info('Your mailbox is connected for sending only', { detail: 'Reply checks need read access, which the connector does not ask for yet. Use Mark replied for now.' });
      else toast.success(r.replies ? `${r.replies} new ${r.replies === 1 ? 'reply' : 'replies'} found` : 'No new replies');
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  if (error) return <div className="card"><p className="error">{error}</p></div>;
  if (!data) return null;
  const emails = data.emails;
  const t = data.tracking;

  return (
    <div className="card table-wrap">
      <div className={styles.cardHead}>
        <h2>Emails sent</h2>
        {emails.length > 0 && t.detect_replies && <button className="small" disabled={busy} onClick={check}>Check for replies</button>}
      </div>
      {emails.length > 0 && (
        <p className="muted small" style={{ marginTop: 0 }}>
          {t.track_opens || t.track_clicks
            ? `Tracking ${[t.track_opens && 'opens', t.track_clicks && 'clicks'].filter(Boolean).join(' and ')}. Opens are a hint only: Apple Mail and some company filters open every email on their own, so a reply or a click is the surer sign.`
            : 'Open and click tracking is off for your company (CRM settings, Email).'}
        </p>
      )}
      {emails.length === 0 ? (
        <EmptyState compact icon="mail" title="No emails sent yet" line="Emails sent with Send email show here with opens, clicks and replies." />
      ) : (
        <table>
          <thead><tr><th>Subject</th><th className={styles.hideSm}>Sent</th><th>Result</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {emails.map((email) => (
              <Fragment key={email.id}>
                <tr>
                  <td className="wrap">
                    <button type="button" className="link" aria-expanded={open === email.id} onClick={() => setOpen(open === email.id ? null : email.id)}>{email.subject}</button>
                    <div className="muted small">{email.to_address}</div>
                  </td>
                  <td className={styles.hideSm}>{when(email.sent_at || email.created_at)}</td>
                  <td><EmailBadges email={email} /></td>
                  <td>
                    {email.status === 'sent' && !email.replied_at && (
                      <button className="small" disabled={busy} aria-label={`Mark ${email.subject} as replied`} onClick={() => markReplied(email)}>Mark replied</button>
                    )}
                  </td>
                </tr>
                {open === email.id && (
                  <tr>
                    <td colSpan={4}>
                      {email.events.length === 0 ? <p className="muted small" style={{ margin: 0 }}>Nothing recorded yet.</p> : (
                        <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
                          {email.events.map((ev, i) => (
                            <li key={i}>
                              {when(ev.at)}{' '}
                              {ev.kind === 'opened' ? 'Opened' : ev.kind === 'clicked' ? <>Clicked <span className="muted wrap">{ev.url}</span></> : `Replied, ${SOURCE[ev.source || ''] || 'found'}`}
                            </li>
                          ))}
                        </ul>
                      )}
                    </td>
                  </tr>
                )}
              </Fragment>
            ))}
          </tbody>
        </table>
      )}
    </div>
  );
}

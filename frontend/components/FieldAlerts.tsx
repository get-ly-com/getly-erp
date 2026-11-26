import { useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { FIELD_ALERT_SUBJECT, FieldAlertKind, fieldAlertText, whatsappLink, whatsappNumber } from '@/lib/whatsapp';

const LABEL: Record<FieldAlertKind, string> = { on_my_way: 'On my way', arrived: 'Arrived', done: 'Job done + rate us' };

// Which message fits the job's status right now
const kindFor = (status: string): FieldAlertKind | null =>
  status === 'travelling' ? 'on_my_way' : status === 'on_site' ? 'arrived' : status === 'completed' ? 'done' : null;

// Buttons stay secondary: the job page's own next step (Arrived, Complete job) is the one primary action.
// Lets the technician tell the customer what is happening: by WhatsApp (test mode simulates it),
// a WhatsApp click-to-chat link from their own phone, or an email.
export default function FieldAlerts({ job, canEdit }: { job: any; canEdit: boolean }) {
  const kind = kindFor(job.status);
  const [info, setInfo] = useState<any>(null);
  const [text, setText] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!kind || !canEdit) return;
    rpc('field', 'alert_info', { p_job: job.id }).then(setInfo).catch(() => setInfo(null));
  }, [job.id, job.status, kind, canEdit]);

  useEffect(() => {
    if (!info || !kind) return;
    const link = info.token ? `${window.location.origin}/job/${info.token}` : null;
    const vars: Record<string, string | null> = { name: info.customer_name, company: info.company, technician: info.technician, eta: info.eta_time, link };
    // The company's own wording from the Templates page wins; {name}, {technician}, {eta}, {link} and {company} are filled in
    const saved: string | undefined = info.saved?.[kind];
    setText(saved
      ? saved.replace(/\{(name|company|technician|eta|link)\}/g, (_m: string, k: string) => String(vars[k] ?? ''))
      : fieldAlertText(kind, { name: info.customer_name, company: info.company, technician: info.technician, eta: info.eta_time, link }));
  }, [info, kind]);

  if (!kind || !canEdit || !info) return null;

  const hasPhone = !!whatsappNumber(info.phone);
  const sentNow = (info.sent || []).filter((a: any) => a.kind === kind);

  const log = (channel: 'whatsapp' | 'whatsapp_link' | 'email') => run(async () => {
    try {
      setInfo(await rpc('field', 'log_alert', { p_job: job.id, p_kind: kind, p_channel: channel, p_body: text }));
      if (channel === 'whatsapp') toast.success('Message simulated', { detail: 'WhatsApp is in test mode, so nothing was really sent' });
    } catch (err: any) {
      toast.error('The message wasn’t recorded', { detail: err.message });
    }
  });

  const openWhatsApp = () => {
    window.open(whatsappLink(info.phone, text), '_blank', 'noopener,noreferrer');
    log('whatsapp_link');
  };
  const openEmail = () => {
    window.location.href = `mailto:${encodeURIComponent(info.email)}?subject=${encodeURIComponent(FIELD_ALERT_SUBJECT[kind])}&body=${encodeURIComponent(text)}`;
    log('email');
  };

  return (
    <section className="card" aria-labelledby="alert-head" style={{ display: 'grid', gap: 10 }}>
      <h2 id="alert-head" style={{ margin: 0, fontSize: 'var(--text-lg)', display: 'flex', alignItems: 'center', gap: 8 }}>
        <Icon name="chat" size={16} /> Tell the customer: {LABEL[kind]}
      </h2>
      <textarea rows={4} value={text} onChange={(e) => setText(e.target.value)} maxLength={2000} aria-label="Message to the customer" />
      <div style={{ display: 'flex', flexWrap: 'wrap', gap: 8 }}>
        {info.whatsapp_mode === 'test' && hasPhone && (
          <button onClick={() => log('whatsapp')} disabled={busy || !text.trim()} aria-busy={busy}>{busy ? 'Sending…' : 'Send on WhatsApp (test mode)'}</button>
        )}
        <button onClick={openWhatsApp} disabled={busy || !text.trim()}>
          Open in WhatsApp
        </button>
        {info.email && <button onClick={openEmail} disabled={busy || !text.trim()}>Email instead</button>}
      </div>
      <p className="muted" style={{ margin: 0, fontSize: 'var(--text-sm)' }} role="status" aria-live="polite">
        {!info.phone && !info.email ? 'There is no phone number or email on this job, so WhatsApp will ask who to send to.'
          : !hasPhone && info.phone ? 'The phone number has no country code (like +44), so WhatsApp will ask who to send to.'
          : info.whatsapp_mode === 'live' ? 'WhatsApp opens on this device with the message typed in, ready to send.' : null}
        {sentNow.length > 0 && ` Already ${sentNow[0].status === 'simulated' ? 'simulated' : 'opened'} ${sentNow.length === 1 ? 'once' : `${sentNow.length} times`} for this step.`}
      </p>
    </section>
  );
}

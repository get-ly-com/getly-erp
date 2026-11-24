import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import s from '@/styles/field.module.css';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { whatsappLink } from '@/lib/whatsapp';

export default function EstimateFollowUps() {
  return <AppShell><FollowUpsApp /></AppShell>;
}

const CHANNELS: Record<string, string> = { phone: 'Phone call', whatsapp: 'WhatsApp', sms: 'Text message', email: 'Email', visit: 'Visit', other: 'Other' };
const estimateLink = (token: string) => `${typeof window !== 'undefined' ? window.location.origin : ''}/estimate/${token}`;

function FollowUpsApp() {
  const canEdit = !!useAccount()?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [logging, setLogging] = useState<any>(null);
  const [editingSettings, setEditingSettings] = useState(false);
  const [removing, setRemoving] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc('field', 'est_followups'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const sendNow = (e: any) => run(async () => {
    try {
      const r = await rpc('field', 'est_followup_send', { p_estimate: e.id });
      if (r.sent) toast.success('Reminder sent', { detail: `Emailed to ${r.to}` });
      else toast.success('Logged', { detail: 'Demo companies do not send email' });
      await load();
    } catch (err: any) {
      toast.error('The reminder wasn’t sent', { detail: err.message });
    }
  });

  const remove = () => run(async () => {
    try {
      await rpc('field', 'est_followup_delete', { p_id: removing.id });
      toast.success('Note removed');
      setRemoving(null);
      await load();
    } catch (err: any) {
      toast.error('The note wasn’t removed', { detail: err.message });
    }
  });

  const waiting: any[] = data?.waiting || [];
  const history: any[] = data?.history || [];
  const settings = data?.settings;
  const neverChased = waiting.filter((e) => Number(e.chases) === 0 && e.days_waiting >= 3).length;
  const expired = waiting.filter((e) => e.expired).length;
  const value = waiting.filter((e) => !e.expired).reduce((sum, e) => sum + Number(e.high_total || 0), 0);
  const currency = waiting[0]?.currency || 'USD';

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Estimate follow-ups</h1>
          <p className="muted">Estimates the customer has not answered yet. Automatic reminders go out by email on the days you choose, and you can log calls and messages here.</p>
        </div>
        <div className="row-actions">
          <Link className="button ghost" href="/dashboard/field/estimates">All estimates</Link>
          {data?.is_manager && <button className="primary" onClick={() => setEditingSettings(true)}><Icon name="settings" size={15} /> Reminder settings</button>}
        </div>
      </div>
      <ErrorNotice message={error} onRetry={() => load()} />
      {!data && !error && <SkeletonTable rows={4} columns={5} />}

      {data && (
        <>
          <div className={s.tiles}>
            <Stat label="Waiting for an answer" value={<span className={s.num}>{waiting.length}</span>} note={`Up to ${money(value, currency)} if approved`} />
            <Stat label="Not chased yet" value={<span className={s.num}>{neverChased}</span>} note="Sent 3 or more days ago" tone={neverChased ? 'warn' : undefined} />
            <Stat label="Automatic reminders" value={settings.enabled ? 'On' : 'Off'}
              note={settings.enabled ? `Days ${settings.days.join(', ')} after sending` : 'Nothing is sent for you'} tone={settings.enabled ? 'good' : undefined} />
          </div>

          {expired > 0 && (
            <div className={s.attention} role="note" aria-label="Needs attention">
              <Icon name="warn" size={16} />
              <span><strong>Expired</strong>{expired} {expired === 1 ? 'estimate has' : 'estimates have'} passed the valid until date. Change the date on the estimate to send a reminder.</span>
            </div>
          )}

          <section className="card">
            <h2 style={{ marginTop: 0 }}>Waiting for the customer</h2>
            {waiting.length === 0 ? (
              <EmptyState compact icon="quote" title="Nothing to chase" line="Every estimate you sent has been answered." />
            ) : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Estimate</th><th className={s.hidePhone}>Customer</th><th className="num">Waiting</th><th className={s.hidePhone}>Chased</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {waiting.map((e) => (
                      <tr key={e.id}>
                        <td>
                          <strong>{e.label}</strong><div className="muted">{e.title}</div>
                          <div className={`muted ${s.phoneOnly}`} style={{ fontSize: 'var(--text-xs)' }}>{e.customer_name}</div>
                          {e.expired && <span className="badge declined">Expired</span>}
                        </td>
                        <td className={s.hidePhone}>{e.customer_name}<div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{e.viewed_at ? `Opened ${formatDate(e.viewed_at)}` : 'Not opened yet'}</div></td>
                        <td className={`num ${s.num}`}>{e.days_waiting} {e.days_waiting === 1 ? 'day' : 'days'}</td>
                        <td className={s.hidePhone}>
                          {Number(e.chases) ? <>{e.chases} {Number(e.chases) === 1 ? 'time' : 'times'}<div className="muted" style={{ fontSize: 'var(--text-xs)' }}>Last {formatDate(e.last_chased_at)}</div></> : <span className="muted">Not yet</span>}
                          {e.next_reminder_on && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>Next email {formatDate(e.next_reminder_on)}</div>}
                        </td>
                        <td className={s.rowActions}>
                          {canEdit && e.customer_email && !e.expired && <button className="small" disabled={busy} onClick={() => sendNow(e)} aria-label={`Email a reminder for ${e.label}`}>Email reminder</button>}
                          {e.customer_phone && (
                            <a className="button small ghost" target="_blank" rel="noopener noreferrer" aria-label={`WhatsApp about ${e.label}`}
                              href={whatsappLink(e.customer_phone, `Hi ${String(e.customer_name || '').split(' ')[0]}, just checking you saw your estimate for ${e.title}. You can pick an option and approve it here: ${estimateLink(e.token)}`)}>WhatsApp</a>
                          )}
                          {canEdit && <button className="small ghost" onClick={() => setLogging(e)} aria-label={`Log a follow-up for ${e.label}`}>Log</button>}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>

          <section className="card">
            <h2 style={{ marginTop: 0 }}>Follow-up log</h2>
            {history.length === 0 ? <p className="muted" style={{ margin: 0 }}>No follow-ups yet.</p> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>When</th><th>Estimate</th><th>How</th><th className={s.hidePhone}>By</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {history.map((h) => (
                      <tr key={h.id}>
                        <td>{formatDate(h.created_at)}</td>
                        <td><strong>{h.label}</strong><div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{h.customer_name}</div></td>
                        <td>{CHANNELS[h.channel] || h.channel}{h.note && <div className="muted wrap" style={{ fontSize: 'var(--text-xs)' }}>{h.note}</div>}</td>
                        <td className={s.hidePhone}>{h.by}</td>
                        <td className={s.rowActions}>
                          {canEdit && !h.auto && (h.mine || data.is_manager) && <button className="small ghost danger" onClick={() => setRemoving(h)} aria-label={`Remove note for ${h.label}`}>Remove</button>}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>
        </>
      )}

      {logging && <LogForm estimate={logging} onClose={() => setLogging(null)} onDone={async () => { setLogging(null); toast.success('Follow-up logged'); await load(); }} />}
      {editingSettings && settings && <SettingsForm settings={settings} onClose={() => setEditingSettings(false)} onDone={async () => { setEditingSettings(false); toast.success('Reminder settings saved'); await load(); }} />}
      {removing && (
        <Modal title="Remove this note?" onClose={() => setRemoving(null)}>
          <p style={{ marginTop: 0 }}>{CHANNELS[removing.channel]} for {removing.label}, {formatDate(removing.created_at)}. This can’t be undone.</p>
          <div className="form-actions"><button className="danger" disabled={busy} onClick={remove}>Remove</button><button onClick={() => setRemoving(null)}>Cancel</button></div>
        </Modal>
      )}
    </div>
  );
}

function LogForm({ estimate, onClose, onDone }: { estimate: any; onClose: () => void; onDone: () => void }) {
  const [form, setForm] = useState({ channel: 'phone', note: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('field', 'est_followup_log', { p_estimate: estimate.id, p_data: form });
        onDone();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Log a follow-up for ${estimate.label}`} onClose={onClose}>
      <form onSubmit={submit}>
        <label>How did you get in touch?
          <select value={form.channel} onChange={(e) => setForm({ ...form, channel: e.target.value })}>
            {Object.entries(CHANNELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        <label>What happened? (optional)<textarea rows={3} maxLength={500} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} placeholder="Left a voicemail, they will decide by Friday" /></label>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function SettingsForm({ settings, onClose, onDone }: { settings: any; onClose: () => void; onDone: () => void }) {
  const [enabled, setEnabled] = useState<boolean>(!!settings.enabled);
  const [days, setDays] = useState<string>((settings.days || []).join(', '));
  const [note, setNote] = useState<string>(settings.note || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    const list = days.split(/[\s,]+/).filter(Boolean);
    if (list.some((d) => !/^\d+$/.test(d))) { setError('Use whole numbers of days, separated by commas'); return; }
    return run(async () => {
      try {
        await rpc('field', 'est_followup_save_settings', { p_data: { enabled, days: list.map(Number), note } });
        onDone();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Reminder settings" onClose={onClose}>
      <form onSubmit={submit}>
        <label className="check"><input type="checkbox" checked={enabled} onChange={(e) => setEnabled(e.target.checked)} /> Email customers a reminder when they have not answered</label>
        <label>Days after sending<input value={days} onChange={(e) => setDays(e.target.value)} placeholder="3, 7, 14" inputMode="numeric" /></label>
        <p className="muted small" style={{ marginTop: 0 }}>Up to five reminders. They stop as soon as the customer approves or declines, or the estimate expires. Estimates with no email address go to you as a reminder to call.</p>
        <label>Extra line in the email (optional)<textarea rows={2} maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Happy to talk it through, just give us a call" /></label>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

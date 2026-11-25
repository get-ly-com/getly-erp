import { plainError } from '../../../lib/plainError';
import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/reminders.module.css';
import k from '@/styles/accounting.module.css';
import Segmented from '@/components/ui/Segmented';

export default function Reminders() {
  return <AppShell><RemindersApp /></AppShell>;
}

type Settings = { enabled: boolean; days_before: number | null; on_due: boolean; include_pay_link: boolean; reply_to: string | null; send_hour: number };
type Upcoming = { invoice_id: string; number: string; customer: string; email: string | null; amount: number; currency: string; due: string; step: string; step_label: string; send_on: string; catching_up: boolean };
type LogRow = { id: string; number: string; step_label: string; to_address: string; subject: string; status: 'queued' | 'sending' | 'sent' | 'failed'; error: string | null; created_at: string; sent_at: string | null };
type Data = {
  settings: Settings; email_connected: boolean; online_payments: boolean; is_demo: boolean; company: string;
  upcoming: Upcoming[]; log: LogRow[]; levels: { days: number; name: string }[];
  results: { reminded: number; paid_after: number; days_to_pay: number | null } | null;
};

const day = (v: string) => new Date(`${v.slice(0, 10)}T00:00:00Z`).toLocaleDateString('en-US', { weekday: 'short', month: 'short', day: 'numeric', timeZone: 'UTC' });
const amount = (v: number, c: string) => new Intl.NumberFormat('en-US', { style: 'currency', currency: c }).format(Number(v) || 0);
const STATUS: Record<LogRow['status'], { label: string; badge: string }> = {
  queued: { label: 'Waiting to send', badge: 'pending' },
  sending: { label: 'Sending', badge: 'pending' },
  sent: { label: 'Sent', badge: 'paid' },
  failed: { label: 'Not sent', badge: 'failed' }
};

function RemindersApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [preview, setPreview] = useState<Upcoming | null>(null);
  const [logShow, setLogShow] = useState<'all' | 'failed'>('all');

  const load = useCallback(async () => {
    try {
      setData(await rpc<Data>('accounting', 'reminder_overview'));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = (
    <PageHead title="Automatic reminders" line="Customers get a polite email before an invoice is due, on the day, and on each follow-up step after, with a link to pay online. You don’t have to remember to chase." />
  );

  if (error) return <div className="stack"><AccountingNav />{head}<ErrorNotice title="Reminders didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><AccountingNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={5} columns={5} /></div>;

  const noEmail = data.upcoming.filter((u) => !u.email);
  const sent = data.log.filter((l) => l.status === 'sent').length;
  const res = data.results;
  const live = data.settings.enabled && data.email_connected && !data.is_demo;
  const failed = data.log.filter((l) => l.status === 'failed');
  const logRows = logShow === 'failed' ? failed : data.log;

  return (
    <div className="stack">
      <AccountingNav />
      {head}

      {data.is_demo && <p className="notice">This is the demo account, so reminders are never actually emailed. Everything else here works as it would for your company.</p>}

      {(failed.length > 0 || noEmail.length > 0 || (data.settings.enabled && !data.email_connected) || !data.settings.enabled) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {!data.settings.enabled && <li>Reminders are <b>off</b>, so nobody is chased automatically. Turn them on in the settings below.</li>}
            {data.settings.enabled && !data.email_connected && <li>Reminders are on but email sending is <b>not connected</b>, so nothing goes out yet.</li>}
            {failed.length > 0 && <li><b>{failed.length}</b> {failed.length === 1 ? 'reminder was' : 'reminders were'} not sent. <button type="button" className="link" onClick={() => setLogShow('failed')}>Show them</button></li>}
            {noEmail.length > 0 && <li><b>{noEmail.length}</b> planned {noEmail.length === 1 ? 'reminder has' : 'reminders have'} no customer email. <Link href="/dashboard/accounting/customers">Add emails</Link></li>}
          </ul>
        </div>
      )}

      <div className="stats">
        <div className="card"><div className="stat-label">Status</div><div className="stat-value">{live ? 'On' : data.settings.enabled ? 'On, not sending yet' : 'Off'}</div><span className="muted">{live ? `Sending about ${data.settings.send_hour}:00 UTC daily` : data.settings.enabled ? 'See the checklist below' : 'Turn on below'}</span></div>
        <div className="card"><div className="stat-label">Planned, next 14 days</div><div className="stat-value">{data.upcoming.filter((u) => u.email).length}</div><span className="muted">{noEmail.length ? `${noEmail.length} more need an email address` : 'Every customer has an email address'}</span></div>
        <div className="card"><div className="stat-label">Sent, last 90 days</div><div className="stat-value">{res?.reminded ?? 0}</div><span className="muted">{sent} emails in the list below</span></div>
        <div className="card"><div className="stat-label">Paid after a reminder</div><div className="stat-value">{res && res.reminded ? `${Math.round((res.paid_after / res.reminded) * 100)}%` : '-'}</div><span className="muted">{res?.days_to_pay ? `On average ${Number(res.days_to_pay).toFixed(1)} days later` : 'Shows once reminders have gone out'}</span></div>
      </div>

      <div className={r.grid}>
        <SettingsCard data={data} canEdit={canEdit} onSaved={load} />
        {WHATSAPP_ON && <WhatsAppCard />}

        <section className="card">
          <h3 className={r.title}>Ready to send</h3>
          <ul className={r.checklist}>
            <li className={data.email_connected ? r.done : r.todo}>
              <strong>Email sending</strong>
              <span className="muted small">{data.email_connected ? 'Connected. Reminders go out from your company name.' : 'Not connected for this workspace yet. Reminders are planned below and start going out as soon as it is.'}</span>
              {!data.email_connected && (
                <details><summary className="small">For your administrator</summary>
                  <p className="muted small">Add a Resend API key to Supabase Vault named <code>resend_api_key</code>, and the sending address (on a domain verified in Resend) as <code>reminder_email_from</code>. Nothing else needs deploying.</p>
                </details>
              )}
            </li>
            <li className={data.online_payments ? r.done : r.todo}>
              <strong>Pay-now link in each email</strong>
              <span className="muted small">{data.online_payments ? (data.settings.include_pay_link ? 'On. Customers can pay by card in a minute.' : 'Available, but turned off in the settings.') : 'Card payments aren’t set up. Choose the account they go into from any invoice’s pay link.'}</span>
              {!data.online_payments && <Link href="/dashboard/accounting" className="small">Open invoices</Link>}
            </li>
            <li className={noEmail.length ? r.todo : r.done}>
              <strong>Customer email addresses</strong>
              <span className="muted small">{noEmail.length ? `${Array.from(new Set(noEmail.map((n) => n.customer))).join(', ')} ${noEmail.length === 1 ? 'has' : 'have'} no email, so ${noEmail.length === 1 ? 'that reminder' : 'those reminders'} can’t go out.` : 'Everyone with an open invoice can be reached.'}</span>
              {noEmail.length > 0 && <Link href="/dashboard/accounting/customers" className="small">Add emails</Link>}
            </li>
          </ul>
        </section>
      </div>

      <section className="card">
        <h3 className={r.title}>Next 14 days <span className="muted small">Each invoice gets the next step it reaches. Steps it has already passed are not sent late.</span></h3>
        {data.upcoming.length === 0
          ? <EmptyState compact tone="done" icon="check" title="Nothing to send" line="No open invoice reaches a reminder step in the next 14 days." />
          : (
            <div className="table-wrap">
              <table className={k.collapse}>
                <thead><tr><th>Sends</th><th>Invoice</th><th>Customer</th><th className={k.lo}>Reminder</th><th className="num">Owed</th><th>To</th><th /></tr></thead>
                <tbody>
                  {data.upcoming.map((u) => (
                    <tr key={u.invoice_id}>
                      <td>{day(u.send_on)}{u.catching_up && <div className="muted small">next run</div>}</td>
                      <td><strong>{u.number}</strong><div className="muted small">due {day(u.due)}</div></td>
                      <td>{u.customer}</td>
                      <td className={k.lo}>{u.step_label}</td>
                      <td className="num">{amount(u.amount, u.currency)}</td>
                      <td>{u.email || <span className="badge failed">No email</span>}</td>
                      <td><button className="small" aria-label={`Preview reminder for ${u.number}`} onClick={() => setPreview(u)}>Preview</button></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
      </section>

      <section className="card">
        <h3 className={r.title}>Sent</h3>
        {failed.length > 0 && (
          <div className={k.listBar}>
            <Segmented label="Show sent reminders" size="sm" value={logShow} onChange={setLogShow}
              options={[{ value: 'all', label: `All ${data.log.length}` }, { value: 'failed', label: `Not sent ${failed.length}` }]} />
          </div>
        )}
        {data.log.length === 0
          ? <p className="muted" style={{ margin: 0 }}>No reminders have gone out yet.</p>
          : (
            <div className="table-wrap">
              <table className={k.collapse}>
                <thead><tr><th>When</th><th>Invoice</th><th className={k.lo}>Reminder</th><th className={k.lo}>To</th><th>Status</th></tr></thead>
                <tbody>
                  {logRows.map((l) => (
                    <tr key={l.id}>
                      <td>{day(l.sent_at || l.created_at)}</td>
                      <td>{l.number}</td>
                      <td className={k.lo}>{l.step_label}</td>
                      <td className={k.lo}>{l.to_address}</td>
                      <td><span className={`badge ${STATUS[l.status].badge}`}>{STATUS[l.status].label}</span>{l.error && <div className="muted small">{plainError(l.error)}</div>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
      </section>

      {preview && <PreviewModal row={preview} onClose={() => setPreview(null)} />}
    </div>
  );
}

function SettingsCard({ data, canEdit, onSaved }: { data: Data; canEdit: boolean; onSaved: () => void }) {
  const st = data.settings;
  const [form, setForm] = useState({
    enabled: st.enabled, days_before: st.days_before ? String(st.days_before) : '', on_due: st.on_due,
    include_pay_link: st.include_pay_link, reply_to: st.reply_to || '', send_hour: String(st.send_hour)
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: keyof typeof form, value: any) => setForm((now) => ({ ...now, [key]: value }));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'save_reminder_settings', { p_data: form });
        toast.success(form.enabled ? 'Automatic reminders are on' : 'Automatic reminders are off', { detail: form.enabled ? 'The list below shows what goes out and when.' : 'Nothing more will be sent.' });
        setError('');
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <section className="card">
      <h3 className={r.title}>Settings</h3>
      <form onSubmit={submit}>
        <fieldset disabled={!canEdit || busy} className={r.fields}>
          <label className={r.switch}><input type="checkbox" checked={form.enabled} onChange={(e) => set('enabled', e.target.checked)} /> <strong>Send reminders automatically</strong></label>
          <label>Early reminder
            <select value={form.days_before} onChange={(e) => set('days_before', e.target.value)}>
              <option value="">None</option>
              {[1, 2, 3, 5, 7, 14].map((d) => <option key={d} value={d}>{d} {d === 1 ? 'day' : 'days'} before the due date</option>)}
            </select>
          </label>
          <label className={r.check}><input type="checkbox" checked={form.on_due} onChange={(e) => set('on_due', e.target.checked)} /> On the due date</label>
          <div className={r.steps}>
            <span className="small">After the due date, your follow-up steps:</span>
            <ul>{data.levels.map((l) => <li key={l.days} className="small">{l.days} {l.days === 1 ? 'day' : 'days'} late · {l.name}</li>)}</ul>
            <Link href="/dashboard/accounting/follow-ups" className="small">Change the steps and wording</Link>
          </div>
          <label className={r.check}><input type="checkbox" checked={form.include_pay_link} onChange={(e) => set('include_pay_link', e.target.checked)} /> Include a pay-now link{!data.online_payments && <span className="muted small"> (once card payments are set up)</span>}</label>
          <label>Replies go to<input type="email" maxLength={200} value={form.reply_to} onChange={(e) => set('reply_to', e.target.value)} placeholder="accounts@yourcompany.com" /></label>
          <label>Send at
            <select value={form.send_hour} onChange={(e) => set('send_hour', e.target.value)}>
              {Array.from({ length: 24 }, (_, h) => <option key={h} value={h}>{String(h).padStart(2, '0')}:00 UTC</option>)}
            </select>
          </label>
        </fieldset>
        <ErrorNotice message={error} />
        {canEdit && <div className="form-actions"><button className="primary" disabled={busy}>Save</button></div>}
      </form>
    </section>
  );
}

// WhatsApp reminders are built but stay hidden until the app sets NEXT_PUBLIC_WHATSAPP_REMINDERS=1
const WHATSAPP_ON = process.env.NEXT_PUBLIC_WHATSAPP_REMINDERS === '1';
type WaData = {
  enabled: boolean; template_id: string | null; connection: 'test' | 'live' | null; can_change: boolean;
  templates: { id: string; name: string; language: string; body: string }[];
  log: { id: string; number: string; step_label: string; phone: string; status: string | null; error: string | null; simulated: boolean | null; created_at: string }[];
};

function WhatsAppCard() {
  const [wa, setWa] = useState<WaData | null>(null);
  const [enabled, setEnabled] = useState(false);
  const [template, setTemplate] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const load = useCallback(async () => {
    try {
      const next = await rpc<WaData>('accounting', 'whatsapp_reminder_overview');
      setWa(next); setEnabled(next.enabled); setTemplate(next.template_id || ''); setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'save_whatsapp_reminders', { p_enabled: enabled, p_template: template || null });
        toast.success(enabled ? 'WhatsApp reminders are on' : 'WhatsApp reminders are off', { detail: enabled ? 'They follow the same steps as the emails.' : 'Nothing more goes out on WhatsApp.' });
        load();
      } catch (err: any) { setError(err.message); }
    });
  };

  if (!wa) return <section className="card"><h3 className={r.title}>WhatsApp</h3>{error ? <ErrorNotice message={error} onRetry={load} /> : <p className="muted">Loading…</p>}</section>;
  const chosen = wa.templates.find((t) => t.id === template);
  return (
    <section className="card">
      <h3 className={r.title}>WhatsApp</h3>
      <p className="muted small">
        Also send each reminder on WhatsApp to customers who opted in. Uses a utility template with
        {' {{1}} '}customer, {'{{2}}'} invoice number, {'{{3}}'} amount due and {'{{4}}'} pay-now link.
        {wa.connection === 'test' && ' WhatsApp is in test mode, so messages are simulated.'}
      </p>
      {!wa.connection && <p className="small">Connect WhatsApp first in <Link href="/dashboard/marketing/whatsapp">Marketing</Link>.</p>}
      <form onSubmit={submit}>
        <fieldset disabled={!wa.can_change || busy} className={r.fields}>
          <label className={r.switch}><input type="checkbox" checked={enabled} onChange={(e) => setEnabled(e.target.checked)} /> <strong>Send reminders on WhatsApp too</strong></label>
          <label>Template
            <select value={template} onChange={(e) => setTemplate(e.target.value)}>
              <option value="">Choose a utility template</option>
              {wa.templates.map((t) => <option key={t.id} value={t.id}>{t.name} ({t.language})</option>)}
            </select>
          </label>
          {chosen && <pre className="small">{chosen.body}</pre>}
          {!wa.templates.length && <Link href="/dashboard/marketing/whatsapp/templates" className="small">Add a utility template</Link>}
        </fieldset>
        <ErrorNotice message={error} />
        {wa.can_change ? <div className="form-actions"><button className="primary" disabled={busy}>Save</button></div>
          : <p className="muted small">Only owners and admins can change this.</p>}
      </form>
      {wa.log.length > 0 && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Invoice</th><th>Step</th><th>To</th><th>Status</th></tr></thead>
            <tbody>{wa.log.map((g) => (
              <tr key={g.id}><td>{g.number}</td><td>{g.step_label}</td><td>{g.phone}</td>
                <td>{g.status || 'Queued'}{g.simulated ? ' (test)' : ''}{g.error ? ` · ${plainError(g.error)}` : ''}</td></tr>
            ))}</tbody>
          </table>
        </div>
      )}
    </section>
  );
}

function PreviewModal({ row, onClose }: { row: Upcoming; onClose: () => void }) {
  const [email, setEmail] = useState<{ to: string | null; subject: string; body: string } | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    rpc<{ to: string | null; subject: string; body: string }>('accounting', 'reminder_preview', { p_invoice: row.invoice_id, p_step: row.step })
      .then(setEmail).catch((err) => setError(err.message));
  }, [row]);
  return (
    <Modal title={`${row.step_label} for ${row.number}`} onClose={onClose}>
      <ErrorNotice message={error} />
      {!email && !error && <p className="muted">Loading…</p>}
      {email && (
        <div className={r.email}>
          <dl>
            <div><dt>To</dt><dd>{email.to || 'No email address'}</dd></div>
            <div><dt>Subject</dt><dd>{email.subject}</dd></div>
          </dl>
          <pre>{email.body}</pre>
        </div>
      )}
      <div className="form-actions"><button type="button" onClick={onClose}>Close</button></div>
    </Modal>
  );
}

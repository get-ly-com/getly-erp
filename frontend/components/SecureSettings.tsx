import { FormEvent, useState } from 'react';
import { DAYS } from '@/components/SecureCompose';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Owners and admins: how secure messages work for the company, and what customers can do (migration 8790)

type Recipient = { id?: string; name: string | null; email: string };
type Pick3 = 'choose' | 'shown' | 'silent';
type PasswordRule = 'choose' | 'required' | 'off';
export type Settings = {
  default_days: number | null; default_burn: boolean; require_password: boolean; email_full_link: boolean;
  portal_page: boolean; portal_tickets: boolean;
  page_password: PasswordRule; page_expiry: Pick3; page_burn: Pick3;
  ticket_password: PasswordRule; ticket_expiry: Pick3; ticket_burn: Pick3;
  recipients: Recipient[]; email_subject: string | null; email_body: string | null;
};

const PICK: [Pick3, string][] = [['choose', 'The customer chooses'], ['shown', 'Use our setting and show it'], ['silent', 'Use our setting without showing it']];
const PASSWORD: [PasswordRule, string][] = [['choose', 'The customer chooses'], ['required', 'Always ask for one'], ['off', 'Never ask for one']];

export default function SecureSettings({ settings, onSaved }: { settings: Settings; onSaved: (saved: Settings) => void }) {
  const [form, setForm] = useState<Settings>(settings);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = <K extends keyof Settings>(field: K, value: Settings[K]) => setForm((cur) => ({ ...cur, [field]: value }));
  const setPerson = (index: number, change: Partial<Recipient>) => set('recipients', form.recipients.map((r, i) => (i === index ? { ...r, ...change } : r)));

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      setError('');
      try {
        const saved = await rpc<Settings>('chat', 'save_secure_settings', { p_data: form });
        setForm(saved);
        onSaved(saved);
        toast.success('Settings saved');
      } catch (err: any) { setError(err.message); }
    });
  };

  const check = (field: 'default_burn' | 'require_password' | 'email_full_link' | 'portal_page' | 'portal_tickets', label: string) => (
    <label className="check"><input type="checkbox" checked={form[field]} onChange={(e) => set(field, e.target.checked)} /> {label}</label>
  );
  const rules = (where: 'page' | 'ticket') => (
    <div className="form-grid">
      <label>Password<select value={form[`${where}_password`]} onChange={(e) => set(`${where}_password`, e.target.value as PasswordRule)}>
        {PASSWORD.map(([v, label]) => <option key={v} value={v}>{label}</option>)}</select></label>
      <label>How long the link works<select value={form[`${where}_expiry`]} onChange={(e) => set(`${where}_expiry`, e.target.value as Pick3)}>
        {PICK.map(([v, label]) => <option key={v} value={v}>{label}</option>)}</select></label>
      <label>Delete once read<select value={form[`${where}_burn`]} onChange={(e) => set(`${where}_burn`, e.target.value as Pick3)}>
        {PICK.map(([v, label]) => <option key={v} value={v}>{label}</option>)}</select></label>
    </div>
  );

  return (
    <form className="stack" onSubmit={save}>
      <section className="card">
        <h3 style={{ marginTop: 0 }}>Company settings</h3>
        <label>Links work for
          <select value={form.default_days === null ? 'never' : String(form.default_days)} onChange={(e) => set('default_days', e.target.value === 'never' ? null : Number(e.target.value))}>
            {DAYS.map(([v, label]) => <option key={v} value={v}>{label}</option>)}
          </select>
        </label>
        {check('default_burn', 'Delete messages once they have been read')}
        <p className="muted small">Your team can change these two for each message.</p>
        {check('require_password', 'Your team must add a password to every message')}
      </section>

      <section className="card">
        <h3 style={{ marginTop: 0 }}>Email to the reader</h3>
        {check('email_full_link', 'Put the full link in the email')}
        <p className="muted small">
          {form.email_full_link
            ? 'Easier, but less private: the key passes through our server and the email service, and stays in the reader’s inbox. Add a password to messages that matter.'
            : 'The email only says a message is waiting. The sender gives the reader the link another way, so nobody who sees the email can open it.'}
        </p>
        <label>Subject<input maxLength={150} value={form.email_subject || ''} onChange={(e) => set('email_subject', e.target.value || null)} placeholder="{sender} sent you a secure message" /></label>
        <label>Text<textarea rows={6} maxLength={2000} value={form.email_body || ''} onChange={(e) => set('email_body', e.target.value || null)}
          placeholder={'{sender} sent you a secure message through {company}.\n\n{link}\n\nWorks until: {expires}'} /></label>
        <p className="muted small">Leave empty to use ours. You can use {'{sender}, {company}, {link}, {expires} and {ticket}'}. Without the full link, {'{link}'} becomes a line saying the sender will pass it on.</p>
      </section>

      <section className="card">
        <h3 style={{ marginTop: 0 }}>Who portal messages go to</h3>
        <p className="muted small">Customers and suppliers pick from this list and see the name and address. Messages from tickets go to the person looking after the ticket, or else the first person here. If the list is empty they go to the company’s owner.</p>
        {form.recipients.map((r, i) => (
          <div key={i} className="form-grid" style={{ alignItems: 'end' }}>
            <label>Name (optional)<input maxLength={120} value={r.name || ''} onChange={(e) => setPerson(i, { name: e.target.value })} /></label>
            <label>Email<input type="email" required maxLength={254} value={r.email} onChange={(e) => setPerson(i, { email: e.target.value })} /></label>
            <div><button type="button" className="small ghost danger" aria-label={`Remove ${r.name || r.email || 'this person'}`} onClick={() => set('recipients', form.recipients.filter((_, n) => n !== i))}>Remove</button></div>
          </div>
        ))}
        {form.recipients.length < 20 && <button type="button" className="small" onClick={() => set('recipients', [...form.recipients, { name: '', email: '' }])}>Add a person</button>}
      </section>

      <section className="card">
        <h3 style={{ marginTop: 0 }}>Portal page</h3>
        {check('portal_page', 'Show a “Secure message” page in the customer and supplier portal')}
        {form.portal_page && rules('page')}
      </section>
      <section className="card">
        <h3 style={{ marginTop: 0 }}>Customer requests</h3>
        {check('portal_tickets', 'Let customers send a secure message from their requests')}
        {form.portal_tickets && rules('ticket')}
      </section>

      <ErrorNotice message={error} />
      <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save settings'}</button></div>
    </form>
  );
}

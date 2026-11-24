import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import MarketingNav from '@/components/MarketingNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { CompareBars } from '@/components/ui/DataViz';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

export default function MarketingSettings() {
  return <AppShell><SettingsApp /></AppShell>;
}

type Data = {
  from_name: string | null; reply_to: string | null; physical_address: string | null; daily_limit: number; button_color: string;
  push_enabled: boolean; company: string; email_connected: boolean; is_demo: boolean; role: string; sent_today: number;
};

function SettingsApp() {
  const account = useAccount();
  const [data, setData] = useState<Data | null>(null);
  const [form, setForm] = useState({ from_name: '', reply_to: '', physical_address: '', daily_limit: '500', button_color: '#16140f' });
  const [error, setError] = useState('');
  const [saveError, setSaveError] = useState('');
  const { busy, run } = useSubmit();
  const admin = account?.isManager === true;

  const load = useCallback(async () => {
    try {
      const d = await rpc<Data>('marketing', 'get_settings');
      setData(d);
      setForm({ from_name: d.from_name || '', reply_to: d.reply_to || '', physical_address: d.physical_address || '', daily_limit: String(d.daily_limit), button_color: d.button_color });
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('marketing', 'save_settings', { p_data: { ...form, push_enabled: data?.push_enabled } });
        toast.success('Settings saved', { detail: 'Drafts pick up the new footer straight away.' });
        setSaveError('');
        load();
      } catch (err: any) { setSaveError(err.message); }
    });
  };

  const head = <PageHead title="Marketing settings" line="Who campaigns come from, the footer every email carries, and how many can go out a day." />;
  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="Settings didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonTable rows={4} columns={2} /></div>;
  const todo = [!data.email_connected && !data.is_demo ? 'Connect email sending' : '', !data.physical_address ? 'Add your postal address' : ''].filter(Boolean);
  const limit = Number(data.daily_limit) || 0;

  return (
    <div className="stack">
      <MarketingNav />
      {head}
      <section className="card" aria-labelledby="st-next">
        <h2 id="st-next" className={m.title}>{todo.length ? 'Needs your attention' : 'Ready to send campaigns'}</h2>
        {todo.length ? (
          <ul className={m.attention}>{todo.map((t) => <li key={t}><span><span className="badge warn">To do</span> {t} before your next campaign.</span></li>)}</ul>
        ) : <p className="small muted" style={{ margin: 0 }}>Everything a campaign needs is in place.</p>}
        {limit > 0 && (
          <div style={{ marginTop: 'var(--s-3)' }}>
            <CompareBars rows={[{ label: `Sent today (${data.sent_today} of ${limit})`, pct: (Number(data.sent_today) / limit) * 100, tone: Number(data.sent_today) >= limit ? 'warn' : 'accent' }]}
              note={Number(data.sent_today) >= limit ? 'Today’s limit is reached; the rest go out tomorrow.' : undefined} />
          </div>
        )}
      </section>
      <div className={m.grid}>
        <section className="card">
          <h2 className={m.title}>Sender and footer</h2>
          <form onSubmit={submit}>
            <fieldset disabled={!admin || busy} className={m.fields}>
              <label>From name<input value={form.from_name} maxLength={100} placeholder={data.company} onChange={(e) => setForm({ ...form, from_name: e.target.value })} /></label>
              <label>Replies go to<input type="email" value={form.reply_to} maxLength={254} placeholder="hello@yourcompany.com" onChange={(e) => setForm({ ...form, reply_to: e.target.value })} /></label>
              <label>Postal address
                <textarea rows={2} value={form.physical_address} maxLength={300} placeholder="Street, town, postcode, country" onChange={(e) => setForm({ ...form, physical_address: e.target.value })} />
                <span className={m.hint}>Required by anti-spam laws (CAN-SPAM, GDPR and others). It goes in the footer of every campaign, next to the unsubscribe link.</span>
              </label>
              <label>Most emails a day
                <input type="number" inputMode="numeric" min={1} max={5000} value={form.daily_limit} onChange={(e) => setForm({ ...form, daily_limit: e.target.value })} />
                <span className={m.hint}>Campaigns and tests together. Anything over waits for the next day. {data.sent_today} sent today.</span>
              </label>
              <label>Button colour<input type="color" value={form.button_color} onChange={(e) => setForm({ ...form, button_color: e.target.value })} style={{ width: 64, padding: 2 }} /></label>
            </fieldset>
            {saveError && <div role="alert"><ErrorNotice message={saveError} /></div>}
            {admin ? <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save'}</button></div> : <p className="muted small">Only an owner or admin can change these.</p>}
          </form>
        </section>

        <section className="card">
          <h2 className={m.title}>Ready to send</h2>
          <ul className={m.checklist}>
            <li className={data.email_connected ? m.done : m.todo}>
              <strong>Email sending <span className="sr-only">{data.email_connected ? '(done)' : '(to do)'}</span></strong>
              <span className="muted small">{data.is_demo ? 'The demo account never sends email.' : data.email_connected ? 'Connected. Campaigns go out through Resend from your company name.' : 'Not connected for this workspace yet.'}</span>
              {!data.email_connected && (
                <details><summary className="small">For your administrator</summary>
                  <p className="muted small">Campaigns use the same email connection as payment reminders. Add a Resend API key to Supabase Vault named <code>resend_api_key</code>, and the sending address, on a domain verified in Resend, as <code>reminder_email_from</code>.</p>
                </details>
              )}
            </li>
            <li className={data.physical_address ? m.done : m.todo}><strong>Postal address <span className="sr-only">{data.physical_address ? '(done)' : '(to do)'}</span></strong><span className="muted small">{data.physical_address || 'Add it on the left before sending a campaign.'}</span></li>
            <li className={m.done}><strong>Unsubscribe link</strong><span className="muted small">In every campaign, plus a one-click unsubscribe header for mail apps.</span></li>
            <li className={m.done}>
              <strong>Bounces and spam complaints</strong>
              <span className="muted small">Added to the unsubscribe list automatically once Resend’s webhook is connected.</span>
              <details><summary className="small">For your administrator</summary>
                <p className="muted small">In Resend, add a webhook to <code>https://api.get-ly.com/api/m/events</code> for bounced, complained and delivered events, and save its signing secret in Supabase Vault as <code>resend_webhook_secret</code>.</p>
              </details>
            </li>
          </ul>
          <p className="muted small" style={{ marginBottom: 0 }}>Want notifications on your phone? <Link href="/dashboard/mobile">Set up the mobile app</Link></p>
        </section>
      </div>
    </div>
  );
}

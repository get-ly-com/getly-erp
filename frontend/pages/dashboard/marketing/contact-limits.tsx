import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import { dateTimeText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

// Contact limits (6960). Caps how many marketing messages one person gets per day and week across email, SMS
// and WhatsApp, and holds messages queued in quiet hours until morning. Receipts and test sends are never limited.
// Enforced by a trigger on the send queues, so every campaign and journey obeys it.

export default function ContactLimitsPage() {
  return <AppShell><ContactLimitsApp /></AppShell>;
}

type Settings = { enabled: boolean; max_per_day: number; max_per_week: number; quiet_on: boolean; quiet_start: number; quiet_end: number; time_zone: string };
type Overview = {
  settings: Settings;
  stats: { skipped: number; delayed: number };
  busiest: { address: string; messages: number }[];
  best_hour: number | null;
  log: { channel: string; address: string; action: 'skipped' | 'delayed'; reason: string; at: string; campaign: string | null }[];
  can_manage: boolean;
};

const HOURS = Array.from({ length: 24 }, (_, h) => h);
const hourText = (h: number) => `${String(h).padStart(2, '0')}:00`;
const CHANNEL: Record<string, string> = { email: 'Email', sms: 'SMS', whatsapp: 'WhatsApp' };
const browserZone = () => { try { return Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC'; } catch { return 'UTC'; } };

function ContactLimitsApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [form, setForm] = useState<Settings | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const next = await rpc<Overview>('marketing', 'contact_limits_overview');
      setData(next);
      setForm(next.settings.enabled ? next.settings : { ...next.settings, time_zone: next.settings.time_zone === 'UTC' ? browserZone() : next.settings.time_zone });
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!form) return;
    run(async () => {
      try {
        await rpc('marketing', 'contact_limits_save', { p_data: form });
        toast.success(form.enabled ? 'Contact limits are on' : 'Contact limits are off');
        await load();
      } catch (err: any) { toast.error('Couldn’t save', { detail: err.message }); }
    });
  };

  const head = (
    <PageHead title="Contact limits" line="Stop over-messaging. Cap how many marketing messages one person gets across email, SMS and WhatsApp, and keep messages out of the night." />
  );

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="Contact limits didn’t load" message={error} onRetry={load} /></div>;
  if (!data || !form) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonStats count={3} /><SkeletonTable rows={4} columns={4} /></div>;

  const set = <K extends keyof Settings>(key: K, value: Settings[K]) => setForm({ ...form, [key]: value });
  const locked = !data.can_manage;

  return (
    <div className="stack">
      <MarketingNav />
      {head}

      <div className="stats">
        <Stat label="Status" value={data.settings.enabled ? 'On' : 'Off'} tone={data.settings.enabled ? 'good' : 'warn'}
          note={data.settings.enabled ? `${data.settings.max_per_day} a day, ${data.settings.max_per_week} a week` : 'Everyone can be messaged without limit'} />
        <Stat label="Messages stopped" value={data.stats.skipped.toLocaleString()} note="Over the limit, last 30 days" />
        <Stat label="Held for quiet hours" value={data.stats.delayed.toLocaleString()} note="Sent in the morning instead, last 30 days" />
        <Stat label="Best hour to send" value={data.best_hour === null ? '-' : hourText(data.best_hour)}
          note={data.best_hour === null ? 'Needs a few more email opens' : `Most opens happen then (${data.settings.time_zone})`} />
      </div>

      <section className="card" aria-labelledby="cl-rules">
        <h2 id="cl-rules" className={m.title}>Rules</h2>
        {locked && <p className="muted small">Only owners and admins can change these.</p>}
        <form onSubmit={save} className={m.fields}>
          <fieldset disabled={locked || busy} style={{ border: 0, padding: 0, margin: 0 }}>
            <label className={`check ${m.check}`}><input type="checkbox" checked={form.enabled} onChange={(e) => set('enabled', e.target.checked)} /> Turn contact limits on</label>
            <div className="form-grid">
              <label>Most messages per person per day
                <input type="number" min={1} max={10} required value={form.max_per_day} onChange={(e) => set('max_per_day', Number(e.target.value))} /></label>
              <label>Most messages per person per week
                <input type="number" min={1} max={50} required value={form.max_per_week} onChange={(e) => set('max_per_week', Number(e.target.value))} /></label>
            </div>
            <label className={`check ${m.check}`}><input type="checkbox" checked={form.quiet_on} onChange={(e) => set('quiet_on', e.target.checked)} /> Quiet hours: hold messages overnight and send them in the morning</label>
            {form.quiet_on && (
              <div className="form-grid">
                <label>Quiet from
                  <select value={form.quiet_start} onChange={(e) => set('quiet_start', Number(e.target.value))}>{HOURS.map((h) => <option key={h} value={h}>{hourText(h)}</option>)}</select></label>
                <label>Until
                  <select value={form.quiet_end} onChange={(e) => set('quiet_end', Number(e.target.value))}>{HOURS.map((h) => <option key={h} value={h}>{hourText(h)}</option>)}</select></label>
                <label>Time zone
                  <input required value={form.time_zone} maxLength={60} placeholder="Asia/Dubai" onChange={(e) => set('time_zone', e.target.value)} /></label>
              </div>
            )}
            <p className="muted small">Counts campaigns and journeys on every channel. Receipts, password emails and test sends are never limited. A message over the limit is skipped, not delayed.</p>
            <div className="form-actions"><button disabled={locked || busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save rules'}</button></div>
          </fieldset>
        </form>
      </section>

      <div className={m.grid}>
        <section className="card">
          <h3 className={m.title}>Most messaged this week</h3>
          {data.busiest.length === 0 ? <p className="muted" style={{ margin: 0 }}>Nobody got more than one email this week.</p> : (
            <div className="table-wrap"><table>
              <thead><tr><th scope="col">Person</th><th scope="col" className="num">Emails</th></tr></thead>
              <tbody>{data.busiest.map((b) => (
                <tr key={b.address}><td className="wrap">{b.address}</td>
                  <td className="num">{b.messages} {data.settings.enabled && b.messages >= data.settings.max_per_week && <span className="badge warn">At limit</span>}</td></tr>
              ))}</tbody>
            </table></div>
          )}
        </section>

        <section className="card">
          <h3 className={m.title}>Recently stopped or held</h3>
          {data.log.length === 0 ? (
            <EmptyState compact icon="envelope" title="Nothing stopped yet" line="When a message is over the limit or lands in quiet hours, it shows here." />
          ) : (
            <div className="table-wrap"><table>
              <thead><tr><th scope="col">Person</th><th scope="col">What happened</th><th scope="col" className={m.hideSm}>When</th></tr></thead>
              <tbody>{data.log.map((l, i) => (
                <tr key={`${l.at}-${i}`}>
                  <td className="wrap">{l.address}<div className="muted small">{CHANNEL[l.channel] || l.channel}{l.campaign ? ` · ${l.campaign}` : ''}</div></td>
                  <td className="wrap"><span className={`badge ${l.action === 'skipped' ? 'cancelled' : 'pending'}`}>{l.action === 'skipped' ? 'Stopped' : 'Held'}</span> {l.reason}</td>
                  <td className={m.hideSm}>{dateTimeText(l.at)}</td>
                </tr>
              ))}</tbody>
            </table></div>
          )}
        </section>
      </div>
    </div>
  );
}

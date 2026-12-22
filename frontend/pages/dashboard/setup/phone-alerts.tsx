// Setup > Phone alerts: per kind of alert, does it buzz your phone; plus quiet hours and weekends.
// Security alerts always go through. Held-back alerts still show in the app. Saved per company (core.push_prefs, 8420).
import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function PhoneAlertSettings() {
  return <AppShell><PhoneAlerts /></AppShell>;
}

type Category = { key: string; label: string; hint: string; locked: boolean; phone: boolean; held_7_days: number };
type Held = { title: string | null; category: string; reason: string; created_at: string };
type Prefs = {
  categories: Category[]; quiet_on: boolean; from_hour: number; to_hour: number;
  time_zone: string; weekends_off: boolean; recent_held: Held[];
};

const HOURS = Array.from({ length: 24 }, (_, h) => h);
const hourLabel = (h: number) => new Date(2000, 0, 1, h).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
const browserZone = () => {
  try { return Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC'; } catch { return 'UTC'; }
};

function PhoneAlerts() {
  const [data, setData] = useState<Prefs | null>(null);
  const [draft, setDraft] = useState<Prefs | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const take = (d: Prefs) => {
    setData(d);
    setDraft({ ...d, time_zone: d.time_zone === 'UTC' && !d.quiet_on ? browserZone() : d.time_zone });
  };

  const load = useCallback(async () => {
    try {
      take(await rpc<Prefs>('core', 'push_prefs_get'));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const setPhone = (key: string, phone: boolean) =>
    setDraft((d) => d && ({ ...d, categories: d.categories.map((c) => (c.key === key ? { ...c, phone } : c)) }));
  const setAll = (phone: boolean) =>
    setDraft((d) => d && ({ ...d, categories: d.categories.map((c) => (c.locked ? c : { ...c, phone })) }));
  const patch = (p: Partial<Prefs>) => setDraft((d) => d && ({ ...d, ...p }));

  const save = () => run(async () => {
    if (!draft) return;
    try {
      take(await rpc<Prefs>('core', 'push_prefs_save', {
        p_categories: draft.categories.map((c) => ({ key: c.key, phone: c.phone })),
        p_quiet_on: draft.quiet_on, p_from_hour: draft.from_hour, p_to_hour: draft.to_hour,
        p_time_zone: draft.time_zone, p_weekends_off: draft.weekends_off,
      }));
      toast.success('Phone alert settings saved');
    } catch (err: any) { toast.error('Your settings didn’t save', { detail: err.message }); }
  });

  const why = (c: Category) => run(async () => {
    try {
      const r = await rpc<{ allowed: boolean; reason: string }>('core', 'push_prefs_check', { p_category: c.key });
      const say = r.allowed ? toast.success : toast.info;
      say(r.allowed ? `${c.label}: would reach your phone now` : `${c.label}: held back right now`, { detail: r.reason });
    } catch (err: any) { toast.error('Couldn’t check', { detail: err.message }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Phone alerts</h1>
        <p className="muted">Choose which alerts buzz your phone, and when your phone stays quiet. Everything still shows in the app.</p>
      </div>
      <div className="actions">
        <Link href="/dashboard/mobile" className="button ghost">Phone home</Link>
        <Link href="/dashboard/setup/notifications" className="button ghost">App and email alerts</Link>
        <Link href="/dashboard/integrations/push-alerts" className="button ghost">Team alerts (Pushover)</Link>
      </div>
    </div>
  );

  if (!draft || !data) {
    return (
      <div className="stack">
        {head}
        {error ? <ErrorNotice title="Your settings didn’t load" message={error} onRetry={load} /> : <div role="status" aria-label="Loading"><SkeletonTable rows={8} columns={3} /></div>}
      </div>
    );
  }

  const changed = JSON.stringify(draft) !== JSON.stringify(data);

  return (
    <div className="stack">
      {head}

      <section className="card stack">
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center', justifyContent: 'space-between' }}>
          <h3 style={{ margin: 0 }}>What buzzes your phone</h3>
          <span style={{ display: 'flex', gap: 8 }}>
            <button type="button" className="ghost small" disabled={busy} onClick={() => setAll(true)}>All on</button>
            <button type="button" className="ghost small" disabled={busy} onClick={() => setAll(false)}>Only security</button>
          </span>
        </div>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Kind of alert</th><th>On my phone</th><th>Held back (7 days)</th><th /></tr></thead>
            <tbody>
              {draft.categories.map((c) => (
                <tr key={c.key}>
                  <td><strong>{c.label}</strong><div className="muted small">{c.hint}</div></td>
                  <td>
                    <label style={{ display: 'flex', gap: 8, alignItems: 'center', fontWeight: 400 }}>
                      <input type="checkbox" checked={c.phone} disabled={c.locked || busy}
                        onChange={(e) => setPhone(c.key, e.target.checked)} aria-label={`Send ${c.label.toLowerCase()} alerts to my phone`} />
                      {c.locked ? 'Always' : c.phone ? 'On' : 'Off'}
                    </label>
                  </td>
                  <td>{c.held_7_days}</td>
                  <td><button type="button" className="ghost small" disabled={busy} onClick={() => why(c)}>Why?</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>

      <section className="card stack">
        <h3 style={{ margin: 0 }}>Quiet hours</h3>
        <p className="muted small" style={{ margin: 0 }}>During quiet hours your phone stays silent. Security alerts still come through.</p>
        <label style={{ display: 'flex', gap: 8, alignItems: 'center', fontWeight: 400 }}>
          <input type="checkbox" checked={draft.quiet_on} disabled={busy} onChange={(e) => patch({ quiet_on: e.target.checked })} />
          Keep my phone quiet at night
        </label>
        <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
          <label style={{ flex: '1 1 140px' }}>From
            <select value={draft.from_hour} disabled={busy || !draft.quiet_on} onChange={(e) => patch({ from_hour: Number(e.target.value) })}>
              {HOURS.map((h) => <option key={h} value={h}>{hourLabel(h)}</option>)}
            </select>
          </label>
          <label style={{ flex: '1 1 140px' }}>Until
            <select value={draft.to_hour} disabled={busy || !draft.quiet_on} onChange={(e) => patch({ to_hour: Number(e.target.value) })}>
              {HOURS.map((h) => <option key={h} value={h}>{hourLabel(h)}</option>)}
            </select>
          </label>
          <label style={{ flex: '2 1 220px' }}>Time zone
            <input value={draft.time_zone} disabled={busy} onChange={(e) => patch({ time_zone: e.target.value })} placeholder="e.g. Asia/Dubai" />
          </label>
        </div>
        {draft.quiet_on && draft.from_hour === draft.to_hour && <p className="muted small" style={{ margin: 0 }}>From and until are the same hour, so quiet hours won’t do anything.</p>}
        <label style={{ display: 'flex', gap: 8, alignItems: 'center', fontWeight: 400 }}>
          <input type="checkbox" checked={draft.weekends_off} disabled={busy} onChange={(e) => patch({ weekends_off: e.target.checked })} />
          No phone alerts on Saturday and Sunday
        </label>
      </section>

      <div className="form-actions">
        <button className="primary" disabled={busy || !changed} onClick={save}>{busy ? 'Saving…' : 'Save'}</button>
        {changed && <button className="ghost" disabled={busy} onClick={() => take(data)}>Undo changes</button>}
      </div>

      <section className="card stack">
        <h3 style={{ margin: 0 }}>Recently held back</h3>
        {draft.recent_held.length === 0
          ? <EmptyState compact tone="done" icon="inbox" title="Nothing held back" line="Every alert reached your phone." />
          : (
            <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
              {draft.recent_held.map((h, i) => (
                <li key={`${h.created_at}-${i}`}>
                  <strong>{h.title || 'Alert'}</strong>
                  <span className="muted small"> · {new Date(h.created_at).toLocaleString()}</span>
                  <div className="muted small">{h.reason}</div>
                </li>
              ))}
            </ul>
          )}
      </section>
    </div>
  );
}

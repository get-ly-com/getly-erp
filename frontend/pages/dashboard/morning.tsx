import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card } from '@/components/PlanningKit';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';

// Morning summary settings: on/off, send time and time zone, WhatsApp, and a live preview of
// today's email (its Approve / Reject links are real and work once).

// full: also gets the company's money. Missing before migration 9280, when only those people were allowed in.
type Prefs = { allowed: boolean; full?: boolean; approves?: boolean; saved?: boolean; enabled: boolean; send_time: string; tz: string; whatsapp: boolean; phone: string | null;
  recent?: { for_date: string; status: string; error: string | null }[] };

const zones = (): string[] => {
  try { return (Intl as any).supportedValuesOf('timeZone'); } catch { return ['UTC']; }
};

async function post(body: Record<string, unknown>) {
  const { data } = await getSupabase().auth.getSession();
  const r = await fetch('/api/morning/run', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
    body: JSON.stringify(body)
  });
  const json = await r.json().catch(() => null);
  if (!r.ok) throw new Error(json?.error || 'That didn’t work');
  return json;
}

function MorningPage() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const [prefs, setPrefs] = useState<Prefs | null>(null);
  const [preview, setPreview] = useState<{ subject: string; html: string; ai: boolean } | null>(null);
  const [busy, setBusy] = useState('');
  const [loadError, setLoadError] = useState('');
  const [previewError, setPreviewError] = useState('');

  const load = useCallback(async () => {
    try {
      const p = await rpc<Prefs>('planning', 'morning_get_prefs');
      if (p.allowed && !p.saved) p.tz = Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC';
      setPrefs(p);
      setLoadError('');
    } catch (e: any) { setLoadError(e.message || 'We couldn’t load your morning summary settings.'); }
  }, []);
  useEffect(() => { if (tenant) load(); }, [tenant, load]);

  const save = async (next: Prefs) => {
    setBusy('save');
    try {
      setPrefs(await rpc<Prefs>('planning', 'morning_save_prefs', { p_enabled: next.enabled, p_send_time: next.send_time, p_tz: next.tz, p_whatsapp: next.whatsapp, p_phone: next.phone || null }));
      toast.success('Saved');
    } catch (e: any) { toast.error(e.message); } finally { setBusy(''); }
  };
  const showPreview = async () => {
    setBusy('preview');
    setPreviewError('');
    try { setPreview(await post({ tenant, mode: 'preview' })); } catch (e: any) { setPreviewError(e.message); } finally { setBusy(''); }
  };
  const sendNow = async () => {
    setBusy('send');
    try { await post({ tenant, mode: 'send' }); toast.success('Sent to your email'); load(); } catch (e: any) { toast.error(e.message); } finally { setBusy(''); }
  };

  if (loadError && !prefs) return <div className="card"><ErrorNotice title="Morning email didn’t load" message={loadError} onRetry={load} /></div>;
  if (!prefs) return <div className="card" aria-busy="true"><span className="sr-only" role="status">Loading your morning summary settings</span><SkeletonText lines={4} /></div>;
  if (!prefs.allowed) return <Card title="Morning email"><p>The morning email isn’t open to your role yet.</p></Card>;

  const lastFailed = prefs.recent?.[0] && /fail|error/i.test(prefs.recent[0].status) ? prefs.recent[0] : null;
  const row = { display: 'flex', gap: 8, alignItems: 'center', minHeight: 44 } as const;

  return (
    <div style={{ display: 'grid', gap: 16, maxWidth: 760, minWidth: 0 }}>
      <h1>Morning email</h1>
      <p role="status" aria-live="polite" style={{ margin: 0, fontSize: 'var(--text-lg)', fontWeight: 550 }}>
        {!prefs.saved ? 'Not set up yet. Choose a time below and save.'
          : prefs.enabled ? `On: arrives at ${prefs.send_time.slice(0, 5)} (${prefs.tz})${prefs.whatsapp ? ', also on WhatsApp' : ''}.`
            : 'Off: no email is being sent.'}
        {lastFailed && <span style={{ display: 'block', fontSize: 'var(--text-sm)', fontWeight: 400, color: 'var(--danger)' }}>Last send failed on {lastFailed.for_date}{lastFailed.error ? `: ${lastFailed.error}` : ''}. Check the settings, then email it to yourself to test.</span>}
      </p>
      <p className="muted">
        {prefs.full === false
          ? 'One email each morning with only your own work: today’s shift,' + (prefs.approves ? ' requests waiting for your approval,' : '') + ' and your tasks due today or late. No email on days when there is nothing for you.'
          : 'One email each morning: your cash position and any shortfall, who owes you money, requests waiting for your approval, what your agents want you to decide, and today’s tasks. Answer your agents from the email in one tap.'}
      </p>
      <Card title="Settings">
        <form onSubmit={(e) => { e.preventDefault(); save(prefs); }} style={{ display: 'grid', gap: 12 }}>
          <label style={row}>
            <input type="checkbox" checked={prefs.enabled} onChange={(e) => setPrefs({ ...prefs, enabled: e.target.checked })} /> Send me the morning email
          </label>
          <label>Send at <input type="time" value={prefs.send_time} onChange={(e) => setPrefs({ ...prefs, send_time: e.target.value })} required /></label>
          <label>Time zone{' '}
            <select value={prefs.tz} onChange={(e) => setPrefs({ ...prefs, tz: e.target.value })}>
              {Array.from(new Set(['UTC', prefs.tz, ...zones()])).map((z) => <option key={z} value={z}>{z}</option>)}
            </select>
          </label>
          <label style={row}>
            <input type="checkbox" checked={prefs.whatsapp} onChange={(e) => setPrefs({ ...prefs, whatsapp: e.target.checked })} /> Also send a short version on WhatsApp
          </label>
          {prefs.whatsapp && <label>WhatsApp number  <input type="tel" inputMode="tel" autoComplete="tel" placeholder="+447700900123" value={prefs.phone || ''} onChange={(e) => setPrefs({ ...prefs, phone: e.target.value })} /></label>}
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <button type="submit" className="primary always" disabled={!!busy} aria-busy={busy === 'save'}>{busy === 'save' ? 'Saving…' : 'Save'}</button>
            <button type="button" onClick={showPreview} disabled={!!busy}>{busy === 'preview' ? 'Writing…' : 'See today’s email'}</button>
            <button type="button" onClick={sendNow} disabled={!!busy || !prefs.saved} title={prefs.saved ? undefined : 'Save your settings first'}>{busy === 'send' ? 'Sending…' : 'Email it to me now'}</button>
          </div>
        </form>
        {!prefs.saved && <p className="muted small" style={{ marginBottom: 0 }}>Save once to switch on “Email it to me now”.</p>}
        {!!prefs.recent?.length && (
          <div style={{ marginTop: 12 }}>
            <h3 className="small" style={{ margin: '0 0 6px' }}>Recent sends</h3>
            <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 4 }}>
              {prefs.recent.map((r) => {
                const bad = /fail|error/i.test(r.status);
                return (
                  <li key={`${r.for_date}-${r.status}`} className="small" style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'baseline' }}>
                    <span className="num">{r.for_date}</span>
                    <span className={`badge ${bad ? 'rejected' : r.status === 'skipped' ? '' : 'active'}`}>{bad ? 'Failed' : r.status === 'skipped' ? (r.error ? 'Not sent' : 'Nothing due, not sent') : r.status}</span>
                    {r.error && <span className="muted" style={{ overflowWrap: 'anywhere' }}>{r.error}</span>}
                  </li>
                );
              })}
            </ul>
          </div>
        )}
      </Card>
      <ErrorNotice title="We couldn’t write today’s email" message={previewError} onRetry={showPreview} />
      {busy === 'preview' && <div className="card" aria-busy="true"><span className="sr-only" role="status">Writing today’s email</span><SkeletonText lines={6} /></div>}
      {preview && (
        <Card title={preview.subject} aside={preview.ai ? 'Written by Claude' : prefs.full === false ? undefined : 'Plain version (AI not connected)'}>
          <iframe title="Morning email preview" sandbox="allow-popups" srcDoc={preview.html.replace('<body', '<head><base target="_blank"></head><body')} style={{ width: '100%', height: 'min(900px, 75vh)', border: 0, display: 'block' }} />
        </Card>
      )}
    </div>
  );
}

export default function Morning() {
  return <AppShell><MorningPage /></AppShell>;
}

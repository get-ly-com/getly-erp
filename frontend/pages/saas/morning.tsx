import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';

// Morning summary settings: on/off, send time and time zone, WhatsApp, and a live preview of
// today's email (its Approve / Reject links are real and work once).

type Prefs = { allowed: boolean; saved?: boolean; enabled: boolean; send_time: string; tz: string; whatsapp: boolean; phone: string | null;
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

  const load = useCallback(async () => {
    const p = await rpc<Prefs>('planning', 'morning_get_prefs');
    if (p.allowed && !p.saved) p.tz = Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC';
    setPrefs(p);
  }, []);
  useEffect(() => { if (tenant) load().catch((e) => toast.error(e.message)); }, [tenant, load]);

  const save = async (next: Prefs) => {
    setBusy('save');
    try {
      setPrefs(await rpc<Prefs>('planning', 'morning_save_prefs', { p_enabled: next.enabled, p_send_time: next.send_time, p_tz: next.tz, p_whatsapp: next.whatsapp, p_phone: next.phone || null }));
      toast.success('Saved');
    } catch (e: any) { toast.error(e.message); } finally { setBusy(''); }
  };
  const showPreview = async () => {
    setBusy('preview');
    try { setPreview(await post({ tenant, mode: 'preview' })); } catch (e: any) { toast.error(e.message); } finally { setBusy(''); }
  };
  const sendNow = async () => {
    setBusy('send');
    try { await post({ tenant, mode: 'send' }); toast.success('Sent to your email'); load(); } catch (e: any) { toast.error(e.message); } finally { setBusy(''); }
  };

  if (!prefs) return <div className="card">Loading…</div>;
  if (!prefs.allowed) return <Card title="Morning summary"><p>Only owners and managers get the morning summary.</p></Card>;

  return (
    <div style={{ display: 'grid', gap: 16, maxWidth: 760 }}>
      <h1>Morning summary</h1>
      <p className="muted">One email each morning: your cash position and any shortfall, who owes you money, what your agents are waiting on you to approve, and today’s tasks. Approve or reject from the email in one tap.</p>
      <Card title="Settings">
        <form onSubmit={(e) => { e.preventDefault(); save(prefs); }} style={{ display: 'grid', gap: 12 }}>
          <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
            <input type="checkbox" checked={prefs.enabled} onChange={(e) => setPrefs({ ...prefs, enabled: e.target.checked })} /> Send me the morning summary
          </label>
          <label>Send at <input type="time" value={prefs.send_time} onChange={(e) => setPrefs({ ...prefs, send_time: e.target.value })} required /></label>
          <label>Time zone{' '}
            <select value={prefs.tz} onChange={(e) => setPrefs({ ...prefs, tz: e.target.value })}>
              {Array.from(new Set(['UTC', prefs.tz, ...zones()])).map((z) => <option key={z} value={z}>{z}</option>)}
            </select>
          </label>
          <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
            <input type="checkbox" checked={prefs.whatsapp} onChange={(e) => setPrefs({ ...prefs, whatsapp: e.target.checked })} /> Also send a short version on WhatsApp
          </label>
          {prefs.whatsapp && <label>WhatsApp number <input type="tel" placeholder="+447700900123" value={prefs.phone || ''} onChange={(e) => setPrefs({ ...prefs, phone: e.target.value })} /></label>}
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <button type="submit" className="primary" disabled={!!busy}>{busy === 'save' ? 'Saving…' : 'Save'}</button>
            <button type="button" onClick={showPreview} disabled={!!busy}>{busy === 'preview' ? 'Writing…' : 'See today’s summary'}</button>
            <button type="button" onClick={sendNow} disabled={!!busy || !prefs.saved}>{busy === 'send' ? 'Sending…' : 'Email it to me now'}</button>
          </div>
        </form>
        {!!prefs.recent?.length && (
          <p className="muted" style={{ marginTop: 12 }}>Recent: {prefs.recent.map((r) => `${r.for_date} ${r.status}${r.error ? ` (${r.error})` : ''}`).join(' · ')}</p>
        )}
      </Card>
      {preview && (
        <Card title={preview.subject} aside={preview.ai ? 'Written by Claude' : 'Plain version (AI not connected)'}>
          <iframe title="Morning summary preview" srcDoc={preview.html.replace('<body', '<head><base target="_blank"></head><body')} style={{ width: '100%', height: 900, border: 0 }} />
        </Card>
      )}
    </div>
  );
}

export default function Morning() {
  return <AppShell><MorningPage /></AppShell>;
}

import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import InstallAppButton from '@/components/InstallAppButton';
import MobileHome from '@/components/MobileHome';
import { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { useOffline } from '@/lib/offline';
import { currentSubscription, disablePush, enablePush, pushSupported } from '@/lib/push';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

// The phone home. Opened with no signal, the full app shell can't check the account, so the
// home is shown in a plain frame from what was kept on the phone; everything on it still works.
export default function MobileApp() {
  const [offlineStart, setOfflineStart] = useState<boolean | null>(null);
  useEffect(() => { setOfflineStart(typeof navigator !== 'undefined' && navigator.onLine === false); }, []);
  if (offlineStart === null) return null;
  if (offlineStart) {
    return (
      <main style={{ minHeight: '100vh', background: 'var(--bg)', padding: '16px' }}>
        <div style={{ maxWidth: 640, margin: '0 auto 16px', display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
          <strong style={{ fontSize: 'var(--text-lg)' }}>Get-ly</strong>
          <button className="ghost small" onClick={() => window.location.reload()}>Reload</button>
        </div>
        <MobileHome />
      </main>
    );
  }
  return <AppShell><MobilePage /></AppShell>;
}

function MobilePage() {
  return (
    <div className="stack">
      <PageHead title="Phone home" line="The things you do every day, in big buttons. They work with no signal and send when you’re back online." />
      <MobileHome />
      <details style={{ marginTop: 'var(--s-4)' }}>
        <summary style={{ cursor: 'pointer', fontWeight: 600 }}>Install the app and notifications</summary>
        <div style={{ marginTop: 'var(--s-3)' }}><MobileAppScreen /></div>
      </details>
    </div>
  );
}

type Status = {
  company_enabled: boolean; platform_ready: boolean; public_key: string; is_demo: boolean; role: string;
  devices: { endpoint: string; user_agent: string | null; created_at: string; last_ok_at: string | null }[]; offline_synced: number;
};

const deviceName = (agent: string | null) => {
  const a = agent || '';
  const os = /iPhone|iPad/.test(a) ? 'iPhone or iPad' : /Android/.test(a) ? 'Android' : /Mac/.test(a) ? 'Mac' : /Windows/.test(a) ? 'Windows' : 'Device';
  const browser = /Edg\//.test(a) ? 'Edge' : /Chrome\//.test(a) ? 'Chrome' : /Firefox\//.test(a) ? 'Firefox' : /Safari\//.test(a) ? 'Safari' : 'browser';
  return `${os}, ${browser}`;
};

function MobileAppScreen() {
  const account = useAccount();
  const { online, pending, flush } = useOffline();
  const [status, setStatus] = useState<Status | null>(null);
  const [error, setError] = useState('');
  const [here, setHere] = useState<string | null>(null);
  const [installed, setInstalled] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setStatus(await rpc<Status>('marketing', 'push_status'));
      const sub = await currentSubscription().catch(() => null);
      setHere(sub ? sub.endpoint : null);
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => {
    load();
    setInstalled(window.matchMedia?.('(display-mode: standalone)').matches || (navigator as any).standalone === true);
  }, [load]);

  const turnOn = () => run(async () => {
    try {
      await enablePush(status!.public_key);
      toast.success('Notifications are on for this device', { detail: 'Approvals and alerts will show up here.' });
      load();
    } catch (err: any) { toast.error('Notifications didn’t turn on', { detail: err.message }); }
  });
  const turnOff = () => run(async () => {
    await disablePush();
    toast.info('Notifications are off for this device');
    load();
  });
  const test = () => run(async () => {
    try {
      await rpc('marketing', 'push_test');
      toast.success('Test sent', { detail: 'It should arrive within a minute.' });
    } catch (err: any) { toast.error('The test didn’t go out', { detail: err.message }); }
  });
  const setCompany = (enabled: boolean) => run(async () => {
    try {
      await rpc('marketing', 'push_set_company', { p_enabled: enabled });
      toast.success(enabled ? 'Notifications switched on for the company' : 'Notifications switched off for the company');
      load();
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  const head = null;
  if (!online && !status) return <p className="muted">Install and notification settings need signal.</p>;
  if (error) return <div className="stack">{head}<ErrorNotice title="This didn’t load" message={error} onRetry={load} /></div>;
  if (!status) return <div className="stack">{head}<SkeletonStats count={3} /></div>;

  const supported = pushSupported();
  const onHere = Boolean(here && status.devices.some((d) => d.endpoint === here));

  return (
    <div className="stack">
      {head}
      <div className={m.grid}>
        <section className="card">
          <h3 className={m.title}>Install</h3>
          {installed ? <p className="muted" style={{ marginTop: 0 }}>You’re using the installed app on this device.</p> : (
            <>
              <p className="muted" style={{ marginTop: 0 }}>Add Get-ly to your home screen or desktop. It opens in its own window, starts on Today, and has shortcuts to clock in and to My day.</p>
              <div className={m.row}><InstallAppButton /></div>
              <ul className={m.checklist} style={{ marginTop: 'var(--s-3)' }}>
                <li className={m.done}><strong>Android and Chrome or Edge</strong><span className="muted small">Use Install app above, or the browser menu, then Install.</span></li>
                <li className={m.done}><strong>iPhone and iPad</strong><span className="muted small">In Safari, tap Share, then Add to Home Screen.</span></li>
              </ul>
            </>
          )}
          <p className={m.hint}>There is no separate App Store or Google Play app. The installed web app is the mobile app.</p>
        </section>

        <section className="card">
          <h3 className={m.title}>Works offline</h3>
          <p className="muted" style={{ marginTop: 0 }}>With no signal you can still <Link href="/dashboard/hr/attendance">clock in and out</Link>, claim an expense with its receipt photo, ask for leave, decide leave and expense approvals, read your last 3 payslips, and mark <Link href="/dashboard/field/my-jobs">field jobs</Link> as on the way, arrived or completed. Each update keeps the time you made it and is sent once you’re back online. Sending twice never counts twice.</p>
          <div className="stats">
            <div className="card"><div className="stat-label">Right now</div><div className="stat-value">{online ? 'Online' : 'Offline'}</div></div>
            <div className="card"><div className="stat-label">Waiting to send</div><div className="stat-value">{pending.length}</div></div>
            <div className="card"><div className="stat-label">Sent from offline</div><div className="stat-value">{status.offline_synced}</div><span className="muted">Last 30 days</span></div>
          </div>
          {pending.length > 0 && (
            <>
              <ul className={m.ops} style={{ marginTop: 'var(--s-3)' }}>{pending.map((op) => <li key={op.id}><span>{op.label}</span><span className="muted">{new Date(op.at).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' })}</span></li>)}</ul>
              {online && <div className="form-actions"><button onClick={() => flush()}>Send now</button></div>}
            </>
          )}
        </section>

        <section className="card">
          <h3 className={m.title}>Notifications</h3>
          <ul className={m.checklist}>
            <li className={status.platform_ready ? m.done : m.todo}><strong>Set up for this workspace</strong>
              <span className="muted small">{status.platform_ready ? 'Ready.' : 'Not set up yet. Your administrator adds the push keys in Supabase Vault.'}</span></li>
            <li className={status.company_enabled ? m.done : m.todo}><strong>Switched on for {status.is_demo ? 'this company' : 'your company'}</strong>
              <span className="muted small">{status.is_demo ? 'Turned off in the demo account.' : status.company_enabled ? 'On. Each person chooses on their own devices.' : 'Off. An owner or admin switches it on.'}</span></li>
            <li className={onHere ? m.done : m.todo}><strong>This device</strong>
              <span className="muted small">{!supported ? 'This browser can’t show notifications from websites. On iPhone, install the app first, then open it from the home screen.' : onHere ? 'On. You’ll get approvals and alerts here.' : 'Off.'}</span></li>
          </ul>
          <div className="form-actions">
            {supported && !onHere && <button className="primary" onClick={turnOn} disabled={busy || !status.company_enabled || !status.platform_ready || status.is_demo}>Turn on for this device</button>}
            {onHere && <button onClick={test} disabled={busy}>Send a test</button>}
            {onHere && <button className="ghost" onClick={turnOff} disabled={busy}>Turn off for this device</button>}
            {account?.isManager && !status.is_demo && <button className="ghost" onClick={() => setCompany(!status.company_enabled)} disabled={busy}>{status.company_enabled ? 'Switch off for everyone' : 'Switch on for the company'}</button>}
          </div>
          {status.devices.length > 0 && (
            <>
              <h4 className="small muted" style={{ margin: 'var(--s-3) 0 6px' }}>Your devices with notifications on</h4>
              <ul className={`${m.device} ${m.ops}`}>{status.devices.map((d) => <li key={d.endpoint}><span>{deviceName(d.user_agent)}{d.endpoint === here ? ' (this one)' : ''}</span><span className="muted">{d.last_ok_at ? `Last ${new Date(d.last_ok_at).toLocaleDateString()}` : 'No notifications yet'}</span></li>)}</ul>
            </>
          )}
        </section>
      </div>
    </div>
  );
}

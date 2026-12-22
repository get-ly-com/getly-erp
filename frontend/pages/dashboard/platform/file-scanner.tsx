import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import PlatformNav from '@/components/PlatformNav';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import DashboardTab from '@/components/fileScanner/DashboardTab';
import ScanTab from '@/components/fileScanner/ScanTab';
import SecurityTab from '@/components/fileScanner/SecurityTab';
import SettingsTab from '@/components/fileScanner/SettingsTab';
import { loadHistory, loadSettings, saveSettings, type PastScan } from '@/lib/malware/browser';
import type { FileResult, ScanSettings } from '@/lib/malware/types';
import useFileScan from '@/lib/malware/useFileScan';
import { platformApi } from '@/lib/platform';
import { getSupabase } from '@/lib/supabase';
import css from '@/styles/fileScanner.module.css';

// Platform admin: checks files for malware, backdoors and risky code. The checks are in lib/malware.
export default function FileScannerPage() {
  return <AppShell><PlatformNav /><Gate /></AppShell>;
}

function Gate() {
  const [allowed, setAllowed] = useState<boolean | null>(null);
  useEffect(() => {
    (async () => {
      const ok = Boolean(await platformApi.isAdmin());
      if (ok) {
        const { data: level } = await getSupabase().auth.mfa.getAuthenticatorAssuranceLevel();
        if (level?.currentLevel !== 'aal2') { window.location.replace('/mfa?next=%2Fdashboard%2Fplatform%2Ffile-scanner&reason=required'); return; }
      }
      setAllowed(ok);
    })().catch(() => setAllowed(false));
  }, []);
  if (allowed === null) return <div className="stack" role="status" aria-label="Loading"><Skeleton width={220} height={28} /><Skeleton width="100%" height={160} /></div>;
  if (!allowed) return <div className="stack"><h1>Not available</h1><p className="muted">This page is for the platform&apos;s own admins.</p></div>;
  return <FileScanner />;
}

const TABS = [['dashboard', 'Dashboard'], ['scan', 'Scan'], ['settings', 'Settings'], ['security', 'Security check']] as const;
type Tab = typeof TABS[number][0];

function FileScanner() {
  const [tab, setTab] = useState<Tab>('dashboard');
  const [settings, setSettings] = useState<ScanSettings>(loadSettings);
  const [history, setHistory] = useState<PastScan[]>(loadHistory);
  const { state, error, run, stop } = useFileScan(setHistory);

  const save = useCallback((next: ScanSettings) => { setSettings(next); saveSettings(next); }, []);
  const trust = (r: FileResult) => {
    save({ ...settings, trustedHashes: [...new Set([...settings.trustedHashes, r.stats.sha256])] });
    toast.success('Marked as trusted', { detail: 'The next scan passes this file unless it changes. Undo it in Settings.' });
  };

  return (
    <div className={`stack ${css.panel}`}>
      <div className="page-head">
        <div>
          <h1>File scanner</h1>
          <p className="muted">Finds malware, backdoors and risky code in files. It reports what it finds and never changes or deletes a file.</p>
        </div>
      </div>
      <div className="tabs" role="tablist" aria-label="File scanner">
        {TABS.map(([key, label]) => (
          <button key={key} type="button" role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
        ))}
      </div>
      {tab === 'dashboard' && <DashboardTab history={history} onScan={() => setTab('scan')} />}
      {/* Kept in the page while hidden, so a running scan and its results survive a change of tab */}
      <div hidden={tab !== 'scan'}><ScanTab state={state} error={error} settings={settings} run={run} stop={stop} onTrust={trust} /></div>
      {tab === 'settings' && <SettingsTab settings={settings} onSave={save} />}
      {tab === 'security' && <SecurityTab />}
    </div>
  );
}

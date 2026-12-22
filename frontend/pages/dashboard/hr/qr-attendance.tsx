import Link from 'next/link';
import { useRouter } from 'next/router';
import AppShell, { useAccount } from '@/components/AppShell';
import { Tabs } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import QrDevices from '@/components/qr/QrDevices';
import QrReport from '@/components/qr/QrReport';
import QrRules from '@/components/qr/QrRules';
import QrScanLog from '@/components/qr/QrScanLog';
import QrToday from '@/components/qr/QrToday';

// QR attendance (migration 8920): today, reports, and for owners and admins the screens, the scan log and the rules.
// Staff see their own time and managers their team; the database decides, the tabs only follow.
export default function QrAttendancePage() {
  return <AppShell><QrAttendance /></AppShell>;
}

type Tab = 'today' | 'reports' | 'screens' | 'scans' | 'rules';
const ALL: { id: Tab; label: string; admin?: boolean }[] = [
  { id: 'today', label: 'Today' }, { id: 'reports', label: 'Reports' }, { id: 'screens', label: 'Screens', admin: true }, { id: 'scans', label: 'Scan log', admin: true }, { id: 'rules', label: 'Rules', admin: true }
];

function QrAttendance() {
  const router = useRouter();
  const account = useAccount();
  const tabs = ALL.filter((t) => !t.admin || account?.isManager);
  const tab = tabs.find((t) => t.id === router.query.tab)?.id || 'today';
  const go = (id: Tab) => router.replace({ pathname: router.pathname, query: id === 'today' ? {} : { tab: id } }, undefined, { shallow: true });
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div><h1>QR attendance</h1><p className="muted">Staff scan the code on a screen at work to check in and out. Hours go to Attendance for approval and pay.</p></div>
        <div className="row-actions"><Link href="/dashboard/hr/scan" className="button always">Scan in or out</Link></div>
      </div>
      <Tabs<Tab> value={tab} options={tabs} onChange={go} />
      {tab === 'today' && <QrToday onSetUp={go} />}
      {tab === 'reports' && <QrReport />}
      {tab === 'screens' && <QrDevices />}
      {tab === 'scans' && <QrScanLog />}
      {tab === 'rules' && <QrRules />}
    </div>
  );
}

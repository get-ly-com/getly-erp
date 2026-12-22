import { Tabs } from '@/components/admin/AdminKit';
import { PlatformPage } from '@/components/admin/PlatformGate';
import CopySetup from '@/components/admin/setup/CopySetup';
import FileSpace from '@/components/admin/setup/FileSpace';
import useTab from '@/components/admin/useTab';

const TABS = [['space', 'File space'], ['copy', 'Copy a setup']] as const;
type Tab = typeof TABS[number][0];
const KEYS = TABS.map(([key]) => key);

export default function PlatformSetupPage() {
  return <PlatformPage title="Space and setup" line="How much each company can store, and giving a company a ready setup."><Setup /></PlatformPage>;
}

function Setup() {
  const [tab, setTab] = useTab<Tab>(KEYS);
  return (
    <div className="stack">
      <Tabs label="Space and setup sections" tabs={TABS} value={tab} onChange={setTab} />
      {tab === 'space' ? <FileSpace /> : <CopySetup />}
    </div>
  );
}

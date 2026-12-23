import { Tabs } from '@/components/admin/AdminKit';
import { PlatformPage } from '@/components/admin/PlatformGate';
import useTab from '@/components/admin/useTab';
import Alarm from '@/components/admin/watch/Alarm';
import ErrorInbox from '@/components/admin/watch/ErrorInbox';

const TABS = [['alarm', 'Alarm'], ['errors', 'Errors']] as const;
type Tab = typeof TABS[number][0];
const KEYS: Tab[] = ['alarm', 'errors'];

// Platform admins only (migrations 9300 and 9310). The database checks the admin list and two-step sign-in.
export default function PlatformProblemsPage() {
  return (
    <PlatformPage title="Problems" line="Find out that something is broken before a customer tells you.">
      <Problems />
    </PlatformPage>
  );
}

function Problems() {
  const [tab, setTab] = useTab<Tab>(KEYS);
  return (
    <div className="stack">
      <Tabs label="Problems sections" tabs={TABS} value={tab} onChange={setTab} />
      {tab === 'alarm' ? <Alarm /> : <ErrorInbox />}
    </div>
  );
}

import { Tabs } from '@/components/admin/AdminKit';
import { PlatformPage } from '@/components/admin/PlatformGate';
import ApiLimitsPanel from '@/components/admin/features/ApiLimitsPanel';
import EarlyAccessPanel from '@/components/admin/features/EarlyAccessPanel';
import FlagsPanel from '@/components/admin/features/FlagsPanel';
import useTab from '@/components/admin/useTab';

const TABS = [['releases', 'Feature releases'], ['early-access', 'Early access'], ['api-limits', 'API limits']] as const;
type Tab = typeof TABS[number][0];
const KEYS = TABS.map(([key]) => key);

export default function PlatformFeaturesPage() {
  return (
    <PlatformPage title="Features" line="Choose which companies get a new feature first, and how fast a company may call the API.">
      <Features />
    </PlatformPage>
  );
}

function Features() {
  const [tab, setTab] = useTab<Tab>(KEYS);
  return (
    <div className="stack">
      <Tabs label="Feature sections" tabs={TABS} value={tab} onChange={setTab} />
      {tab === 'releases' && <FlagsPanel />}
      {tab === 'early-access' && <EarlyAccessPanel />}
      {tab === 'api-limits' && <ApiLimitsPanel />}
    </div>
  );
}

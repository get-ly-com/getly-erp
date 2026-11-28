import { useState } from 'react';
import AppShell from '@/components/AppShell';
import DailyRollupPanel from '@/components/DailyRollupPanel';
import EventBusPanel from '@/components/EventBusPanel';
import IntegrationsNav from '@/components/IntegrationsNav';
import PlatformModules from '@/components/PlatformModules';

// Platform: the modules this workspace runs on and their health, event subscriptions with their delivery
// log and replay, and the nightly daily numbers. Each tab hides itself until its database part is set up.
export default function Platform() {
  return <AppShell><PlatformApp /></AppShell>;
}

const TABS = [['modules', 'Modules'], ['events', 'Event subscriptions'], ['daily', 'Daily numbers']] as const;
type Tab = typeof TABS[number][0];

function PlatformApp() {
  const [tab, setTab] = useState<Tab>('modules');
  return (
    <div className="stack">
      <IntegrationsNav />
      <div className="page-head">
        <div>
          <h1>Platform</h1>
          <p className="muted">What this workspace is made of and how its parts talk to each other.</p>
        </div>
      </div>
      <div className="tabs" role="tablist">
        {TABS.map(([key, label]) => (
          <button key={key} role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
        ))}
      </div>
      {tab === 'modules' && <PlatformModules />}
      {tab === 'events' && <EventBusPanel />}
      {tab === 'daily' && <DailyRollupPanel />}
    </div>
  );
}

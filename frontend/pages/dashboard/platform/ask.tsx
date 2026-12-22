import { useState } from 'react';
import { EnvTabs } from '@/components/admin/AdminKit';
import { PlatformPage } from '@/components/admin/PlatformGate';
import AskBox from '@/components/admin/ask/AskBox';
import type { Env } from '@/lib/platformAdmin';

export default function PlatformAskPage() {
  return (
    <PlatformPage title="Ask" line="Ask about ErpJoy's own customers, money and product in plain words.">
      <Ask />
    </PlatformPage>
  );
}

function Ask() {
  const [env, setEnv] = useState<Env>('live');
  return (
    <div className="stack">
      <EnvTabs env={env} onChange={setEnv} />
      <AskBox env={env} />
    </div>
  );
}

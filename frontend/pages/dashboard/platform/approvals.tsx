import { useState } from 'react';
import { EnvTabs } from '@/components/admin/AdminKit';
import Approvals from '@/components/admin/Approvals';
import { PlatformPage } from '@/components/admin/PlatformGate';
import type { Env } from '@/lib/platformAdmin';

export default function PlatformApprovalsPage() {
  return (
    <PlatformPage title="Approvals" line="Everything waiting for a decision, in one list.">
      <ApprovalsForEnv />
    </PlatformPage>
  );
}

function ApprovalsForEnv() {
  const [env, setEnv] = useState<Env>('live');
  return (
    <div className="stack">
      <EnvTabs env={env} onChange={setEnv} />
      <Approvals env={env} />
    </div>
  );
}

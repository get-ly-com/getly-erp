import CompanyLifecycle from '@/components/admin/CompanyLifecycle';
import { PlatformPage } from '@/components/admin/PlatformGate';

export default function PlatformLifecyclePage() {
  return (
    <PlatformPage title="Company lifecycle" line="Move a company from trial to active, read-only or closed, and erase closed companies.">
      <CompanyLifecycle />
    </PlatformPage>
  );
}

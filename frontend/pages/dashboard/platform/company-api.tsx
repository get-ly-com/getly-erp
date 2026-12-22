import CompanyKeys from '@/components/admin/api/CompanyKeys';
import { PlatformPage } from '@/components/admin/PlatformGate';

export default function CompanyApiPage() {
  return (
    <PlatformPage title="Company API" line="Let a partner’s system create and manage companies in ErpJoy.">
      <CompanyKeys />
    </PlatformPage>
  );
}

import HealthScreen from '@/components/admin/HealthScreen';
import { PlatformPage } from '@/components/admin/PlatformGate';

export default function PlatformHealthPage() {
  return (
    <PlatformPage title="Customer health" line="Which customers are doing well, which might leave, and why. Scored each night from fixed rules, without AI.">
      <HealthScreen />
    </PlatformPage>
  );
}

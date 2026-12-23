import { PlatformPage } from '@/components/admin/PlatformGate';
import Trends from '@/components/admin/trends/Trends';

// Platform admins only (migration 9450). The database checks the admin list and two-step sign-in.
export default function PlatformTrendsPage() {
  return (
    <PlatformPage title="Trends" line="Which country to sell in next, and why. Every score comes from dated facts you can open and check.">
      <Trends />
    </PlatformPage>
  );
}

import { PlatformPage } from '@/components/admin/PlatformGate';
import PlatformMarketplace from '@/components/market/PlatformMarketplace';

export default function MarketplaceAdminPage() {
  return (
    <PlatformPage title="Marketplace" line="Packages and agents companies can install. Companies see it once the Marketplace feature is switched on for them.">
      <PlatformMarketplace />
    </PlatformPage>
  );
}

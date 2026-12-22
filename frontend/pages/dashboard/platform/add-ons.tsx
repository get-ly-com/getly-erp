import { PlatformPage } from '@/components/admin/PlatformGate';
import PlatformMarketplace from '@/components/market/PlatformMarketplace';

export default function MarketplaceAdminPage() {
  return (
    <PlatformPage title="Add-ons" line="Packages and agents companies can install. Companies see them once the Add-ons feature is switched on for them.">
      <PlatformMarketplace />
    </PlatformPage>
  );
}

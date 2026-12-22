import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Feature from '@/components/Feature';
import MarketCatalog from '@/components/market/MarketCatalog';
import MarketPublisher from '@/components/market/MarketPublisher';

export default function MarketplacePage() {
  return (
    <AppShell>
      <div className="stack">
        <h1>Marketplace</h1>
        <Feature flag="app.marketplace" otherwise={<EmptyState title="Not available yet" line="The marketplace is not open for your company yet." />}>
          <MarketCatalog />
          <MarketPublisher />
        </Feature>
      </div>
    </AppShell>
  );
}

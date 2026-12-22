import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Feature from '@/components/Feature';
import MarketCatalog from '@/components/market/MarketCatalog';
import MarketPublisher from '@/components/market/MarketPublisher';

export default function AddOnsPage() {
  return (
    <AppShell>
      <div className="stack">
        <h1>Add-ons</h1>
        <Feature flag="app.add_ons" otherwise={<EmptyState title="Not available yet" line="Add-ons are not open for your company yet." />}>
          <MarketCatalog />
          <MarketPublisher />
        </Feature>
      </div>
    </AppShell>
  );
}

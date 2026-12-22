import AppShell from '@/components/AppShell';
import LinkManager from '@/components/LinkManager';
import MarketingNav from '@/components/MarketingNav';

export default function PortalLinksPage() {
  return (
    <AppShell>
      <div className="stack">
        <MarketingNav />
        <div className="page-head"><div>
          <h1>Portal links</h1>
          <p className="muted">Links your customers see in the portal, under the menu. Show them to everyone or to one customer group. Suppliers don’t see them.</p>
        </div></div>
        <LinkManager place="customer" />
      </div>
    </AppShell>
  );
}

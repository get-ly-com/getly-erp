import AppShell from '@/components/AppShell';
import LinkManager from '@/components/LinkManager';

export default function CompanyLinksPage() {
  return (
    <AppShell>
      <div className="stack">
        <div className="page-head"><div>
          <h1>Company links</h1>
          <p className="muted">Your own links in the staff menu and in search: a bank, a supplier, a shared drive or any ErpJoy page.</p>
        </div></div>
        <LinkManager place="staff" />
      </div>
    </AppShell>
  );
}

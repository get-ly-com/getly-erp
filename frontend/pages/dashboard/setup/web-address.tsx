import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Feature from '@/components/Feature';
import WebAddress from '@/components/setup/WebAddress';

export default function WebAddressPage() {
  return (
    <AppShell>
      <div className="stack">
        <div><h1>Your web address</h1><p className="muted">Let your team open ErpJoy at an address of your own.</p></div>
        <Feature flag="app.own_domain" otherwise={<EmptyState title="Not available yet" line="Your own web address is not open for your company yet." />}>
          <WebAddress />
        </Feature>
      </div>
    </AppShell>
  );
}

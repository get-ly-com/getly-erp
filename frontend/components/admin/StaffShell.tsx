import { ReactNode } from 'react';
import { BrandLockup } from '@/components/BrandMark';

// The frame for someone on the ErpJoy admin team who has no company of their own. The app frame needs one.
export default function StaffShell({ onSignOut, children }: { onSignOut: () => void; children: ReactNode }) {
  return (
    <div style={{ minHeight: '100vh', background: 'var(--bg)' }}>
      <header style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 12, padding: '12px 20px', borderBottom: '1px solid var(--border)' }}>
        <BrandLockup href="/dashboard/platform" />
        <button type="button" onClick={onSignOut}>Sign out</button>
      </header>
      <main id="main" style={{ maxWidth: 1240, margin: '0 auto', padding: 20 }}>{children}</main>
    </div>
  );
}

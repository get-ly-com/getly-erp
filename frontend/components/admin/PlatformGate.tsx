import { useRouter } from 'next/router';
import { ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import PlatformNav from '@/components/PlatformNav';
import Skeleton from '@/components/Skeleton';
import RoleArea, { RoleContext, useMyRole } from '@/components/admin/RoleArea';
import { type MyRole, loadMyRole } from '@/lib/adminTeam';
import { PLATFORM_SECTIONS, twoStepLink } from '@/lib/platformAdmin';
import { getSupabase } from '@/lib/supabase';

type State = 'checking' | 'allowed' | 'denied' | 'failed';

// Every platform admin page sits behind this one check: on the platform admin list, and signed in with two steps.
// The database refuses admin calls without both; this decides what is shown and sends the person to two-step sign-in.
export default function PlatformGate({ children }: { children: ReactNode }) {
  const [state, setState] = useState<State>('checking');
  const [me, setMe] = useState<MyRole | null>(null);
  const [error, setError] = useState('');

  const check = useCallback(async () => {
    setState('checking');
    try {
      const mine = await loadMyRole();
      if (!mine) { setState('denied'); return; }
      const { data: level, error: levelError } = await getSupabase().auth.mfa.getAuthenticatorAssuranceLevel();
      if (levelError) throw levelError;
      if (level?.currentLevel !== 'aal2') {
        window.location.replace(twoStepLink(window.location.pathname + window.location.search));
        return;
      }
      setMe(mine);
      setState('allowed');
    } catch (err: any) {
      setError(err?.message || 'We couldn’t check your access.');
      setState('failed');
    }
  }, []);
  useEffect(() => { check(); }, [check]);

  if (state === 'checking') return <div className="stack" role="status" aria-label="Loading"><Skeleton width={220} height={28} /><Skeleton width="100%" height={160} /></div>;
  if (state === 'failed') return <ErrorNotice title="We couldn’t check your access" message={error} onRetry={check} />;
  if (state === 'denied' || !me) return <div className="stack"><h1>Not available</h1><p className="muted">This page is for the platform&apos;s own admins.</p></div>;
  return <RoleContext.Provider value={me}>{children}</RoleContext.Provider>;
}

function RoleNav() {
  return <PlatformNav me={useMyRole()} />;
}

// The frame of a platform admin page: app shell, the check, the platform menu, then the title and the page
export function PlatformPage({ title, line, children }: { title?: string; line?: ReactNode; children: ReactNode }) {
  const { pathname } = useRouter();
  // The first page checks each of its tabs itself. A page missing from the menu is for owners.
  const page = PLATFORM_SECTIONS.find((s) => s.path === pathname);
  return (
    <AppShell>
      <PlatformGate>
        <div className="stack">
          <RoleNav />
          {title && (
            <div className="page-head">
              <div>
                <h1>{title}</h1>
                {line && <p className="muted">{line}</p>}
              </div>
            </div>
          )}
          {pathname === '/dashboard/platform' ? children : <RoleArea needs={page?.needs ?? 'owner'} changes={page?.changes}>{children}</RoleArea>}
        </div>
      </PlatformGate>
    </AppShell>
  );
}

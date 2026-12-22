import { ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import PlatformNav from '@/components/PlatformNav';
import Skeleton from '@/components/Skeleton';
import { platformApi } from '@/lib/platform';
import { twoStepLink } from '@/lib/platformAdmin';
import { getSupabase } from '@/lib/supabase';

type State = 'checking' | 'allowed' | 'denied' | 'failed';

// Every platform admin page sits behind this one check: on the platform admin list, and signed in with two steps.
// The database refuses admin calls without both; this decides what is shown and sends the person to two-step sign-in.
export default function PlatformGate({ children }: { children: ReactNode }) {
  const [state, setState] = useState<State>('checking');
  const [error, setError] = useState('');

  const check = useCallback(async () => {
    setState('checking');
    try {
      if (!(await platformApi.isAdmin())) { setState('denied'); return; }
      const { data: level, error: levelError } = await getSupabase().auth.mfa.getAuthenticatorAssuranceLevel();
      if (levelError) throw levelError;
      if (level?.currentLevel !== 'aal2') {
        window.location.replace(twoStepLink(window.location.pathname + window.location.search));
        return;
      }
      setState('allowed');
    } catch (err: any) {
      setError(err?.message || 'We couldn’t check your access.');
      setState('failed');
    }
  }, []);
  useEffect(() => { check(); }, [check]);

  if (state === 'checking') return <div className="stack" role="status" aria-label="Loading"><Skeleton width={220} height={28} /><Skeleton width="100%" height={160} /></div>;
  if (state === 'failed') return <ErrorNotice title="We couldn’t check your access" message={error} onRetry={check} />;
  if (state === 'denied') return <div className="stack"><h1>Not available</h1><p className="muted">This page is for the platform&apos;s own admins.</p></div>;
  return <>{children}</>;
}

// The frame of a platform admin page: app shell, the check, the platform menu, then the title and the page
export function PlatformPage({ title, line, children }: { title?: string; line?: ReactNode; children: ReactNode }) {
  return (
    <AppShell>
      <PlatformGate>
        <div className="stack">
          <PlatformNav />
          {title && (
            <div className="page-head">
              <div>
                <h1>{title}</h1>
                {line && <p className="muted">{line}</p>}
              </div>
            </div>
          )}
          {children}
        </div>
      </PlatformGate>
    </AppShell>
  );
}

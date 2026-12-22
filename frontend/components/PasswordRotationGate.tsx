import { useEffect, useState } from 'react';
import { useRouter } from 'next/router';
import { getSupabase } from '@/lib/supabase';

// Enforces a company's password-expiry rule (migration password_rotation_policy).
// Dormant unless a company has turned it on. Fails open: any error means no gate,
// so this can never lock people out because of a hiccup.
type Status = { enforced?: boolean; due?: boolean; warn?: boolean; expires_at?: string | null };

export default function PasswordRotationGate() {
  const router = useRouter();
  const [warn, setWarn] = useState<Status | null>(null);
  const [dismissed, setDismissed] = useState(false);

  useEffect(() => {
    let active = true;

    const check = async () => {
      try {
        const supabase = getSupabase();
        const { data: { session } } = await supabase.auth.getSession();
        if (!session) { if (active) setWarn(null); return; }

        const { data, error } = await supabase.rpc('my_password_rotation');
        if (error || !active) return;
        const s = (data || {}) as Status;

        if (s.enforced && s.due) {
          if (router.pathname !== '/reset-password') router.replace('/reset-password?expired=1');
          if (active) setWarn(null);
        } else if (s.enforced && s.warn && router.pathname.startsWith('/dashboard')) {
          if (active) setWarn(s);
        } else if (active) {
          setWarn(null);
        }
      } catch {
        /* fail open */
      }
    };

    check();
    const { data: sub } = getSupabase().auth.onAuthStateChange((event) => {
      if (event === 'SIGNED_IN' || event === 'TOKEN_REFRESHED') check();
    });
    return () => { active = false; sub.subscription.unsubscribe(); };
  }, [router.pathname]);

  if (!warn || dismissed) return null;

  const days = warn.expires_at
    ? Math.max(0, Math.ceil((new Date(warn.expires_at).getTime() - Date.now()) / 86_400_000))
    : null;

  return (
    <div
      role="status"
      style={{
        position: 'fixed', left: 0, right: 0, bottom: 0, zIndex: 60,
        background: '#92400e', color: '#fff', padding: '10px 16px',
        display: 'flex', gap: 12, alignItems: 'center', justifyContent: 'center', fontSize: 14,
      }}
    >
      <span>
        Your password {days === 0 ? 'expires today' : days != null ? `expires in ${days} day${days === 1 ? '' : 's'}` : 'is expiring soon'}.{' '}
        <button
          onClick={() => router.push('/reset-password')}
          style={{ background: 'transparent', border: 0, padding: 0, color: '#fff', textDecoration: 'underline', fontWeight: 600, cursor: 'pointer', font: 'inherit' }}
        >
          Change it now
        </button>
      </span>
      <button
        onClick={() => setDismissed(true)}
        aria-label="Dismiss"
        style={{ background: 'transparent', border: 0, color: '#fff', cursor: 'pointer', fontSize: 16, lineHeight: 1 }}
      >
        ×
      </button>
    </div>
  );
}

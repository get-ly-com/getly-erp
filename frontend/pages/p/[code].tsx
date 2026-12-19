import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import { rpc } from '@/lib/db';

export default function PartnerReferralRedirect() {
  const router = useRouter();
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const { code } = router.query;

  useEffect(() => {
    if (!code) return;

    (async () => {
      try {
        const sb = getSupabase();
        const { data: { user }, error: authErr } = await sb.auth.getUser();

        if (authErr || !user) {
          router.push(`/auth/signup?ref=${code}`);
          return;
        }

        // User is logged in; redirect to onboarding or dashboard
        router.push('/dashboard');
      } catch (e) {
        setError(e instanceof Error ? e.message : 'An error occurred');
        setLoading(false);
      }
    })();
  }, [code, router]);

  if (loading) {
    return (
      <div className="flex items-center justify-center min-h-screen">
        <div className="text-center">
          <h1 className="text-2xl font-bold mb-4">Loading...</h1>
        </div>
      </div>
    );
  }

  if (error) {
    return (
      <div className="flex items-center justify-center min-h-screen">
        <div className="text-center text-red-600">
          <h1 className="text-2xl font-bold mb-4">Error</h1>
          <p>{error}</p>
        </div>
      </div>
    );
  }

  return null;
}

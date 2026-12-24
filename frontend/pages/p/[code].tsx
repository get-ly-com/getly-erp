import { useEffect } from 'react';
import Head from 'next/head';
import { useRouter } from 'next/router';
import { signUpPath, startPath } from '@/lib/partnerRef';
import { getSupabase } from '@/lib/supabase';

// A partner's link. New visitors go to sign-up with the partner's code; someone already signed in goes to /start,
// which sends them on to their workspace if they have one.
export default function PartnerLink() {
  const router = useRouter();
  const { code } = router.query;

  useEffect(() => {
    if (!router.isReady) return;
    getSupabase().auth.getSession()
      .then(({ data }) => router.replace(data.session ? startPath(code) : signUpPath(code)), () => router.replace(signUpPath(code)));
  }, [router.isReady, code]);

  return <main className="page"><Head><title>ErpJoy</title><meta name="robots" content="noindex" /></Head><p role="status">Opening ErpJoy…</p></main>;
}

import { useRouter } from 'next/router';
import { useEffect } from 'react';
import { SIGN_IN_AT_ERPJOY, leaveOwnAddress } from '@/lib/appDomain';
import { APP_HOSTS } from '@/lib/appHosts';
import { getSupabase } from '@/lib/supabase';

// On a company's own address (migration 9060): every sign-in, however it happened, is checked before it is kept.
// Does nothing on ErpJoy's own addresses or on online shops.
export default function OwnAddressGuard() {
  const { pathname } = useRouter();
  const shop = pathname.startsWith('/shop') || pathname.startsWith('/store');
  useEffect(() => {
    if (shop || APP_HOSTS.test(window.location.host)) return;
    const { data } = getSupabase().auth.onAuthStateChange((event, session) => {
      if (!session || !['INITIAL_SESSION', 'SIGNED_IN'].includes(event)) return;
      // Outside the callback: Supabase holds a lock while it runs
      setTimeout(() => { leaveOwnAddress(window.location.host).then((left) => { if (left) window.location.assign(SIGN_IN_AT_ERPJOY); }).catch(() => undefined); }, 0);
    });
    return () => data.subscription.unsubscribe();
  }, [shop]);
  return null;
}

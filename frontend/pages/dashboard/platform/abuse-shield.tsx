import { PlatformPage } from '@/components/admin/PlatformGate';
import AbuseShield from '@/components/admin/abuse/AbuseShield';

// Platform admins only (migrations 9330 and 9340). The database checks the admin list and two-step sign-in.
export default function PlatformAbuseShieldPage() {
  return (
    <PlatformPage title="Abuse Shield" line="Stops people using ErpJoy to send spam or pretend to be someone else. It refuses throwaway sign-ups and holds back email. A company’s data is never deleted.">
      <AbuseShield />
    </PlatformPage>
  );
}

import AppShell from '@/components/AppShell';
import PlatformNav from '@/components/PlatformNav';
import ShieldScreen from '@/components/shield/ShieldScreen';

// Platform admins only: who can open ErpJoy at all (migration 8800). The database checks the admin list and two-step sign-in.
export default function PlatformVisitorBlocking() {
  return <AppShell><div className="stack"><PlatformNav /><ShieldScreen scope="platform" /></div></AppShell>;
}

import { PlatformPage } from '@/components/admin/PlatformGate';
import ShieldScreen from '@/components/shield/ShieldScreen';

// Platform admins only: who can open ErpJoy at all (migration 8800). The database checks the admin list and two-step sign-in.
export default function PlatformVisitorBlocking() {
  return <PlatformPage><ShieldScreen scope="platform" /></PlatformPage>;
}

import AppShell from '@/components/AppShell';
import SecurityNav from '@/components/SecurityNav';
import ShieldScreen from '@/components/shield/ShieldScreen';

// A company's own visitor blocking: its shop, forms, booking, chat, landing pages and website (migration 8800)
export default function CompanyVisitorBlocking() {
  return <AppShell><div className="stack"><SecurityNav /><ShieldScreen scope="company" /></div></AppShell>;
}

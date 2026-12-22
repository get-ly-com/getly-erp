import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Planner', path: '/dashboard/social' },
  { name: 'Bulk', path: '/dashboard/social/bulk' },
  { name: 'Inbox', path: '/dashboard/social/inbox' },
  { name: 'Listening', path: '/dashboard/social/listening' },
  { name: 'Results', path: '/dashboard/social/results' },
  { name: 'Automation', path: '/dashboard/social/automation' },
  { name: 'Library', path: '/dashboard/social/library' },
  { name: 'Accounts', path: '/dashboard/social/accounts' },
  { name: 'Settings', path: '/dashboard/social/settings' }
];

export default function SocialNav() {
  const { pathname } = useRouter();
  return (
    <nav className="subnav" aria-label="Social sections">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={pathname === path ? 'active' : ''} aria-current={pathname === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}

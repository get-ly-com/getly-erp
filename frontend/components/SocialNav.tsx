import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Planner', path: '/saas/social' },
  { name: 'Inbox', path: '/saas/social/inbox' },
  { name: 'Listening', path: '/saas/social/listening' },
  { name: 'Results', path: '/saas/social/results' },
  { name: 'Library', path: '/saas/social/library' },
  { name: 'Accounts', path: '/saas/social/accounts' },
  { name: 'Settings', path: '/saas/social/settings' }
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

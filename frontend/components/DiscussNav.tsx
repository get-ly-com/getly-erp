import Link from 'next/link';
import { useRouter } from 'next/router';

// The main Team chat screen (channel list beside the conversation) has no sub-nav of its own.
// The side screens (Mentions, Search, People) show this one so you can get back to Channels.

export const SECTIONS = [
  { name: 'Channels', path: '/saas/discuss' },
  { name: 'Mentions', path: '/saas/discuss/mentions' },
  { name: 'Search messages', path: '/saas/discuss/search' },
  { name: 'People', path: '/saas/discuss/people' }
];

export default function DiscussNav() {
  const { pathname } = useRouter();
  return (
    <nav className="subnav">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={pathname === path ? 'active' : ''}>{name}</Link>
      ))}
    </nav>
  );
}

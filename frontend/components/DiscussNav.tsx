import Link from 'next/link';
import { useRouter } from 'next/router';

// The main Team chat screen (channel list beside the conversation) has no sub-nav of its own.
// The side screens (Mentions, Search, People) show this one so you can get back to Channels.

export const SECTIONS = [
  { name: 'Channels', path: '/dashboard/discuss' },
  { name: 'Mentions', path: '/dashboard/discuss/mentions' },
  { name: 'Search messages', path: '/dashboard/discuss/search' },
  { name: 'People', path: '/dashboard/discuss/people' }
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

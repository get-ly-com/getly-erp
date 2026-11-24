import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Dashboard', path: '/dashboard/engagement' },
  { name: 'Campaigns', path: '/dashboard/engagement/campaigns' },
  { name: 'Contacts', path: '/dashboard/engagement/contacts' },
  { name: 'Templates', path: '/dashboard/engagement/templates' },
  { name: 'Messages', path: '/dashboard/engagement/messages' },
  { name: 'Settings', path: '/dashboard/engagement/settings' }
];

export default function EngagementNav() {
  const { pathname } = useRouter();

  return (
    <div className="engagement-nav">
      <nav className="subnav">
        {SECTIONS.map(({ name, path }) => (
          <Link
            key={path}
            href={path}
            className={pathname === path ? 'active' : ''}
          >
            {name}
          </Link>
        ))}
      </nav>
    </div>
  );
}

import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Dashboard', path: '/saas/engagement' },
  { name: 'Campaigns', path: '/saas/engagement/campaigns' },
  { name: 'Contacts', path: '/saas/engagement/contacts' },
  { name: 'Templates', path: '/saas/engagement/templates' },
  { name: 'Messages', path: '/saas/engagement/messages' },
  { name: 'Settings', path: '/saas/engagement/settings' }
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

import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Trips', path: '/saas/travel' },
  { name: 'Travel policy', path: '/saas/travel/policy' },
  { name: 'Booking partner', path: '/saas/travel/booking' }
];

export default function TravelNav() {
  const { pathname } = useRouter();
  const current = pathname.startsWith('/saas/travel/trips/') ? '/saas/travel' : pathname;
  return (
    <nav className="subnav" aria-label="Travel">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''} aria-current={current === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}

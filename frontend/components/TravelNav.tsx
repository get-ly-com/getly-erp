import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Trips', path: '/dashboard/travel' },
  { name: 'Travel policy', path: '/dashboard/travel/policy' },
  { name: 'Booking partner', path: '/dashboard/travel/booking' }
];

export default function TravelNav() {
  const { pathname } = useRouter();
  const current = pathname.startsWith('/dashboard/travel/trips/') ? '/dashboard/travel' : pathname;
  return (
    <nav className="subnav" aria-label="Travel">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''} aria-current={current === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}

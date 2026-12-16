import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Pay bands', path: '/dashboard/compensation' },
  { name: 'Review cycles', path: '/dashboard/compensation/reviews' },
  { name: 'Equity', path: '/dashboard/compensation/equity' },
  { name: 'Benefits', path: '/dashboard/compensation/benefits' },
  { name: 'Enrolment', path: '/dashboard/compensation/enrolment' },
  { name: 'Total rewards', path: '/dashboard/compensation/total-rewards' },
  { name: 'Pay analytics', path: '/dashboard/compensation/analytics' },
  { name: 'Pay scenarios', path: '/dashboard/compensation/scenarios' }
];

export default function CompNav() {
  const { pathname } = useRouter();
  return (
    <nav className="subnav" aria-label="Compensation">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={pathname === path ? 'active' : ''} aria-current={pathname === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}

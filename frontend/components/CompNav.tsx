import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Pay bands', path: '/saas/compensation' },
  { name: 'Review cycles', path: '/saas/compensation/reviews' },
  { name: 'Equity', path: '/saas/compensation/equity' },
  { name: 'Benefits', path: '/saas/compensation/benefits' },
  { name: 'Enrolment', path: '/saas/compensation/enrolment' },
  { name: 'Total rewards', path: '/saas/compensation/total-rewards' }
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

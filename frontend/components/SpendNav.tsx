import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Cards', path: '/saas/spend' },
  { name: 'Transactions', path: '/saas/spend/transactions' },
  { name: 'Receipts', path: '/saas/spend/receipts' },
  { name: 'Advances', path: '/saas/spend/advances' },
  { name: 'Requests', path: '/saas/spend/requests' },
  { name: 'Card issuing', path: '/saas/spend/issuing' }
];

export default function SpendNav() {
  const { pathname } = useRouter();
  return (
    <nav className="subnav" aria-label="Spend">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={pathname === path ? 'active' : ''} aria-current={pathname === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}

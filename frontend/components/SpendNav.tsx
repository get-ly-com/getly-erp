import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Cards', path: '/dashboard/spend' },
  { name: 'Transactions', path: '/dashboard/spend/transactions' },
  { name: 'Receipts', path: '/dashboard/spend/receipts' },
  { name: 'Advances', path: '/dashboard/spend/advances' },
  { name: 'Requests', path: '/dashboard/spend/requests' },
  { name: 'Card issuing', path: '/dashboard/spend/issuing' }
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

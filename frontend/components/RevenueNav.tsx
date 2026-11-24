import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Contracts', path: '/dashboard/revenue' },
  { name: 'Waterfall', path: '/dashboard/revenue/waterfall' },
  { name: 'Orders', path: '/dashboard/revenue/orders' },
  { name: 'Fulfilment', path: '/dashboard/revenue/fulfilment' },
  { name: 'Returns', path: '/dashboard/revenue/returns' },
  { name: 'Selling prices', path: '/dashboard/revenue/selling-prices' },
  { name: 'Usage', path: '/dashboard/revenue/usage' }
];

export default function RevenueNav() {
  const { pathname } = useRouter();
  // A contract's own page belongs to the list
  const current = pathname.startsWith('/dashboard/revenue/contracts/') ? '/dashboard/revenue' : pathname;
  return (
    <nav className="subnav" aria-label="Revenue">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''} aria-current={current === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}

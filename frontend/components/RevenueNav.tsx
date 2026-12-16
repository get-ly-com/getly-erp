import Link from 'next/link';
import { useRouter } from 'next/router';
import { useWords } from '@/components/AppShell';
import { pluralize } from '@/lib/industry';

export const SECTIONS = [
  { name: 'Contracts', path: '/dashboard/revenue' },
  { name: 'Waterfall', path: '/dashboard/revenue/waterfall' },
  { name: 'Orders', path: '/dashboard/revenue/orders' },
  { name: 'Order desk', path: '/dashboard/revenue/order-desk' },
  { name: 'Order rules', path: '/dashboard/revenue/order-rules' },
  { name: 'Fulfilment', path: '/dashboard/revenue/fulfilment' },
  { name: 'Returns', path: '/dashboard/revenue/returns' },
  { name: 'Return desk', path: '/dashboard/revenue/return-desk' },
  { name: 'Selling prices', path: '/dashboard/revenue/selling-prices' },
  { name: 'Usage', path: '/dashboard/revenue/usage' }
];

export default function RevenueNav() {
  const { pathname } = useRouter();
  const words = useWords();
  // A contract's own page belongs to the list
  const current = pathname.startsWith('/dashboard/revenue/contracts/') ? '/dashboard/revenue' : pathname;
  const label = (name: string, path: string) => (path === '/dashboard/revenue/orders' ? pluralize(words.order) : name);
  return (
    <nav className="subnav" aria-label="Revenue">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''} aria-current={current === path ? 'page' : undefined}>{label(name, path)}</Link>
      ))}
    </nav>
  );
}

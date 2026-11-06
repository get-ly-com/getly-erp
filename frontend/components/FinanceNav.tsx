import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Trading desk', path: '/saas/finance' },
  { name: 'Portfolio', path: '/saas/finance/portfolio' },
  { name: 'Risk', path: '/saas/finance/risk' },
  { name: 'Treasury', path: '/saas/finance/treasury' },
  { name: 'Derivatives', path: '/saas/finance/derivatives' },
  { name: 'Fixed income', path: '/saas/finance/fixed-income' },
  { name: 'Attribution', path: '/saas/finance/attribution' }
];

export default function FinanceNav() {
  const { pathname } = useRouter();
  return (
    <nav className="subnav">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={pathname === path ? 'active' : ''}>{name}</Link>
      ))}
    </nav>
  );
}

import Link from 'next/link';
import { useRouter } from 'next/router';

// Grouped the way a finance team works: run the money day to day, invest what isn't needed,
// then check risk and how the investments did. Small businesses live in the first group;
// larger companies use all three.
export const GROUPS = [
  {
    name: 'Run',
    sections: [
      { name: 'Command centre', path: '/dashboard/finance' },
      { name: 'Cash and treasury', path: '/dashboard/finance/treasury' }
    ]
  },
  {
    name: 'Invest',
    sections: [
      { name: 'Portfolio', path: '/dashboard/finance/portfolio' },
      { name: 'Trading desk', path: '/dashboard/finance/desk' },
      { name: 'Fixed income', path: '/dashboard/finance/fixed-income' },
      { name: 'Derivatives', path: '/dashboard/finance/derivatives' }
    ]
  },
  {
    name: 'Control',
    sections: [
      { name: 'Risk', path: '/dashboard/finance/risk' },
      { name: 'Attribution', path: '/dashboard/finance/attribution' }
    ]
  }
];

export default function FinanceNav() {
  const { pathname } = useRouter();
  const current = GROUPS.find(({ sections }) => sections.some(({ path }) => path === pathname)) || GROUPS[0];

  return (
    <div>
      <nav className="subnav groups" aria-label="Finance areas">
        {GROUPS.map((group) => (
          <Link key={group.name} href={group.sections[0].path} className={group === current ? 'active' : ''}>{group.name}</Link>
        ))}
      </nav>
      <nav className="subnav" aria-label={current.name}>
        {current.sections.map(({ name, path }) => (
          <Link key={path} href={path} className={pathname === path ? 'active' : ''}>{name}</Link>
        ))}
      </nav>
    </div>
  );
}

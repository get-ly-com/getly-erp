import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Documents', path: '/dashboard/docs' },
  { name: 'Knowledge base', path: '/dashboard/docs/knowledge' },
  { name: 'Contracts', path: '/dashboard/docs/contracts' },
  { name: 'Renewals', path: '/dashboard/docs/contracts/renewals' },
  { name: 'Clauses and templates', path: '/dashboard/docs/contracts/templates' },
  { name: 'E-sign', path: '/dashboard/docs/sign' },
  { name: 'Requests', path: '/dashboard/docs/requests' },
  { name: 'Search everything', path: '/dashboard/docs/search' }
];

export default function DocsNav() {
  const { pathname } = useRouter();
  // A contract's own page belongs to the contracts list
  const current = pathname === '/dashboard/docs/contracts/[id]' ? '/dashboard/docs/contracts' : pathname;
  return (
    <nav className="subnav">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''}>{name}</Link>
      ))}
    </nav>
  );
}

import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Documents', path: '/saas/docs' },
  { name: 'Knowledge base', path: '/saas/docs/knowledge' },
  { name: 'Contracts', path: '/saas/docs/contracts' },
  { name: 'Renewals', path: '/saas/docs/contracts/renewals' },
  { name: 'Clauses and templates', path: '/saas/docs/contracts/templates' },
  { name: 'E-sign', path: '/saas/docs/sign' },
  { name: 'Requests', path: '/saas/docs/requests' }
];

export default function DocsNav() {
  const { pathname } = useRouter();
  // A contract's own page belongs to the contracts list
  const current = pathname === '/saas/docs/contracts/[id]' ? '/saas/docs/contracts' : pathname;
  return (
    <nav className="subnav">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''}>{name}</Link>
      ))}
    </nav>
  );
}

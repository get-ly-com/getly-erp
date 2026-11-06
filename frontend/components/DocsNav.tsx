import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Documents', path: '/saas/docs' },
  { name: 'Knowledge base', path: '/saas/docs/knowledge' },
  { name: 'E-sign', path: '/saas/docs/sign' },
  { name: 'Requests', path: '/saas/docs/requests' }
];

export default function DocsNav() {
  const { pathname } = useRouter();
  return (
    <nav className="subnav">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={pathname === path ? 'active' : ''}>{name}</Link>
      ))}
    </nav>
  );
}

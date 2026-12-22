import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

export const SECTIONS = [
  { name: 'Documents', path: '/dashboard/docs' },
  { name: 'Knowledge base', path: '/dashboard/docs/knowledge' },
  { name: 'Spreadsheets', path: '/dashboard/docs/sheets' },
  { name: 'Contracts', path: '/dashboard/docs/contracts' },
  { name: 'Renewals', path: '/dashboard/docs/contracts/renewals' },
  { name: 'Clauses and templates', path: '/dashboard/docs/contracts/templates' },
  { name: 'Import old contracts', path: '/dashboard/docs/contracts/import' },
  { name: 'Contract insights', path: '/dashboard/docs/contracts/insights' },
  { name: 'Compliance', path: '/dashboard/docs/contracts/compliance' },
  { name: 'E-sign', path: '/dashboard/docs/sign' },
  { name: 'Requests', path: '/dashboard/docs/requests' },
  { name: 'Controls', path: '/dashboard/docs/controls' },
  { name: 'Search everything', path: '/dashboard/docs/search' }
];

// SOPs and how-tos (migration 1632) sit next to the knowledge base. The tab shows only once the
// migration is in, so this bar is unchanged until then. Checked once per page load.
const SOPS = { name: 'SOPs and how-tos', path: '/dashboard/docs/sops' };
let sopsOn: Promise<boolean> | null = null;
const sopsEnabled = () => (sopsOn ||= rpc<boolean>('docs', 'sop_enabled').then((v) => v === true).catch(() => false));

export default function DocsNav() {
  const { pathname } = useRouter();
  const [withSops, setWithSops] = useState(pathname === SOPS.path);
  useEffect(() => {
    let live = true;
    sopsEnabled().then((on) => { if (live && on) setWithSops(true); });
    return () => { live = false; };
  }, []);
  // A contract's own page belongs to the contracts list
  const current = pathname === '/dashboard/docs/contracts/[id]' ? '/dashboard/docs/contracts' : pathname === '/dashboard/docs/sheets/[id]' ? '/dashboard/docs/sheets' : pathname;
  const sections = withSops ? [SECTIONS[0], SECTIONS[1], SOPS, ...SECTIONS.slice(2)] : SECTIONS;
  return (
    <nav className="subnav">
      {sections.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''}>{name}</Link>
      ))}
    </nav>
  );
}

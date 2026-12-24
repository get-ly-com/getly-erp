import Link from 'next/link';
import { useRouter } from 'next/router';
import { type MyRole, maySee } from '@/lib/adminTeam';
import { PLATFORM_SECTIONS } from '@/lib/platformAdmin';

export default function PlatformNav({ me }: { me: MyRole }) {
  const { pathname } = useRouter();

  return (
    <nav className="subnav" aria-label="Platform">
      {PLATFORM_SECTIONS.filter(({ needs }) => maySee(me, needs)).map(({ name, path }) => (
        <Link key={path} href={path} className={pathname === path ? 'active' : ''} aria-current={pathname === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}

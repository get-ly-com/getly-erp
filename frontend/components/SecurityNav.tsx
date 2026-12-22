import Link from 'next/link';
import { useRouter } from 'next/router';

// Links between the security screens
const LINKS = [
  { href: '/dashboard/security/score', label: 'Security score' },
  { href: '/dashboard/access', label: 'Roles and access' },
  { href: '/dashboard/security/signin-protection', label: 'Sign-in protection' },
  { href: '/dashboard/security/temporary-access', label: 'Temporary access' },
  { href: '/dashboard/security/visitor-blocking', label: 'Visitor blocking' },
  { href: '/dashboard/security/connected-apps', label: 'Connected apps' },
  { href: '/dashboard/security/permission-audit', label: 'Permission audit' },
  { href: '/dashboard/security/permissions', label: 'Permission levels' },
  { href: '/dashboard/security/audit-trail', label: 'Access decisions' },
  { href: '/dashboard/security/anomalies', label: 'Threat watch' },
  { href: '/dashboard/security/auto-response', label: 'Automatic responses' },
  { href: '/dashboard/security/encryption', label: 'Encryption' },
  { href: '/dashboard/security/secrets-vault', label: 'Secrets vault' },
  { href: '/dashboard/security/ai-guard', label: 'AI guard' },
  { href: '/dashboard/security/export-guard', label: 'Export guard' },
  { href: '/dashboard/security/log-stream', label: 'Send logs to your tools' }
];

export default function SecurityNav() {
  const { pathname } = useRouter();
  return (
    <nav aria-label="Security" className="pills" style={{ display: 'flex', flexWrap: 'wrap', gap: 8 }}>
      {LINKS.map((l) => (
        <Link key={l.href} href={l.href} className={`btn ${pathname === l.href ? 'primary' : 'ghost'}`} aria-current={pathname === l.href ? 'page' : undefined}>
          {l.label}
        </Link>
      ))}
    </nav>
  );
}

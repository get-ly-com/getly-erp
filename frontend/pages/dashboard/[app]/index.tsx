import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useRef } from 'react';

// Catch-all for /dashboard/<something> that is not a real product. Says what was asked for and offers the likely next steps.
const PLACES: [string, string, string][] = [
  ['/dashboard', 'Today', 'Your daily overview and what needs attention'],
  ['/dashboard/accounting', 'Accounting', 'Invoices, bills, bank and reports'],
  ['/dashboard/industries', 'Industries', 'Your industry template and work screens'],
  ['/dashboard/accounting/records', 'Industry records', 'Checklists, logs and signed records'],
];

export default function ComingSoon() {
  const router = useRouter();
  const app = typeof router.query.app === 'string' ? router.query.app : '';
  const heading = useRef<HTMLHeadingElement>(null);
  // Move focus to the heading so screen reader and keyboard users hear where they landed.
  useEffect(() => { heading.current?.focus(); }, []);

  return (
    <main className="auth stack">
      <p className="muted small">Error 404</p>
      <h1 ref={heading} tabIndex={-1}>Page not found</h1>
      <p>{app ? <>There is no page called <code>{app}</code>. It may have moved, or the link may be mistyped.</> : 'This page doesn’t exist. It may have moved, or the link may be mistyped.'}</p>
      <nav aria-label="Where to go instead">
        <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
          {PLACES.map(([href, label, line], i) => (
            <li key={href}>
              <Link href={href} className={i === 0 ? 'button primary' : 'button'} style={{ display: 'flex', flexDirection: 'column', alignItems: 'flex-start', minHeight: 44, width: '100%' }}>
                <strong>{label}</strong><span className="small" style={{ opacity: 0.85 }}>{line}</span>
              </Link>
            </li>
          ))}
        </ul>
      </nav>
      <p className="muted small">Or use the browser’s Back button to return to where you were.</p>
    </main>
  );
}

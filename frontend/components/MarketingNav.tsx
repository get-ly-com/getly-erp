import Link from 'next/link';
import { useRouter } from 'next/router';
import { useWords } from '@/components/AppShell';
import m from '@/styles/marketing.module.css';

// Marketing: email and WhatsApp campaigns, landing pages, attribution and the customer portal.
// lib/nav.ts can list SECTIONS like any other product.
export const SECTIONS = [
  { name: 'Campaigns', path: '/dashboard/marketing' },
  { name: 'Emails', path: '/dashboard/marketing/email-builder' },
  { name: 'Email topics', path: '/dashboard/marketing/topics' },
  { name: 'WhatsApp', path: '/dashboard/marketing/whatsapp' },
  { name: 'SMS', path: '/dashboard/marketing/sms' },
  { name: 'MMS', path: '/dashboard/marketing/mms' },
  { name: 'Push', path: '/dashboard/marketing/push' },
  { name: 'Landing pages', path: '/dashboard/marketing/pages' },
  { name: 'Events', path: '/dashboard/marketing/events' },
  { name: 'Blog', path: '/dashboard/marketing/blog' },
  { name: 'Refer a friend', path: '/dashboard/marketing/referrals' },
  { name: 'Journeys', path: '/dashboard/marketing/journeys' },
  { name: 'Behaviour', path: '/dashboard/marketing/behaviour' },
  { name: 'Personalize', path: '/dashboard/marketing/personalize' },
  { name: 'Content', path: '/dashboard/marketing/content' },
  { name: 'Performance', path: '/dashboard/marketing/performance' },
  { name: 'Reports', path: '/dashboard/marketing/reports-builder' },
  { name: 'Attribution', path: '/dashboard/marketing/attribution' },
  { name: 'Budgets', path: '/dashboard/marketing/budgets' },
  { name: 'Lead hand-off', path: '/dashboard/marketing/lead-handoff' },
  { name: 'Contact limits', path: '/dashboard/marketing/contact-limits' },
  { name: 'Calendar', path: '/dashboard/marketing/calendar' },
  { name: 'Approvals', path: '/dashboard/marketing/approvals' },
  { name: 'Smart audiences', path: '/dashboard/marketing/smart-audiences' },
  { name: 'People', path: '/dashboard/marketing/people' },
  { name: 'Partner kits', path: '/dashboard/marketing/partner-kits' },
  { name: 'Short links', path: '/dashboard/marketing/links' },
  { name: 'Campaign advisor', path: '/dashboard/marketing/advisor' },
  { name: 'Unsubscribes', path: '/dashboard/marketing/audience' },
  { name: 'Customer portal', path: '/dashboard/marketing/portal' },
  { name: 'Portal look', path: '/dashboard/marketing/portal-look' },
  { name: 'Portal links', path: '/dashboard/marketing/portal-links' },
  { name: 'Portal report', path: '/dashboard/portal' },
  { name: 'Portal help articles', path: '/dashboard/portal/help' },
  { name: 'Portal questions', path: '/dashboard/portal/questions' },
  { name: 'Portal feedback', path: '/dashboard/portal/feedback' },
  { name: 'Settings', path: '/dashboard/marketing/settings' }
];

// On phones the nav scrolls sideways; keep the current section in view without moving the page.
const centre = (el: HTMLAnchorElement | null) => {
  const bar = el?.parentElement;
  if (el && bar && bar.scrollWidth > bar.clientWidth) bar.scrollLeft = el.offsetLeft - (bar.clientWidth - el.offsetWidth) / 2;
};

export default function MarketingNav() {
  const { pathname } = useRouter();
  const words = useWords();
  const active = (path: string) =>
    pathname === path
    || (path === '/dashboard/marketing' && pathname.startsWith('/dashboard/marketing/campaign'))
    || (path === '/dashboard/marketing/pages' && pathname.startsWith('/dashboard/marketing/page/'))
    || (path === '/dashboard/marketing/whatsapp' && pathname.startsWith('/dashboard/marketing/whatsapp/'));
  const label = (name: string, path: string) => (path === '/dashboard/marketing/portal' ? `${words.customer} portal` : name);
  return (
    <nav className={`subnav ${m.nav}`} aria-label="Marketing sections">
      {SECTIONS.map(({ name, path }) => {
        const on = active(path);
        return (
          <Link key={path} href={path} className={on ? 'active' : ''} aria-current={on ? 'page' : undefined}
            ref={on ? centre : undefined}>
            {label(name, path)}
          </Link>
        );
      })}
    </nav>
  );
}

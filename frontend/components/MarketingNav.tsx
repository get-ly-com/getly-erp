import Link from 'next/link';
import { useRouter } from 'next/router';
import m from '@/styles/marketing.module.css';

// Marketing: email and WhatsApp campaigns, landing pages, attribution and the customer portal.
// lib/nav.ts can list SECTIONS like any other product.
export const SECTIONS = [
  { name: 'Campaigns', path: '/saas/marketing' },
  { name: 'Emails', path: '/saas/marketing/email-builder' },
  { name: 'Email topics', path: '/saas/marketing/topics' },
  { name: 'WhatsApp', path: '/saas/marketing/whatsapp' },
  { name: 'SMS', path: '/saas/marketing/sms' },
  { name: 'MMS', path: '/saas/marketing/mms' },
  { name: 'Push', path: '/saas/marketing/push' },
  { name: 'Landing pages', path: '/saas/marketing/pages' },
  { name: 'Events', path: '/saas/marketing/events' },
  { name: 'Blog', path: '/saas/marketing/blog' },
  { name: 'Refer a friend', path: '/saas/marketing/referrals' },
  { name: 'Journeys', path: '/saas/marketing/journeys' },
  { name: 'Behaviour', path: '/saas/marketing/behaviour' },
  { name: 'Personalize', path: '/saas/marketing/personalize' },
  { name: 'Content', path: '/saas/marketing/content' },
  { name: 'Performance', path: '/saas/marketing/performance' },
  { name: 'Reports', path: '/saas/marketing/reports-builder' },
  { name: 'Attribution', path: '/saas/marketing/attribution' },
  { name: 'Unsubscribes', path: '/saas/marketing/audience' },
  { name: 'Customer portal', path: '/saas/marketing/portal' },
  { name: 'Settings', path: '/saas/marketing/settings' }
];

// On phones the nav scrolls sideways; keep the current section in view without moving the page.
const centre = (el: HTMLAnchorElement | null) => {
  const bar = el?.parentElement;
  if (el && bar && bar.scrollWidth > bar.clientWidth) bar.scrollLeft = el.offsetLeft - (bar.clientWidth - el.offsetWidth) / 2;
};

export default function MarketingNav() {
  const { pathname } = useRouter();
  const active = (path: string) =>
    pathname === path
    || (path === '/saas/marketing' && pathname.startsWith('/saas/marketing/campaign'))
    || (path === '/saas/marketing/pages' && pathname.startsWith('/saas/marketing/page/'))
    || (path === '/saas/marketing/whatsapp' && pathname.startsWith('/saas/marketing/whatsapp/'));
  return (
    <nav className={`subnav ${m.nav}`} aria-label="Marketing sections">
      {SECTIONS.map(({ name, path }) => {
        const on = active(path);
        return (
          <Link key={path} href={path} className={on ? 'active' : ''} aria-current={on ? 'page' : undefined}
            ref={on ? centre : undefined}>
            {name}
          </Link>
        );
      })}
    </nav>
  );
}

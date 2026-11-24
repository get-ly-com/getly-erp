import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useRef } from 'react';
import { currentTenantId } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';

// Shared bits for the WhatsApp campaign pages under /dashboard/marketing/whatsapp

const TABS = [
  { name: 'Campaigns', path: '/dashboard/marketing/whatsapp' },
  { name: 'Templates', path: '/dashboard/marketing/whatsapp/templates' },
  { name: 'Consent', path: '/dashboard/marketing/whatsapp/consent' },
  { name: 'Connection', path: '/dashboard/marketing/whatsapp/settings' }
];

export function WhatsAppTabs() {
  const { pathname } = useRouter();
  const active = (p: string) => pathname === p || (p === '/dashboard/marketing/whatsapp' && pathname === '/dashboard/marketing/whatsapp/[id]');
  return (
    <nav className="subnav" aria-label="WhatsApp">
      {TABS.map((t) => (
        <Link key={t.path} href={t.path} className={active(t.path) ? 'active' : ''}>{t.name}</Link>
      ))}
    </nav>
  );
}

export const MESSAGE_STATUS: Record<string, { label: string; badge: string }> = {
  queued: { label: 'Waiting', badge: 'waiting' },
  sending: { label: 'Sending', badge: 'pending' },
  sent: { label: 'Sent', badge: 'sent' },
  delivered: { label: 'Delivered', badge: 'delivered' },
  read: { label: 'Read', badge: 'done' },
  failed: { label: 'Failed', badge: 'failed' },
  skipped: { label: 'Skipped', badge: 'cancelled' }
};

export const CAMPAIGN_STATUS: Record<string, { label: string; badge: string }> = {
  draft: { label: 'Draft', badge: 'draft' },
  sending: { label: 'Sending', badge: 'pending' },
  sent: { label: 'Sent', badge: 'paid' }
};

export const money = (value: number | string | null | undefined, currency: string) => {
  try {
    return new Intl.NumberFormat(undefined, { style: 'currency', currency, maximumFractionDigits: 4 }).format(Number(value || 0));
  } catch {
    return `${Number(value || 0).toFixed(2)} ${currency}`;
  }
};

export const whenText = (value?: string | null) =>
  value ? new Date(value).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }) : '-';

// Asks our server to send the next batch for this company
export async function sendBatch(): Promise<{ sent: number; failed: number }> {
  const [{ data: session }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const response = await fetch('/api/whatsapp/send', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session.session?.access_token || ''}` },
    body: JSON.stringify({ tenant })
  });
  const json = await response.json().catch(() => null);
  if (!response.ok) throw new Error(json?.error || 'Sending didn’t start. Please try again.');
  return json;
}

// While a page is open and something is waiting, send a batch every few seconds.
// pg_cron also does this every minute, so closing the page doesn't stop a campaign.
export function useSendWhileOpen(active: boolean, after: () => void) {
  const busy = useRef(false);
  const afterRef = useRef(after);
  afterRef.current = after;
  useEffect(() => {
    if (!active) return undefined;
    let stopped = false;
    const tick = async () => {
      if (busy.current || stopped) return;
      busy.current = true;
      try { await sendBatch(); } catch { /* the minute job picks it up */ }
      busy.current = false;
      if (!stopped) afterRef.current();
    };
    tick();
    const timer = setInterval(tick, 8000);
    return () => { stopped = true; clearInterval(timer); };
  }, [active]);
}

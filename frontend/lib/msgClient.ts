// Browser side: nudge the messaging hub so SMS and WhatsApp messages queued by this screen go out now
// instead of waiting for the next minute's pg_cron run. Safe to call often; it never throws.
import { currentTenantId } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';

export async function pushMessages(): Promise<{ sent: number; failed: number } | null> {
  try {
    const [{ data: session }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
    const response = await fetch('/api/messages/send', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session.session?.access_token || ''}` },
      body: JSON.stringify({ tenant })
    });
    if (!response.ok) return null;
    return (await response.json()) as { sent: number; failed: number };
  } catch {
    return null;
  }
}

export const CHANNEL_LABELS: Record<string, string> = { sms: 'SMS', whatsapp: 'WhatsApp', email: 'Email', in_app: 'In the app' };
export const OUTBOX_STATUS: Record<string, string> = {
  queued: 'Waiting', sending: 'Sending', sent: 'Sent', delivered: 'Delivered', failed: 'Didn’t send', skipped: 'Not sent'
};

// "1440" → "1 day after", "0" → "Right away"
export function delayLabel(minutes: number): string {
  if (!minutes) return 'Right away';
  if (minutes % 1440 === 0) { const d = minutes / 1440; return `${d} ${d === 1 ? 'day' : 'days'} after`; }
  if (minutes % 60 === 0) { const h = minutes / 60; return `${h} ${h === 1 ? 'hour' : 'hours'} after`; }
  return `${minutes} min after`;
}

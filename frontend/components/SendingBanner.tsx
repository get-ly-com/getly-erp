import { useEffect, useState } from 'react';
import { rpcMaybe } from '@/lib/db';
import { SendingStatus, sendingMessage } from '@/lib/abuseShield';

// Tells a company that its email is waiting, and why. Shows nothing on a normal day.
export default function SendingBanner({ tenantId }: { tenantId: string }) {
  const [status, setStatus] = useState<SendingStatus | null>(null);
  useEffect(() => {
    let live = true;
    rpcMaybe<SendingStatus>('public', 'sending_status', { p_tenant: tenantId }, false)
      .then((s) => { if (live) setStatus(s); }, () => { if (live) setStatus(null); });   // a failed check must not show a false alarm
    return () => { live = false; };
  }, [tenantId]);
  const message = sendingMessage(status);
  if (!message) return null;
  return (
    <div role="status" style={{ background: 'var(--warn-soft)', color: 'var(--text)', padding: '10px 12px', borderRadius: 'var(--r-md)', marginBottom: 12 }}>
      <strong>{message.title}.</strong> {message.text}
    </div>
  );
}

import { useOffline } from '@/lib/offline';

// Shown on screens that work with no signal: says when you're offline and what is waiting to send
export default function OfflineBar({ saved }: { saved?: number | null }) {
  const { online, pending, flush } = useOffline();
  if (online && !pending.length) return null;
  const waiting = pending.length;
  const when = saved ? new Date(saved).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' }) : '';
  return (
    <p className="notice" role="status" style={{ display: 'flex', gap: 12, alignItems: 'center', flexWrap: 'wrap' }}>
      <span style={{ flex: 1, minWidth: 200 }}>
        {online ? 'Back online. ' : 'You’re offline. '}
        {waiting ? `${waiting} ${waiting === 1 ? 'update is' : 'updates are'} saved on this device and ${online ? 'sending now' : 'will send when you’re back online'}.` : 'You can still clock in and update your jobs.'}
        {!online && when ? ` Showing what was here at ${when}.` : ''}
      </span>
      {online && waiting > 0 && <button className="small always" onClick={() => flush()}>Send now</button>}
    </p>
  );
}

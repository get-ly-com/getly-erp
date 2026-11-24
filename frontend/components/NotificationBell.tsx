import { useRouter } from 'next/router';
import { useEffect, useRef, useState } from 'react';
import Icon from '@/components/Icon';
import { CRM_SAVED, api, formatDate } from '@/lib/api';

const CHECK_EVERY = 60 * 1000;

type Alerts = { unread: number; items: any[] };

// The bell is drawn again on every page, so the last list is kept here. A page change shows it
// at once and only asks again when it is older than a check interval. The shell seeds it from
// its boot call, so the first page asks nothing extra either.
let kept: { at: number; data: Alerts } | null = null;
const shown = new Set<(data: Alerts) => void>();

export const seedAlerts = (data: any) => {
  if (!data || typeof data.unread !== 'number' || !Array.isArray(data.items)) return;
  kept = { at: Date.now(), data };
  shown.forEach((show) => show(data));
};

let asking: Promise<void> | null = null;
const fetchAlerts = () => {
  if (!asking) {
    asking = api.get('/api/crm/notifications').then(seedAlerts).catch(() => undefined).finally(() => { asking = null; });
  }
  return asking;
};

export default function NotificationBell() {
  const router = useRouter();
  const box = useRef<HTMLDivElement>(null);
  const [data, setData] = useState<Alerts>(() => kept?.data || { unread: 0, items: [] });
  const [open, setOpen] = useState(false);

  // A failed check just leaves the last list showing
  const load = () => { fetchAlerts(); };

  useEffect(() => {
    shown.add(setData);
    if (kept) setData(kept.data);
    // Nothing kept yet, or it is stale: ask once the page has drawn
    let idle: any;
    if (!kept || Date.now() - kept.at > CHECK_EVERY) {
      const later = (window as any).requestIdleCallback || ((fn: () => void) => setTimeout(fn, 1500));
      idle = later(load);
    }
    const timer = setInterval(() => {
      if (!document.hidden) load();
    }, CHECK_EVERY);
    // A CRM save can set off a rule, so check straight away too
    window.addEventListener(CRM_SAVED, load);
    return () => {
      shown.delete(setData);
      if (idle && (window as any).cancelIdleCallback) (window as any).cancelIdleCallback(idle);
      clearInterval(timer);
      window.removeEventListener(CRM_SAVED, load);
    };
  }, []);

  useEffect(() => {
    if (!open) return;
    const close = (event: MouseEvent) => {
      if (!box.current?.contains(event.target as Node)) setOpen(false);
    };
    document.addEventListener('click', close);
    return () => document.removeEventListener('click', close);
  }, [open]);

  // Saving sends CRM_SAVED, which reloads the list
  const markRead = (ids: string[] | null) => api.post('/api/crm/notifications/read', { ids }).catch(() => undefined);

  const choose = async (item: any) => {
    setOpen(false);
    if (!item.read_at) await markRead([item.id]);
    if (item.link) router.push(item.link);
  };

  return (
    <div className="bell" ref={box}>
      <button
        type="button"
        className="icon-button always"
        aria-label={data.unread > 0 ? `Alerts, ${data.unread} unread` : 'Alerts'}
        aria-expanded={open}
        title="Alerts"
        onClick={() => setOpen(!open)}
      >
        <Icon name="bell" />
        {data.unread > 0 && <span className="bell-count">{data.unread > 99 ? '99+' : data.unread}</span>}
      </button>
      {open && (
        <div className="bell-menu">
          <div className="bell-head">
            <strong>Alerts</strong>
            {data.unread > 0 && <button className="link always" onClick={() => markRead(null)}>Mark all read</button>}
          </div>
          {data.items.length === 0 && <p className="empty">You&apos;re all caught up. New alerts show up here.</p>}
          {data.items.map((item) => (
            <button key={item.id} className={`bell-item always ${item.read_at ? '' : 'unread'}`} onClick={() => choose(item)}>
              {item.title}
              <small>{[item.body, formatDate(item.created_at)].filter(Boolean).join(' · ')}</small>
            </button>
          ))}
          <div className="bell-head">
            <button className="link always" onClick={() => { setOpen(false); router.push('/dashboard/setup/notifications'); }}>Notification settings</button>
          </div>
        </div>
      )}
    </div>
  );
}

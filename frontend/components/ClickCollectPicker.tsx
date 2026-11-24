// Click and collect on the web shop checkout (migration 855): pick a store and, if the store uses them, a collection time.
export type CollectStore = {
  id: string; name: string; address: string | null; phone: string | null; timezone: string;
  hours: Record<string, { open: string; close: string } | null>; prep_minutes: number; slot_minutes: number;
  slots: { start: string; end: string; full: boolean }[];
};
export type CollectOptions = { enabled: boolean; stores?: CollectStore[] };

const DAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];

export function hoursText(hours: CollectStore['hours'] | null | undefined) {
  if (!hours) return '';
  const parts: string[] = [];
  for (let d = 1; d <= 7; d += 1) {
    const h = hours[String(d % 7)];
    if (h) parts.push(`${DAYS[d % 7]} ${h.open}-${h.close}`);
  }
  return parts.length ? parts.join(', ') : '';
}

export function prepText(minutes: number) {
  if (!minutes) return 'Ready soon after you order';
  if (minutes < 60) return `Ready in about ${minutes} minutes`;
  if (minutes < 1440) return `Ready in about ${Math.round(minutes / 60)} ${Math.round(minutes / 60) === 1 ? 'hour' : 'hours'}`;
  return `Ready in about ${Math.round(minutes / 1440)} ${Math.round(minutes / 1440) === 1 ? 'day' : 'days'}`;
}

export function slotLabel(start: string, end: string | null | undefined, timeZone?: string) {
  try {
    const day = new Intl.DateTimeFormat(undefined, { weekday: 'short', day: 'numeric', month: 'short', timeZone }).format(new Date(start));
    const t = (v: string) => new Intl.DateTimeFormat(undefined, { hour: '2-digit', minute: '2-digit', timeZone }).format(new Date(v));
    return `${day}, ${t(start)}${end ? `-${t(end)}` : ''}`;
  } catch {
    return new Date(start).toLocaleString();
  }
}

export default function ClickCollectPicker({ options, store, slot, onChange }: {
  options: CollectOptions; store: string; slot: string; onChange: (store: string, slot: string) => void;
}) {
  const stores = options.stores || [];
  const picked = stores.find((x) => x.id === store);
  return (
    <div className="form-grid" style={{ marginBottom: 12 }}>
      <label style={{ gridColumn: '1 / -1' }}>Collect from
        <select required value={store} onChange={(e) => onChange(e.target.value, '')}>
          <option value="">Choose a store</option>
          {stores.map((x) => <option key={x.id} value={x.id}>{x.name}{x.address ? `, ${x.address}` : ''}</option>)}
        </select>
      </label>
      {picked && (
        <>
          <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>
            {prepText(picked.prep_minutes)}. {hoursText(picked.hours) && <>Open {hoursText(picked.hours)}.</>} We message you with a pickup code when it is ready.
          </p>
          {picked.slot_minutes > 0 && (
            <label style={{ gridColumn: '1 / -1' }}>Collection time
              <select value={slot} onChange={(e) => onChange(store, e.target.value)}>
                <option value="">Any time once it is ready</option>
                {picked.slots.map((x) => (
                  <option key={x.start} value={x.start} disabled={x.full}>{slotLabel(x.start, x.end, picked.timezone)}{x.full ? ' (full)' : ''}</option>
                ))}
              </select>
            </label>
          )}
        </>
      )}
    </div>
  );
}

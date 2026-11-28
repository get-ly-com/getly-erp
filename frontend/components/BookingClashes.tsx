// Bookings that need moving (migration 1588): upcoming bookings whose team member is now off, on leave,
// busy in their own calendar, or has left, with the next free times to move them to. Rules only, no AI.
// Shows nothing when there are no clashes or the function is not there yet.
import { useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import { dayLabel } from '@/components/SchedulerNav';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/scheduler.module.css';

type Slot = { date: string; time: string; staff_id: string; staff_name: string; same_person: boolean };
type Clash = { booking: any; reason: string; suggestions: Slot[]; suggested: boolean };
type Result = { can_edit: boolean; days: number; total: number; clashes: Clash[] };

// refreshKey: anything that changes after a booking is saved, so the list follows the page
export default function BookingClashes({ refreshKey, onOpen, onMoved }: { refreshKey: unknown; onOpen: (booking: any) => void; onMoved?: () => void }) {
  const [result, setResult] = useState<Result | null>(null);
  const [showAll, setShowAll] = useState(false);
  const { busy, run } = useSubmit();

  const load = () => rpc<Result>('scheduler', 'booking_clashes', { p_days: 30 })
    .then(setResult)
    .catch(() => setResult(null));

  useEffect(() => { load(); }, [refreshKey]);

  if (!result || !result.clashes.length) return null;

  const move = (clash: Clash, slot: Slot) => run(async () => {
    try {
      await api.post(`/api/scheduler/bookings/${clash.booking.id}/reschedule`, { date: slot.date, time: slot.time, staff_id: slot.staff_id });
      toast.success(`Moved to ${dayLabel(slot.date)} ${slot.time}`, { detail: `${clash.booking.customer_name} with ${slot.staff_name}` });
      await load();
      onMoved?.();
    } catch (err: any) {
      toast.error('Could not move the booking', { detail: err.message });
      await load();
    }
  });

  const shown = showAll ? result.clashes : result.clashes.slice(0, 5);
  const count = result.total;

  return (
    <section className={`${s.attention} ${s.danger}`} aria-labelledby="sched-clashes">
      <h2 id="sched-clashes"><Icon name="warn" size={16} />Bookings that need moving</h2>
      <p>
        {count === 1 ? '1 booking' : `${count} bookings`} in the next {result.days} days {count === 1 ? 'is' : 'are'} with someone who can no longer take {count === 1 ? 'it' : 'them'}.
        {result.can_edit ? ' Pick a new time below, or open the booking to choose another.' : ''}
      </p>
      <ul style={{ listStyle: 'none', paddingLeft: 0, gap: 10 }}>
        {shown.map((clash) => {
          const b = clash.booking;
          return (
            <li key={b.id} style={{ display: 'grid', gap: 4 }}>
              <span>
                <button type="button" className="link" onClick={() => onOpen({ ...b, kind: 'booking' })}>
                  {b.customer_name}, {dayLabel(b.local_date)} {b.start_time}
                </button>{' '}
                <span className="muted small">{b.service_name} with {b.staff_name}. {clash.reason}.</span>
              </span>
              {result.can_edit && clash.suggested && (
                clash.suggestions.length ? (
                  <span style={{ display: 'flex', flexWrap: 'wrap', gap: 6, alignItems: 'center' }}>
                    <span className="muted small">Move to:</span>
                    {clash.suggestions.map((slot) => (
                      <button key={`${slot.date}-${slot.time}-${slot.staff_id}`} type="button" className="small" disabled={busy}
                        onClick={() => move(clash, slot)}>
                        {dayLabel(slot.date)} {slot.time}{slot.same_person ? '' : ` with ${slot.staff_name}`}
                      </button>
                    ))}
                  </span>
                ) : <span className="muted small">No free time in the next two weeks. Open the booking to pick another day or cancel it.</span>
              )}
            </li>
          );
        })}
      </ul>
      {result.clashes.length > 5 && (
        <p><button type="button" className="link" onClick={() => setShowAll(!showAll)}>{showAll ? 'Show fewer' : `Show all ${result.clashes.length}`}</button></p>
      )}
      {count > result.clashes.length && <p className="muted small">Showing the first {result.clashes.length}. Move these and the rest will appear.</p>}
    </section>
  );
}

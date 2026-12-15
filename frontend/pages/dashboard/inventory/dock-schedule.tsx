import { useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav from '@/components/InventoryNav';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

// "Loading bay bookings": give each truck a bay that suits it, with no two trucks in one bay at once.
// POST /api/inventory/warehouse/dock-schedule/plan (nothing is saved)

type Door = { id: string; types: string };
type Booking = { id: string; trailer_type: string; start: string; end: string; door_preference: string };

const REASONS: Record<string, string> = {
  no_compatible_door: 'No bay takes this kind of truck',
  all_doors_busy: 'Every suitable bay is busy then'
};

const blankBooking = (): Booking => ({ id: '', trailer_type: '', start: '', end: '', door_preference: '' });
const when = (value: string) => (value ? new Date(value).toLocaleString() : '—');
const iso = (local: string) => (local ? new Date(local).toISOString() : '');

export default function DockSchedule() {
  return <AppShell><DockApp /></AppShell>;
}

function DockApp() {
  const [doors, setDoors] = useState<Door[]>([{ id: 'Bay 1', types: 'box, curtain' }]);
  const [bookings, setBookings] = useState<Booking[]>([blankBooking()]);
  const [plan, setPlan] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const setDoor = (i: number, patch: Partial<Door>) => { setDoors(doors.map((row, j) => (j === i ? { ...row, ...patch } : row))); setPlan(null); };
  const setBooking = (i: number, patch: Partial<Booking>) => { setBookings(bookings.map((row, j) => (j === i ? { ...row, ...patch } : row))); setPlan(null); };
  const doorIds = doors.map((door) => door.id.trim()).filter(Boolean);

  const planIt = () => run(async () => {
    try {
      setPlan(await api.post('/api/inventory/warehouse/dock-schedule/plan', {
        doors: doors.filter((row) => row.id.trim()).map((row) => ({ id: row.id.trim(), types: row.types.split(',').map((t) => t.trim()).filter(Boolean) })),
        bookings: bookings.filter((row) => row.id.trim()).map((row) => ({
          id: row.id.trim(),
          trailer_type: row.trailer_type.trim(),
          start: iso(row.start),
          end: iso(row.end),
          ...(row.door_preference ? { door_preference: row.door_preference } : {})
        }))
      }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <div className="stack">
      <PageHead title="Loading bay bookings" line="Give each truck a loading bay that suits it, without two trucks in the same bay at the same time." />
      <InventoryNav />
      {error && <ErrorNotice message={error} />}

      <div className="card stack">
        <h2>Loading bays</h2>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Bay</th><th>Truck types it takes (comma separated)</th><th /></tr></thead>
            <tbody>
              {doors.map((row, i) => (
                <tr key={i}>
                  <td><input aria-label="Bay" value={row.id} onChange={(e) => setDoor(i, { id: e.target.value })} /></td>
                  <td><input aria-label="Truck types" value={row.types} placeholder="box, curtain, reefer" onChange={(e) => setDoor(i, { types: e.target.value })} /></td>
                  <td><button type="button" className="small ghost" disabled={doors.length === 1} onClick={() => { setDoors(doors.filter((_, j) => j !== i)); setPlan(null); }}>Remove</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div><button type="button" className="small" onClick={() => setDoors([...doors, { id: `Bay ${doors.length + 1}`, types: '' }])}>Add a bay</button></div>

        <h2>Truck bookings</h2>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Booking</th><th>Truck type</th><th>From</th><th>To</th><th>Preferred bay</th><th /></tr></thead>
            <tbody>
              {bookings.map((row, i) => (
                <tr key={i}>
                  <td><input aria-label="Booking" value={row.id} placeholder="ACME delivery" onChange={(e) => setBooking(i, { id: e.target.value })} /></td>
                  <td><input aria-label="Truck type" value={row.trailer_type} placeholder="box" onChange={(e) => setBooking(i, { trailer_type: e.target.value })} /></td>
                  <td><input aria-label="From" type="datetime-local" value={row.start} onChange={(e) => setBooking(i, { start: e.target.value })} /></td>
                  <td><input aria-label="To" type="datetime-local" value={row.end} onChange={(e) => setBooking(i, { end: e.target.value })} /></td>
                  <td>
                    <select aria-label="Preferred bay" value={row.door_preference} onChange={(e) => setBooking(i, { door_preference: e.target.value })}>
                      <option value="">Any</option>
                      {doorIds.map((id) => <option key={id} value={id}>{id}</option>)}
                    </select>
                  </td>
                  <td><button type="button" className="small ghost" disabled={bookings.length === 1} onClick={() => { setBookings(bookings.filter((_, j) => j !== i)); setPlan(null); }}>Remove</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div className="form-actions">
          <button type="button" className="small" onClick={() => setBookings([...bookings, blankBooking()])}>Add a booking</button>
          <button type="button" className="primary" disabled={busy || !doorIds.length || !bookings.some((r) => r.id.trim() && r.start && r.end)} onClick={planIt}>Plan bays</button>
        </div>
      </div>

      {plan && (
        <div className="card stack" aria-live="polite">
          <h2>Bay plan</h2>
          {plan.placements.length === 0 ? (
            <EmptyState compact icon="clock" title="No bookings placed" line="Check the truck types each bay takes." />
          ) : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Booking</th><th>Bay</th><th>From</th><th>To</th></tr></thead>
                <tbody>{plan.placements.map((row: any) => <tr key={row.booking_id}><td>{row.booking_id}</td><td>{row.door_id}</td><td>{when(row.start)}</td><td>{when(row.end)}</td></tr>)}</tbody>
              </table>
            </div>
          )}
          {plan.unplaced.length > 0 && (
            <>
              <h3>Could not book</h3>
              <ul>
                {plan.unplaced.map((row: any) => (
                  <li key={row.booking_id}>
                    {row.booking_id}: {REASONS[row.reason] || row.reason}
                    {row.nearest_conflict && <span className="muted"> (clashes with {row.nearest_conflict.booking_id} in {row.nearest_conflict.door_id}, {when(row.nearest_conflict.start)})</span>}
                  </li>
                ))}
              </ul>
            </>
          )}
          <p className="muted small">This plan is not saved.</p>
        </div>
      )}
    </div>
  );
}

import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import ManufacturingNav from '@/components/ManufacturingNav';
import { SkeletonStats } from '@/components/Skeleton';
import { rpc } from '@/lib/db';

type WorkCentre = { id: string; name: string; capacity_hours: number; hours_booked: number; hours_available: number; orders: number };
type Overview = { work_centres: WorkCentre[] };

export default function CapacityBoardPage() {
  return <AppShell><CapacityBoard /></AppShell>;
}

function CapacityBoard() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    (async () => {
      try {
        const d = await rpc<Overview>('mfg', 'routings_overview', {});
        setData(d);
      } catch (err: any) {
        setError(err.message);
      }
    })();
  }, []);

  if (!data) return <div className="stack"><ManufacturingNav /><SkeletonStats count={3} /></div>;

  const centres = data.work_centres || [];
  const totalCapacity = centres.reduce((s, c) => s + c.capacity_hours, 0);
  const totalBooked = centres.reduce((s, c) => s + c.hours_booked, 0);
  const totalAvailable = centres.reduce((s, c) => s + c.hours_available, 0);
  const utilizationPct = totalCapacity > 0 ? Math.round((100 * totalBooked) / totalCapacity) : 0;

  return (
    <div className="stack">
      <ManufacturingNav />
      <div className="page-head">
        <h1>Capacity board</h1>
        <p className="muted">Work centre utilisation. Routings define the hours needed; production orders book the capacity.</p>
      </div>
      <ErrorNotice message={error} />

      <div className="row" style={{ gap: 12 }}>
        <div className="card stat">
          <div className="value">{utilizationPct}%</div>
          <div className="label">Average utilisation</div>
        </div>
        <div className="card stat">
          <div className="value">{Math.round(totalBooked)}</div>
          <div className="label">Hours booked</div>
        </div>
        <div className="card stat">
          <div className="value">{Math.round(totalAvailable)}</div>
          <div className="label">Hours available</div>
        </div>
      </div>

      <div className="card">
        <h2 style={{ marginTop: 0 }}>Work centres</h2>
        {centres.length === 0 ? (
          <p className="muted">No work centres. <a href="/dashboard/manufacturing/work-centres">Add work centres first</a>, then define routings.</p>
        ) : (
          <div className="table-wrap"><table>
            <thead><tr><th>Work centre</th><th className="num">Capacity</th><th className="num">Booked</th><th className="num">Available</th><th className="num">Utilisation</th><th className="num">Active orders</th></tr></thead>
            <tbody>{centres.map((c) => {
              const util = c.capacity_hours > 0 ? Math.round((100 * c.hours_booked) / c.capacity_hours) : 0;
              const bar = <div style={{ background: util > 90 ? '#dc2626' : util > 70 ? '#ea580c' : '#059669', height: 4, borderRadius: 2, marginTop: 4, width: `${Math.min(util, 100)}%` }} />;
              return <tr key={c.id}>
                <td>{c.name}</td>
                <td className="num">{Math.round(c.capacity_hours)}</td>
                <td className="num">{Math.round(c.hours_booked)}</td>
                <td className="num">{Math.round(c.hours_available)}</td>
                <td className="num">{util}%{bar}</td>
                <td className="num">{c.orders}</td>
              </tr>;
            })}</tbody>
          </table></div>
        )}
      </div>

      <div className="card">
        <h2 style={{ marginTop: 0 }}>About capacity</h2>
        <ul>
          <li><strong>Booked</strong> = all active routings' setup + run hours for this centre</li>
          <li><strong>Available</strong> = capacity minus booked</li>
          <li><strong>Utilisation</strong> = booked / capacity (green under 70%, amber to 90%, red over 90%)</li>
          <li>Add operations to <a href="/dashboard/manufacturing/routings">routings</a> to book capacity</li>
        </ul>
      </div>
    </div>
  );
}

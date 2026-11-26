import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import { SkeletonStats } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { formatDate } from '@/lib/api';

type Trip = { id: string; number: string; vehicle_name: string; driver_name: string | null; status: string;
  latitude: number; longitude: number; speed_kmh: number; accuracy_meters: number; next_stop_eta: string | null;
  stops_count: number; stops_completed: number; location_updated_at: string };
type Overview = { active_trips: Trip[]; completed_today: number };

export default function LiveMapPage() {
  return <AppShell><LiveMap /></AppShell>;
}

function LiveMap() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [autoRefresh, setAutoRefresh] = useState(true);

  useEffect(() => {
    const load = async () => {
      try {
        const d = await rpc<Overview>('field', 'live_map_overview', {});
        setData(d);
      } catch (err: any) {
        setError(err.message);
      }
    };
    load();
    const interval = autoRefresh ? setInterval(load, 30000) : undefined;
    return () => { if (interval) clearInterval(interval); };
  }, [autoRefresh]);

  if (!data) return <div className="stack"><FieldNav /><SkeletonStats count={3} /></div>;

  const trips = data.active_trips || [];
  const etaTime = (d: string | null) => d ? new Date(d).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }) : '—';

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Live map</h1>
          <p className="muted">Active field trips and vehicle locations. Updates every 30 seconds.</p>
        </div>
        <label className="check" style={{ marginRight: 0 }}><input type="checkbox" checked={autoRefresh} onChange={(e) => setAutoRefresh(e.target.checked)} /> Auto-refresh</label>
      </div>
      <ErrorNotice message={error} />

      <div className="row" style={{ gap: 12 }}>
        <div className="card stat">
          <div className="value">{trips.length}</div>
          <div className="label">Active trips</div>
        </div>
        <div className="card stat">
          <div className="value">{data.completed_today}</div>
          <div className="label">Completed today</div>
        </div>
        <div className="card stat">
          <div className="value">{Math.round(trips.reduce((s, t) => s + t.speed_kmh, 0) / (trips.length || 1))}</div>
          <div className="label">Average speed</div>
        </div>
      </div>

      <div className="card table-wrap">
        <table>
          <thead><tr><th>Trip</th><th>Vehicle</th><th>Driver</th><th className="num">Location</th><th className="num">Speed</th><th>Progress</th><th className="num">Next stop ETA</th><th className="num">Updated</th></tr></thead>
          <tbody>{trips.length === 0 ? (
            <tr><td colSpan={8} style={{ textAlign: 'center', padding: '20px' }} className="muted">No active trips</td></tr>
          ) : trips.map((t) => (
            <tr key={t.id}>
              <td><strong>{t.number}</strong></td>
              <td className="small">{t.vehicle_name || '—'}</td>
              <td className="small">{t.driver_name || '—'}</td>
              <td className="num small">{t.latitude.toFixed(4)}, {t.longitude.toFixed(4)}{t.accuracy_meters && ` ±${t.accuracy_meters}m`}</td>
              <td className="num"><strong>{Math.round(t.speed_kmh)} km/h</strong></td>
              <td className="small">{t.stops_completed}/{t.stops_count}</td>
              <td className="num small">{etaTime(t.next_stop_eta)}</td>
              <td className="num small">{t.location_updated_at ? formatDate(t.location_updated_at) : '—'}</td>
            </tr>
          ))}</tbody>
        </table>
      </div>

      <div className="card">
        <h2 style={{ marginTop: 0 }}>About live tracking</h2>
        <ul>
          <li><strong>Location</strong> = latest GPS reading from vehicle telematics</li>
          <li><strong>Speed</strong> = current speed from GPS (may be 0 if stationary)</li>
          <li><strong>Progress</strong> = stops completed / total stops</li>
          <li><strong>Next stop ETA</strong> = scheduled arrival time for the next unfinished stop</li>
          <li>Vehicle location updates approximately every 1–5 minutes depending on telematics settings</li>
          <li><a href="/dashboard/field-service">View all trips and stops</a></li>
        </ul>
      </div>
    </div>
  );
}

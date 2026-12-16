import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { call, FormButton, Table } from '@/components/ToolKit';
import { formatDate, money } from '@/lib/api';

// Driver files and a 90-day score (8212): licence, medical and certificate expiry plus driving-hours breaches.
export default function Drivers() {
  return <AppShell><DriversApp /></AppShell>;
}

const band = (n: number) => (n >= 85 ? 'Good' : n >= 60 ? 'Watch' : 'Act now');

const expiry = (d: string | null, today: string) => {
  if (!d) return <span className="muted">-</span>;
  const days = Math.round((new Date(d).getTime() - new Date(today).getTime()) / 86400000);
  return <span>{formatDate(d)}{days < 0 ? <strong> (expired)</strong> : days <= 30 ? <span className="muted small"> ({days} days)</span> : null}</span>;
};

const FIELDS = [
  { key: 'licence_no', label: 'Licence number' }, { key: 'licence_class', label: 'Licence class (e.g. C, CE, Heavy)' },
  { key: 'licence_expiry', label: 'Licence expires', type: 'date' as const },
  { key: 'medical_expiry', label: 'Medical expires', type: 'date' as const },
  { key: 'cpc_expiry', label: 'Professional certificate expires', type: 'date' as const },
  { key: 'notes', label: 'Notes', type: 'textarea' as const }
];

function DriversApp() {
  const { data, error, reload } = useRpc<any>('field', 'lg_drivers');
  const drivers = data?.drivers || [];
  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head"><div><h1>Drivers</h1>
        <p className="muted">Licences, medicals and certificates in one place, with a score for the last 90 days that shows exactly why it went down.</p></div></div>
      <ErrorNotice message={error} onRetry={reload} />
      {!data && !error && <SkeletonTable rows={4} columns={6} />}
      {data && !drivers.length && <EmptyState icon="team" title="No drivers yet" line="Drivers are the active people on your field team. Add them in Field settings." />}
      {drivers.length > 0 && (
        <div className="card">
          <Table search="Search drivers" rows={drivers} empty="" cols={[
            ['name', 'Driver'],
            ['score', 'Score', (r) => <span><strong>{r.score}</strong> <span className="badge">{band(r.score)}</span></span>],
            ['why', 'Why?', (r) => (r.why || []).length === 0 ? <span className="muted small">Nothing against them</span>
              : <ul className="small" style={{ margin: 0, paddingLeft: 16 }}>{r.why.map((w: any, i: number) => <li key={i}>{w.points} · {w.reason}</li>)}</ul>],
            ['licence_expiry', 'Licence', (r) => expiry(r.licence_expiry, data.today), true],
            ['medical_expiry', 'Medical', (r) => expiry(r.medical_expiry, data.today), true],
            ['cpc_expiry', 'Certificate', (r) => expiry(r.cpc_expiry, data.today), true],
            ['trips', '90 days', (r) => `${r.trips} trips · ${Number(r.km).toLocaleString()} km · ${money(r.revenue)}`, true]]}
            actions={(r) => <FormButton label="Edit file" title={`Driver file: ${r.name}`} okText="Driver file saved" fields={FIELDS} initial={r}
              run={(v) => call('field', 'lg_save_driver_file', { p_driver: r.id, p_data: v })} onDone={reload} />} />
        </div>
      )}
    </div>
  );
}

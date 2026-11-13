import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { DeviceForm, KeyModal } from '@/components/IotForms';
import { DeviceStatus, KIND_LABELS, PracticeTag, ago, dateTime, metricLabel, useNow, withUnit } from '@/components/IotKit';
import IotNav from '@/components/IotNav';
import { SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { count } from '@/lib/format';
import s from '@/styles/iot.module.css';

export default function IotDevices() {
  return <AppShell><IotDevicesApp /></AppShell>;
}

const FILTERS = [
  { key: 'active', label: 'Active' },
  { key: 'attention', label: 'Needs attention' },
  { key: 'archived', label: 'Archived' },
  { key: 'all', label: 'All' }
];

function IotDevicesApp() {
  const router = useRouter();
  const now = useNow();
  const [overview, setOverview] = useState<any>(null);
  const [error, setError] = useState('');
  const [show, setShow] = useState('active');
  const [search, setSearch] = useState('');
  const [adding, setAdding] = useState(false);
  const [preview, setPreview] = useState<any>(null);
  const [newKey, setNewKey] = useState<{ id: string; key: string; name: string } | null>(null);

  const load = async () => {
    try {
      setOverview(await rpc('iot', 'overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const devices: any[] = overview?.devices || [];
  const shown = useMemo(() => {
    const words = search.trim().toLowerCase();
    return devices
      .filter((d) => {
        if (show === 'active') return d.active;
        if (show === 'archived') return !d.active;
        if (show === 'attention') return d.active && (d.open_alerts > 0 || d.status === 'offline');
        return true;
      })
      .filter((d) => !words || `${d.name} ${d.location_name || ''} ${d.location_text || ''} ${KIND_LABELS[d.kind] || ''}`.toLowerCase().includes(words));
  }, [devices, show, search]);
  const manager = !!overview?.is_manager;

  return (
    <div className="stack">
      <IotNav />
      <div className="page-head">
        <div>
          <h1>Devices</h1>
          <p className="muted">Every sensor, meter and tracker, where it is and what it last said.</p>
        </div>
        {manager && <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> Add device</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {overview && devices.length > 0 && (
        <div className={s.toolbar}>
          <input type="search" aria-label="Search devices" placeholder="Search by name, site or kind" value={search} onChange={(e) => setSearch(e.target.value)} />
          <span className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'device' : 'devices'} shown</span>
          <div className={s.segmented} role="group" aria-label="Show">
            {FILTERS.map((item) => (
              <button key={item.key} type="button" aria-pressed={show === item.key} onClick={() => setShow(item.key)}>{item.label}</button>
            ))}
          </div>
          <span className={s.toolbarEnd} aria-live="polite">{shown.length} of {devices.length}</span>
        </div>
      )}

      {!overview ? (error ? null : <SkeletonTable rows={4} columns={6} />) : devices.length === 0 ? (
        <div className="card">
          <EmptyState icon="monitor" title="No devices yet"
            line="Each device gets its own key. Put the key in the device and its readings arrive here."
            action={manager ? { label: 'Add device', onClick: () => setAdding(true) } : undefined}
            secondary={{ label: 'Try practice data', href: '/saas/iot' }} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another word or show all devices." action={{ label: 'Show all', onClick: () => { setShow('all'); setSearch(''); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <table className={s.deviceTable}>
            <thead>
              <tr><th>Device</th><th>Status</th><th>Latest</th><th>Last seen</th><th>Alerts</th><th>Readings</th></tr>
            </thead>
            <tbody>
              {shown.map((d) => (
                <tr key={d.id} onClick={(e) => { if (!(e.target as HTMLElement).closest('a')) setPreview(d); }} style={{ cursor: 'pointer' }}>
                  <td className="wrap">
                    <div className={s.deviceName}>
                      <Link href={`/saas/iot/${d.id}`}>{d.name}</Link>
                      <span>{[KIND_LABELS[d.kind], d.location_name, d.location_text].filter(Boolean).join(' · ')}</span>
                    </div>
                  </td>
                  <td><DeviceStatus status={d.status} /> {d.simulated && <PracticeTag />}</td>
                  <td className="wrap">
                    {(d.metrics || []).length === 0 ? <span className="muted">—</span> : (
                      <span className={s.latestList}>
                        {d.metrics.slice(0, 3).map((m: any) => <span key={m.metric}><small>{metricLabel(m.metric)}</small> {withUnit(m.value, m.unit)}</span>)}
                      </span>
                    )}
                  </td>
                  <td title={dateTime(d.last_seen_at)}>{d.last_seen_at ? ago(d.last_seen_at, now) : <span className="muted">Never</span>}</td>
                  <td>{d.open_alerts > 0 ? <span className={s.alertCount}><Icon name="warn" size={12} /> {d.open_alerts} open</span> : <span className="muted">None</span>}</td>
                  <td className="num">{count(d.readings_total)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      <Drawer open={!!preview} title={preview?.name} subtitle={preview ? [KIND_LABELS[preview.kind], preview.location_name, preview.location_text].filter(Boolean).join(' · ') : undefined}
        onClose={() => setPreview(null)}
        footer={preview && <Link href={`/saas/iot/${preview.id}`} className="button primary">Open device</Link>}>
        {preview && (
          <div className="stack">
            <div><DeviceStatus status={preview.status} /> {preview.simulated && <PracticeTag />}</div>
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Reading</th><th className="num">Latest</th></tr></thead>
                <tbody>
                  {(preview.metrics || []).length === 0 ? <tr><td colSpan={2} className="empty">No readings yet</td></tr>
                    : preview.metrics.map((m: any) => <tr key={m.metric}><td>{metricLabel(m.metric)}</td><td className="num">{withUnit(m.value, m.unit)}</td></tr>)}
                </tbody>
              </table>
            </div>
            <p className="muted">Last seen {preview.last_seen_at ? `${ago(preview.last_seen_at, now)} (${dateTime(preview.last_seen_at)})` : 'never'}. {preview.open_alerts > 0 ? `${preview.open_alerts} open alerts.` : 'No open alerts.'} {count(preview.readings_total)} readings in total.</p>
          </div>
        )}
      </Drawer>

      {adding && overview && (
        <DeviceForm locations={overview.locations || []} equipment={overview.equipment} onClose={() => setAdding(false)}
          onSaved={(result) => { setAdding(false); setNewKey({ id: result.id, key: result.key, name: result.name }); }} />
      )}
      {newKey && (
        <KeyModal deviceName={newKey.name} secret={newKey.key}
          onClose={() => { const id = newKey.id; setNewKey(null); router.push(`/saas/iot/${id}`); }} />
      )}
    </div>
  );
}

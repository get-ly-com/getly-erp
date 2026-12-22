import { useCallback, useEffect, useRef, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Pill, when } from '@/components/GovKit';
import { addDays } from '@/components/HrWork';
import { SkeletonTable } from '@/components/Skeleton';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { Device, ScanResult } from '@/lib/qrAttendance';
import useSubmit from '@/lib/useSubmit';

type Row = { id: number; at: string; result: ScanResult; message: string | null; device: string | null; name: string | null; distance_m: number | null; accuracy_m: number | null; ip: string | null; agent: string | null };
const PAGE = 100;
const RESULT: Record<ScanResult, { label: string; tone: 'good' | 'info' | 'bad' }> = { in: { label: 'In', tone: 'good' }, out: { label: 'Out', tone: 'info' }, refused: { label: 'Refused', tone: 'bad' } };
const phone = (agent: string | null) => (!agent ? '' : /iPhone|iPad/.test(agent) ? 'iPhone or iPad' : /Android/.test(agent) ? 'Android' : 'Computer');

export default function QrScanLog() {
  const [from, setFrom] = useState(() => addDays(today(), -6));
  const [to, setTo] = useState(today);
  const [device, setDevice] = useState('');
  const [result, setResult] = useState('');
  const [rows, setRows] = useState<Row[] | null>(null);
  const [more, setMore] = useState(false);
  const [devices, setDevices] = useState<Device[]>([]);
  const [error, setError] = useState('');
  const latest = useRef(0);
  const { busy, run } = useSubmit();

  const ask = useCallback((before: number | null) => rpc<Row[]>('hr', 'qr_scan_log', { p_from: from, p_to: to, p_device: device || null, p_result: result || null, p_before: before }), [from, to, device, result]);
  const load = useCallback(async () => {
    if (!from || !to) return;
    const mine = ++latest.current;
    try {
      const next = await ask(null);
      if (mine === latest.current) { setRows(next); setMore(next.length === PAGE); setError(''); }
    } catch (err: any) { if (mine === latest.current) setError(err.message); }
  }, [ask, from, to]);
  useEffect(() => { load(); }, [load]);
  useEffect(() => { rpc<{ devices: Device[] }>('hr', 'qr_device_list').then((l) => setDevices(l.devices)).catch(() => undefined); }, []);
  const older = () => run(async () => {
    const mine = latest.current;
    try {
      const next = await ask(rows![rows!.length - 1].id);
      if (mine === latest.current) { setRows([...rows!, ...next]); setMore(next.length === PAGE); }
    } catch (err: any) { setError(err.message); }
  });

  return (
    <div className="stack">
      <div className="report-filters">
        <label>From<input type="date" value={from} max={to} onChange={(e) => setFrom(e.target.value)} /></label>
        <label>To<input type="date" value={to} min={from} onChange={(e) => setTo(e.target.value)} /></label>
        <label>Screen<select value={device} onChange={(e) => setDevice(e.target.value)}><option value="">All</option>{devices.map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}</select></label>
        <label>Result<select value={result} onChange={(e) => setResult(e.target.value)}><option value="">All</option><option value="in">Checked in</option><option value="out">Checked out</option><option value="refused">Refused</option></select></label>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!rows ? !error && <SkeletonTable rows={8} columns={6} /> : (
        <div className="card table-wrap">
          {rows.length === 0 ? <EmptyState compact icon="clock" title="No scans" line="Scans that worked and scans that were refused show here." /> : (
            <table>
              <thead><tr><th>When</th><th>Person</th><th>Result</th><th>Screen</th><th className="num">Distance</th><th>Network and phone</th></tr></thead>
              <tbody>{rows.map((r) => (
                <tr key={r.id}><td>{when(r.at)}</td><td className="wrap">{r.name || <span className="muted">Not linked</span>}</td>
                  <td className="wrap"><Pill tone={RESULT[r.result].tone}>{RESULT[r.result].label}</Pill>{r.message && <div className="muted small">{r.message}</div>}</td>
                  <td className="wrap">{r.device || '—'}</td><td className="num">{r.distance_m === null ? '—' : <>{r.distance_m} m<div className="muted small">give or take {r.accuracy_m} m</div></>}</td>
                  <td className="wrap" title={r.agent || undefined}>{r.ip || '—'}<div className="muted small">{phone(r.agent)}</div></td></tr>
              ))}</tbody>
            </table>
          )}
          {more && <div className="form-actions"><button type="button" className="always" disabled={busy} onClick={older}>Show older</button></div>}
        </div>
      )}
    </div>
  );
}

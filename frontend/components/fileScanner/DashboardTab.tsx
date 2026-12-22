import EmptyState from '@/components/EmptyState';
import { fileSize, type PastScan } from '@/lib/malware/browser';
import s from '@/styles/fileScanner.module.css';

const num = (n: number) => n.toLocaleString('en');

export default function DashboardTab({ history, onScan }: { history: PastScan[]; onScan: () => void }) {
  const last = history[0];
  if (!last) return <EmptyState icon="search" title="No scans yet" line="Check a website folder, customer uploads or this server for harmful files." action={{ label: 'Go to scan', onClick: onScan }} />;
  const most = Math.max(1, ...last.types.map((t) => t.files));
  const stats: [string, string][] = [
    ['Files checked', num(last.files)], ['Likely malicious', num(last.malicious)], ['Need a look', num(last.suspicious)],
    ['Not fully checked', num(last.notChecked)], ['Total size', fileSize(last.bytes)]
  ];
  return (
    <div className={`stack ${s.panel}`}>
      <p className="muted">Last scan: {last.source}, {last.mode} scan, {new Date(last.at).toLocaleString()}{last.stopped ? '. It did not cover every file.' : ''}</p>
      <div className="stats">
        {stats.map(([label, value]) => <div key={label} className="card"><span className="stat-label">{label}</span><span className="stat-value">{value}</span></div>)}
      </div>
      <div className="card">
        <h2>File types in the last scan</h2>
        <div className="table-wrap"><table>
          <thead><tr><th>Type</th><th className="num">Files</th><th className="num">Size</th><th style={{ width: '40%' }}><span className="sr-only">Share</span></th></tr></thead>
          <tbody>{last.types.map((t) => (
            <tr key={t.type}><td>{t.type}</td><td className="num">{num(t.files)}</td><td className="num">{fileSize(t.bytes)}</td>
              <td><div className={s.bar} aria-hidden="true"><div style={{ width: `${(t.files / most) * 100}%` }} /></div></td></tr>
          ))}</tbody>
        </table></div>
      </div>
      <div className="card">
        <h2>Past scans</h2>
        <p className="muted">The last 20 scans from this browser. Scans of uploads and the server are also in the platform audit log.</p>
        <div className="table-wrap"><table>
          <thead><tr><th>When</th><th>What</th><th>Scan</th><th className="num">Files</th><th className="num">Malicious</th><th className="num">Need a look</th><th className="num">Not checked</th></tr></thead>
          <tbody>{history.map((h) => (
            <tr key={h.at}><td>{new Date(h.at).toLocaleString()}</td><td>{h.source}</td><td>{h.mode === 'deep' ? 'Deep' : 'Normal'}{h.stopped ? ', partial' : ''}</td>
              <td className="num">{num(h.files)}</td><td className="num">{num(h.malicious)}</td><td className="num">{num(h.suspicious)}</td><td className="num">{num(h.notChecked)}</td></tr>
          ))}</tbody>
        </table></div>
      </div>
    </div>
  );
}

import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Frame from '@/components/backups/Frame';
import { call, when } from '@/components/backups/data';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';

type Line = { id: number; at: string; level: 'info' | 'warn' | 'error'; who: string | null; message: string };
const LEVEL = { info: { text: 'Fine', badge: 'paid' }, warn: { text: 'Take note', badge: 'due' }, error: { text: 'Problem', badge: 'overdue' } };

export default function BackupLog() {
  return <AppShell><Frame title="Backup log" line="Every backup, download, restore and change to these settings. Kept for a year.">{() => <Lines />}</Frame></AppShell>;
}

function Lines() {
  const [lines, setLines] = useState<Line[] | null>(null);
  const [more, setMore] = useState(false);
  const [problems, setProblems] = useState(false);
  const [error, setError] = useState('');
  const load = useCallback(async (before: number | null) => {
    try {
      const page = await call<Line[]>('log', { p_before: before });
      setLines((now) => (before ? [...(now || []), ...page] : page));
      setMore(page.length === 100);
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(null); }, [load]);
  if (!lines) return error ? <ErrorNotice title="The log didn’t load" message={error} onRetry={() => load(null)} /> : <SkeletonTable rows={8} columns={4} />;
  const shown = problems ? lines.filter((l) => l.level !== 'info') : lines;
  return (
    <>
      <div><label className="check"><input type="checkbox" checked={problems} onChange={(e) => setProblems(e.target.checked)} /> Only show what needs attention</label></div>
      <ErrorNotice message={error} />
      {shown.length === 0 ? <EmptyState icon="inbox" title={lines.length ? 'Nothing needs attention' : 'Nothing has happened yet'} line="What backups and restores do is written down here." /> : (
        <div className="card table-wrap"><table>
          <thead><tr><th>When</th><th>What happened</th><th>Kind</th></tr></thead>
          <tbody>{shown.map((l) => <tr key={l.id}><td>{when(l.at)}</td><td className="wrap" style={{ minWidth: 200, overflowWrap: 'anywhere' }}>{l.message}<div className="muted small">{l.who || 'ErpJoy'}</div></td><td><span className={`badge ${LEVEL[l.level].badge}`}>{LEVEL[l.level].text}</span></td></tr>)}</tbody>
        </table></div>
      )}
      {more && <div><button type="button" onClick={() => load(lines[lines.length - 1].id)}>Show older</button></div>}
    </>
  );
}

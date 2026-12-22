import Link from 'next/link';
import { useState } from 'react';
import AppShell from '@/components/AppShell';
import Frame from '@/components/backups/Frame';
import RunDrawer from '@/components/backups/RunDrawer';
import { call, downloadBackup, many, when, type Overview, type Run } from '@/components/backups/data';
import EmptyState from '@/components/EmptyState';
import { toast } from '@/components/Toast';
import { FREQUENCIES, sizeText } from '@/lib/backups/types';
import useSubmit from '@/lib/useSubmit';
import Careful from '@/components/backups/Careful';

export default function Backups() {
  return <AppShell><BackupsApp /></AppShell>;
}

const STATUS: Record<Run['status'], { text: string; badge: string }> = {
  queued: { text: 'Waiting', badge: 'due' }, working: { text: 'Being made', badge: 'due' }, done: { text: 'Done', badge: 'paid' },
  partial: { text: 'Done with problems', badge: 'due' }, failed: { text: 'Failed', badge: 'overdue' }
};

function BackupsApp() {
  const { busy, run } = useSubmit();
  const backUp = (load: () => void) => run(async () => {
    try { await call('run_now'); toast.success('Backup started', { detail: 'It usually takes a minute or two. You can leave this page.' }); load(); }
    catch (err: any) { toast.error('Could not start the backup', { detail: err.message }); }
  });
  return (
    <Frame title="Backups" line="Copies of your records and files, kept where you choose, ready to bring back."
      action={({ data, load }) => data.settings && <button type="button" className="primary" disabled={busy || data.runs.some((r) => r.status === 'queued' || r.status === 'working')} onClick={() => backUp(load)}>Back up now</button>}>
      {({ data, load, owner }) => (data.settings ? <List data={data} /> : <Start owner={owner} company={data.company} hasPlace={data.destinations.length > 0} load={load} />)}
    </Frame>
  );
}

function Start({ owner, company, hasPlace, load }: { owner: boolean; company: string; hasPlace: boolean; load: () => void }) {
  const { busy, run } = useSubmit();
  const begin = () => run(async () => {
    try {
      if (!hasPlace) await call('destination_save', { p_id: null, p_kind: 'erpjoy', p_name: 'ErpJoy storage', p_config: {}, p_secret: null, p_enabled: true });
      const prefix = company.toLowerCase().normalize('NFKD').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 30).replace(/-+$/, '') || 'backup';
      await call('settings_save', { p_prefix: prefix, p_include_data: true, p_include_files: true, p_frequency: 'daily', p_run_time: '02:00', p_weekday: 1, p_month_day: 1,
        p_timezone: Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC', p_keep_count: 7, p_password: null });
      await call('run_now');
      toast.success('Backups are on', { detail: 'The first one is being made now.' });
      load();
    } catch (err: any) { toast.error('Could not switch backups on', { detail: err.message }); load(); }
  });
  if (!owner) return <EmptyState icon="lock" title="Backups aren’t set up yet" line="Ask the company owner to switch them on." />;
  return (
    <section className="card stack">
      <EmptyState icon="copy" title="No backups yet" line="Start with one a day at 2:00, kept in ErpJoy storage. You can change the time and add your own storage afterwards." compact />
      <div className="form-actions" style={{ justifyContent: 'center' }}>
        <button type="button" className="primary" disabled={busy} onClick={begin}>Switch on daily backups</button>
        <Link className="button" href="/dashboard/backups/settings">Choose my own settings</Link>
      </div>
    </section>
  );
}

function List({ data }: { data: Overview }) {
  const [open, setOpen] = useState<Run | null>(null);
  const { busy, run } = useSubmit();
  const last = data.runs.find((r) => r.status === 'done' || r.status === 'partial');
  const outside = data.destinations.some((d) => d.enabled && d.kind !== 'erpjoy');
  const download = (r: Run) => run(async () => { try { await downloadBackup(r); } catch (err: any) { toast.error('Could not download', { detail: err.message }); } });
  return (
    <>
      <div className="stats">
        <div className="card"><div className="stat-label">Last good backup</div><div className="stat-value" style={{ fontSize: 'var(--text-lg)', whiteSpace: 'normal' }}>{last ? when(last.taken_at) : 'None yet'}</div></div>
        <div className="card"><div className="stat-label">Next backup</div><div className="stat-value" style={{ fontSize: 'var(--text-lg)', whiteSpace: 'normal' }}>{data.settings?.next_run_at ? when(data.settings.next_run_at) : 'Only when you ask'}</div>
          <div className="muted small">{FREQUENCIES.find((f) => f.value === data.settings?.frequency)?.label}</div></div>
        <div className="card"><div className="stat-label">Kept in</div><div className="stat-value" style={{ fontSize: 'var(--text-lg)', whiteSpace: 'normal' }}>{data.destinations.filter((d) => d.enabled).map((d) => d.name).join(', ') || 'Nowhere yet'}</div></div>
      </div>
      {!outside && <Careful>Your backups are only in ErpJoy storage. <Link href="/dashboard/backups/storage">Add a storage of your own</Link> so you have a copy whatever happens to ErpJoy.</Careful>}
      {data.runs.length === 0 ? <EmptyState icon="copy" title="No backups yet" line="The first one runs at the time above, or press Back up now." /> : (
        <div className="card table-wrap"><table>
          <thead><tr><th>Taken</th><th>Result</th><th>Holds</th><th className="num">Size</th><th>Kept in</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>{data.runs.map((r) => {
            const good = r.status === 'done' || r.status === 'partial';
            return (
              <tr key={r.id}>
                <td className="wrap" style={{ minWidth: 170 }}>{when(r.taken_at || r.created_at)}<div className="muted small" style={{ overflowWrap: 'anywhere' }}>{r.reason === 'scheduled' ? 'On schedule' : `Asked for by ${r.requested_email || 'someone'}`}</div></td>
                <td className="wrap"><span className={`badge ${STATUS[r.status].badge}`}>{STATUS[r.status].text}</span>
                  {r.error && <div className="muted small">{r.error}</div>}
                  {r.copies.filter((c) => c.status === 'failed').map((c, i) => <div key={i} className="muted small">{c.name}: {c.error}</div>)}
                  {(r.warnings || []).map((w) => <div key={w} className="muted small">{w}</div>)}</td>
                <td>{good ? <>{many(r.row_count, 'record')}<div className="muted small">{many(r.file_count, 'file')}</div></> : ''}</td>
                <td className="num">{good ? sizeText(r.bytes) : ''}</td>
                <td className="wrap">{r.copies.filter((c) => c.status === 'stored' || c.status === 'sent').map((c) => c.name).join(', ')}</td>
                <td className="wrap">{good && <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6, justifyContent: 'flex-end' }}>
                  <button type="button" className="small" onClick={() => setOpen(r)}>Preview</button>
                  {r.readable && <button type="button" className="small" disabled={busy} onClick={() => download(r)}>Download</button>}
                  {r.readable && data.role === 'owner' && <Link className="button small" href={`/dashboard/backups/restore?from=${r.id}`}>Restore</Link>}
                </div>}</td>
              </tr>
            );
          })}</tbody>
        </table></div>
      )}
      <p className="muted">Passwords, keys and card tokens are never in a backup. After a restore, people keep the sign-ins they have now.</p>
      <RunDrawer run={open} onClose={() => setOpen(null)} />
    </>
  );
}

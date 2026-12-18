import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import SecurityNav from '@/components/SecurityNav';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { PageHead } from '@/components/AccountingKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// File scanning (migration 8680): every uploaded file is checked before anyone can open it. Owners, admins and
// compliance officers see what was held back and why; owners can release a file they have checked, and
// owners and admins can block a file everywhere in the company or check it again.
export default function FileScan() {
  return <AppShell><FileScanApp /></AppShell>;
}

type Finding = { code: string; reason: string; block?: boolean };
type FileRow = {
  id: number; bucket_id: string; place: string | null; file_name: string; size_bytes: number | null; claimed_type: string | null;
  detected_type: string | null; sha256: string | null; status: 'pending' | 'clean' | 'quarantined'; reason: string | null;
  findings: Finding[]; engines: string[]; attempts: number; last_error: string | null; scanned_at: string | null; created_at: string;
  released_at: string | null; release_note: string | null; uploaded_by: string | null; released_by: string | null; hash_blocked: boolean;
};
type Overview = {
  role: string;
  counts: { pending: number; quarantined: number; clean_30d: number; released: number };
  files: FileRow[];
  blocked_hashes: { id: number; sha256: string; label: string; created_at: string; added_by: string | null }[];
  buckets: { bucket: string; label: string; max_bytes: number }[];
};

const FILTERS: { key: '' | FileRow['status']; label: string }[] = [
  { key: 'quarantined', label: 'Quarantined' }, { key: 'pending', label: 'Waiting to be checked' }, { key: 'clean', label: 'Clean' }, { key: '', label: 'All' }
];
const BADGE: Record<FileRow['status'], { text: string; badge: string }> = {
  quarantined: { text: 'Quarantined', badge: 'overdue' }, pending: { text: 'Being checked', badge: 'due' }, clean: { text: 'Clean', badge: 'paid' }
};
const size = (b: number | null) => (b == null ? '-' : b >= 1048576 ? `${(b / 1048576).toFixed(1)} MB` : `${Math.max(1, Math.round(b / 1024))} KB`);
const PROGRAM_TYPES = new Set(['exe', 'elf', 'macho', 'script', 'lnk', 'class', 'iso']);
const canRelease = (f: FileRow) => f.status === 'quarantined' && !f.hash_blocked && !PROGRAM_TYPES.has(f.detected_type || '')
  && !f.findings.some((x) => x.code === 'dangerous_name' || x.code === 'blocked_hash');

const CHECKS = [
  'The real type of the file, read from its first bytes, must match its name. A program renamed to .pdf is caught.',
  'Programs, scripts, shortcuts, disk images and web pages are never accepted, nor names with a hidden second extension (invoice.exe.pdf).',
  'Word, Excel and PowerPoint files with macros, ActiveX or a template pulled from the internet are held.',
  'PDFs that run JavaScript, start programs or hide other files inside are held.',
  'Archives are opened (without running anything): programs inside, password protection, archive bombs and archives nested too deep are held.',
  'Every file gets a fingerprint (SHA-256). A fingerprint on the blocked list is always held.',
  'Files are checked on our own servers. Their content is never sent to another company.'
];

function FileScanApp() {
  const account = useAccount();
  const [data, setData] = useState<Overview | null>(null);
  const [filter, setFilter] = useState<'' | FileRow['status']>('quarantined');
  const [error, setError] = useState('');
  const [notes, setNotes] = useState<Record<number, string>>({});
  const { busy, run } = useSubmit();
  const owner = account?.role === 'owner';
  const manager = !!account?.isManager;

  const load = useCallback(() => {
    setError('');
    return rpc<Overview>('grc', 'file_scan_overview', { p_status: filter || null })
      .then(setData)
      .catch((e) => setError(e.message || 'File scanning did not load.'));
  }, [filter]);
  useEffect(() => { load(); }, [load]);

  const act = (label: string, name: string, args: Record<string, unknown>, done: string) => run(async () => {
    try {
      await rpc('grc', name, args);
      toast.success(done);
      await load();
    } catch (err: any) { toast.error(`Could not ${label}`, { detail: err.message }); }
  });

  const release = (f: FileRow) => {
    const note = (notes[f.id] || '').trim();
    if (note.length < 5) { toast.error('Say why this file is safe', { detail: 'For example: checked with the sender, it is our own form.' }); return; }
    confirmDialog(`Let people open "${f.file_name}"? Only do this if you are sure it is safe.`).then((ok) => {
      if (ok) act('release the file', 'file_scan_release', { p_id: f.id, p_note: note }, 'File released');
    });
  };
  const blockHash = (f: FileRow) => confirmDialog(`Block "${f.file_name}" everywhere in your company? Every copy, now and later, will be quarantined.`)
    .then((ok) => { if (ok) act('block the file', 'file_scan_block_hash', { p_id: f.id, p_label: f.file_name }, 'File blocked everywhere'); });

  const head = (
    <>
      <PageHead title="File scanning" line="Every file uploaded by your team, customers, suppliers and job applicants is checked before anyone can open it. Dangerous files are held here." />
      <SecurityNav />
    </>
  );
  if (error && !data) return <div className="stack">{head}<ErrorNotice title="File scanning didn't load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" role="status" aria-label="Loading file scanning">{head}<SkeletonStats count={4} /><Skeleton height={200} /></div>;

  const c = data.counts;
  return (
    <div className="stack">
      {head}
      <div className="stats">
        <div className="card"><div className="stat-label">Quarantined</div><div className="stat-value">{c.quarantined}</div></div>
        <div className="card"><div className="stat-label">Waiting to be checked</div><div className="stat-value">{c.pending}</div></div>
        <div className="card"><div className="stat-label">Clean, last 30 days</div><div className="stat-value">{Number(c.clean_30d).toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Released by an owner</div><div className="stat-value">{c.released}</div></div>
      </div>

      <section className="card stack" aria-labelledby="files">
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
          <h2 id="files" style={{ margin: 0 }}>Files</h2>
          <div className="pills" role="group" aria-label="Show" style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            {FILTERS.map((f) => (
              <button key={f.label} type="button" className={`btn small ${filter === f.key ? 'primary' : 'ghost'}`} aria-pressed={filter === f.key} onClick={() => setFilter(f.key)}>{f.label}</button>
            ))}
          </div>
        </div>
        {c.pending > 0 && filter !== 'pending' && (
          <p className="muted small">{c.pending} file(s) are still being checked. They can be opened once they are clean, usually within a minute.</p>
        )}
        {data.files.length === 0 ? (
          <EmptyState compact tone={filter === 'quarantined' ? 'done' : undefined} icon={filter === 'quarantined' ? 'check' : 'inbox'}
            title={filter === 'quarantined' ? 'Nothing quarantined' : 'No files here'}
            line={filter === 'quarantined' ? 'Any dangerous file uploaded to your company will show up here, with the reason.' : 'Files appear here once they are uploaded.'} />
        ) : (
          <div className="table-wrap"><table>
            <thead><tr><th>File</th><th>Where</th><th>Uploaded</th><th>Status</th><th>Why</th>{manager && <th>Action</th>}</tr></thead>
            <tbody>{data.files.map((f) => (
              <tr key={f.id}>
                <td className="wrap"><strong>{f.file_name}</strong><div className="muted small">{size(f.size_bytes)}{f.detected_type ? ` · really ${f.detected_type}` : ''}</div>
                  {f.sha256 && <div className="muted small" title={f.sha256}><code>{f.sha256.slice(0, 16)}…</code></div>}</td>
                <td className="small wrap">{f.place || f.bucket_id}</td>
                <td className="small">{formatDate(f.created_at)}<div className="muted">{f.uploaded_by || 'Someone outside the company'}</div></td>
                <td><span className={`badge ${BADGE[f.status].badge}`}>{BADGE[f.status].text}</span></td>
                <td className="small wrap">
                  {f.status === 'quarantined' && <div>{f.reason}</div>}
                  {f.status === 'pending' && <div className="muted">{f.attempts > 0 && f.last_error ? `Tried ${f.attempts} time(s); trying again. Nobody can open it meanwhile.` : 'Waiting for the scanner. Nobody can open it until it is checked.'}</div>}
                  {f.status === 'clean' && f.released_at && <div className="muted">Released by {f.released_by || 'an owner'}: {f.release_note}</div>}
                  {f.status === 'clean' && !f.released_at && <div className="muted">Passed every check{f.engines.length ? ` (${f.engines.join(', ')})` : ''}.</div>}
                  {f.findings.filter((x) => !x.block && f.status !== 'quarantined').map((x) => <div key={x.code} className="muted">Note: {x.reason}</div>)}
                </td>
                {manager && (
                  <td className="small">
                    <div className="stack" style={{ gap: 6, minWidth: 180 }}>
                      {owner && canRelease(f) && (
                        <>
                          <label className="small">Why it is safe
                            <input type="text" value={notes[f.id] || ''} maxLength={500} placeholder="Checked with the sender" onChange={(e) => setNotes((n) => ({ ...n, [f.id]: e.target.value }))} />
                          </label>
                          <button type="button" className="btn small" disabled={busy} onClick={() => release(f)}>Release</button>
                        </>
                      )}
                      {f.sha256 && !f.hash_blocked && <button type="button" className="btn small ghost" disabled={busy} onClick={() => blockHash(f)}>Block everywhere</button>}
                      {f.hash_blocked && <span className="muted">Blocked everywhere</span>}
                      {f.status !== 'clean' && !f.findings.some((x) => x.code === 'dangerous_name') && (
                        <button type="button" className="btn small ghost" disabled={busy} onClick={() => act('check it again', 'file_scan_rescan', { p_id: f.id }, 'The file will be checked again')}>Check again</button>
                      )}
                    </div>
                  </td>
                )}
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>

      {data.blocked_hashes.length > 0 && (
        <section className="card stack" aria-labelledby="blocked">
          <h2 id="blocked">Blocked files</h2>
          <p className="muted">These exact files are quarantined whenever anyone uploads them again, whatever they are called.</p>
          <div className="table-wrap"><table>
            <thead><tr><th>File</th><th>Fingerprint</th><th>Blocked</th>{owner && <th />}</tr></thead>
            <tbody>{data.blocked_hashes.map((h) => (
              <tr key={h.id}><td>{h.label}</td><td><code title={h.sha256}>{h.sha256.slice(0, 16)}…</code></td>
                <td className="small">{formatDate(h.created_at)}<div className="muted">{h.added_by || '-'}</div></td>
                {owner && <td><button type="button" className="btn small ghost" disabled={busy}
                  onClick={() => act('unblock it', 'file_scan_unblock_hash', { p_hash_id: h.id }, 'Removed from the blocked list')}>Unblock</button></td>}
              </tr>
            ))}</tbody>
          </table></div>
        </section>
      )}

      <section className="card stack" aria-labelledby="how">
        <h2 id="how">What is checked</h2>
        <ul>{CHECKS.map((line) => <li key={line}>{line}</li>)}</ul>
        <p className="muted small">Checked places: {data.buckets.map((b) => b.label).join('; ')}. Product photos and logos on your public shop are not checked here because they are public anyway.</p>
        <p className="muted small">A quarantined file also raises an alert on Threat watch. Files uploaded before scanning was switched on are checked in the background.</p>
      </section>
    </div>
  );
}

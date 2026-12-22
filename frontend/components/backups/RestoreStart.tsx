import { useState } from 'react';
import { toast } from '@/components/Toast';
import { LIMITS, sizeText, type RestoreMode } from '@/lib/backups/types';
import { currentTenantId } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import { call, many, when, type Overview } from './data';
import Careful from './Careful';

const MODES: { value: RestoreMode; label: string; line: string }[] = [
  { value: 'add', label: 'Bring back deleted records', line: 'Adds what is in the backup and missing today. Nothing you have now is changed or removed. Right for most accidents.' },
  { value: 'rewind', label: 'Go back to this backup', line: 'Makes the parts you choose exactly as they were: also puts back changed records and removes ones added since.' },
];

// Step 1: which backup, and how. Starting only checks; nothing changes yet.
export default function RestoreStart({ data, from, load }: { data: Overview; from: string; load: () => void }) {
  const runs = data.runs.filter((r) => r.readable && (r.status === 'done' || r.status === 'partial'));
  const [source, setSource] = useState<'kept' | 'file'>(runs.length ? 'kept' : 'file');
  const [runId, setRunId] = useState(runs.some((r) => r.id === from) ? from : runs[0]?.id || '');
  const [file, setFile] = useState<File | null>(null);
  const [password, setPassword] = useState('');
  const [mode, setMode] = useState<RestoreMode>('add');
  const [sending, setSending] = useState(false);
  const { busy, run } = useSubmit();
  const tooBig = !!file && file.size > LIMITS.upload;

  const start = () => run(async () => {
    try {
      let upload: string | null = null;
      if (source === 'file') {
        setSending(true);
        upload = `${await currentTenantId()}/uploads/${crypto.randomUUID()}`;
        const { error } = await getSupabase().storage.from('company-backups').upload(upload, file!, { contentType: 'application/octet-stream' });
        if (error) throw new Error('The file couldn’t be uploaded. Try again.');
      }
      await call('restore_start', { p_run: source === 'kept' ? runId : null, p_upload: upload, p_file_name: file?.name || null, p_password: source === 'file' ? password || null : null, p_mode: mode });
      load();
    } catch (err: any) { toast.error('Could not open that backup', { detail: err.message }); }
    setSending(false);
  });

  return (
    <form className="card stack" onSubmit={(e) => { e.preventDefault(); start(); }}>
      <fieldset disabled={busy} className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
        <h2>Which backup</h2>
        <label className="check"><input type="radio" name="source" checked={source === 'kept'} disabled={!runs.length} onChange={() => setSource('kept')} /> One ErpJoy can reach{runs.length ? '' : ' (there are none)'}</label>
        {source === 'kept' && <label className="stack" style={{ gap: 4 }}><span>Backup</span><select value={runId} onChange={(e) => setRunId(e.target.value)}>{runs.map((r) => <option key={r.id} value={r.id}>{when(r.taken_at)}, {many(r.row_count, 'record')}, {sizeText(r.bytes)}</option>)}</select></label>}
        <label className="check"><input type="radio" name="source" checked={source === 'file'} onChange={() => setSource('file')} /> A file on this computer</label>
        {source === 'file' && (
          <div className="form-grid">
            <label>Backup file<input type="file" accept=".zip,.enc" required onChange={(e) => setFile(e.target.files?.[0] || null)} /></label>
            <label>Its password, if it has one<input type="password" autoComplete="off" value={password} onChange={(e) => setPassword(e.target.value)} /></label>
          </div>
        )}
        {source === 'file' && tooBig && <Careful>That file is {sizeText(file!.size)}. You can upload up to {sizeText(LIMITS.upload)}. For a bigger one, restore it from the storage it was saved to.</Careful>}
        <h2>What to do</h2>
        {MODES.map((m) => (
          <label key={m.value} style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}><input type="radio" name="mode" checked={mode === m.value} onChange={() => setMode(m.value)} style={{ marginTop: 4 }} />
            <span><strong>{m.label}</strong><br /><span className="muted">{m.line}</span></span></label>
        ))}
        <div className="form-actions"><span className="muted">This step only checks. Nothing changes until you confirm.</span>
          <button type="submit" className="primary" disabled={source === 'file' ? !file || tooBig : !runId}>{sending ? 'Uploading' : 'Check the backup'}</button></div>
      </fieldset>
    </form>
  );
}

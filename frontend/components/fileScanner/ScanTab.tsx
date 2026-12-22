import { DragEvent, useRef, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { droppedFiles, pickedFrom, type Picked } from '@/lib/malware/browser';
import type { FileResult, ScanMode, ScanSettings } from '@/lib/malware/types';
import { SOURCE_LABEL, type ScanSource, type ScanState } from '@/lib/malware/useFileScan';
import ScanResults from './ScanResults';
import s from '@/styles/fileScanner.module.css';

const SOURCES: [ScanSource, string][] = [
  ['computer', 'A website folder, a ZIP or single files. They are checked in this browser and never uploaded.'],
  ['storage', 'Every file customers have uploaded to ErpJoy. Text from their files is not shown.'],
  ['server', 'The app files this server can see. On Vercel that is only part of the app.']
];
const MODES: [ScanMode, string, string][] = [
  ['normal', 'Normal scan', 'Looks for clear signs of harmful code. Few false alarms.'],
  ['deep', 'Deep scan', 'Also undoes disguises and flags risky functions. Expect false alarms, so check each result.']
];

export default function ScanTab({ state, error, settings, run, stop, onTrust }: {
  state: ScanState; error: string; settings: ScanSettings; stop: () => void; onTrust: (r: FileResult) => void;
  run: (source: ScanSource, mode: ScanMode, settings: ScanSettings, picked: Picked[]) => void;
}) {
  const [source, setSource] = useState<ScanSource>('computer');
  const [mode, setMode] = useState<ScanMode>('normal');
  const [picked, setPicked] = useState<Picked[]>([]);
  const [over, setOver] = useState(false);
  const files = useRef<HTMLInputElement>(null);
  const folder = useRef<HTMLInputElement>(null);
  const busy = state.phase === 'listing' || state.phase === 'scanning';

  const drop = async (e: DragEvent) => {
    e.preventDefault();
    setOver(false);
    if (busy) return;
    try { setPicked(await droppedFiles(e.dataTransfer)); }
    catch { toast.error('Could not read what you dropped', { detail: 'Try "Choose folder" instead.' }); }
  };
  const unchecked = state.failed.length + state.results.filter((r) => r.partial).length;
  const percent = state.total ? Math.round((state.done / state.total) * 100) : 0;

  return (
    <div className={`stack ${s.panel}`}>
      <div className={`card stack ${s.panel}`}>
        <fieldset className={s.choices} disabled={busy}>
          <legend>What to scan</legend>
          {SOURCES.map(([key, line]) => (
            <label key={key} className={s.choice}>
              <input type="radio" name="scan-source" checked={source === key} onChange={() => setSource(key)} />
              <span><strong>{SOURCE_LABEL[key]}</strong><span>{line}</span></span>
            </label>
          ))}
        </fieldset>
        {source === 'computer' && (
          <div className={`${s.drop} ${over ? s.over : ''}`} onDragOver={(e) => { e.preventDefault(); setOver(true); }} onDragLeave={() => setOver(false)} onDrop={drop}>
            <p>{picked.length ? <strong>{picked.length.toLocaleString('en')} {picked.length === 1 ? 'file' : 'files'} ready</strong> : 'Drop files, a folder or a ZIP here'}</p>
            <div className={s.buttons}>
              <button type="button" disabled={busy} onClick={() => files.current?.click()}>Choose files</button>
              <button type="button" disabled={busy} onClick={() => folder.current?.click()}>Choose folder</button>
              {picked.length > 0 && <button type="button" className="ghost" disabled={busy} onClick={() => setPicked([])}>Clear</button>}
            </div>
            <input ref={files} type="file" multiple hidden aria-label="Files to scan" onChange={(e) => { setPicked(pickedFrom(e.target.files)); e.target.value = ''; }} />
            <input ref={folder} type="file" hidden aria-label="Folder to scan" {...({ webkitdirectory: '' } as object)} onChange={(e) => { setPicked(pickedFrom(e.target.files)); e.target.value = ''; }} />
          </div>
        )}
        <fieldset className={s.choices} disabled={busy}>
          <legend>How closely</legend>
          {MODES.map(([key, label, line]) => (
            <label key={key} className={s.choice}>
              <input type="radio" name="scan-mode" checked={mode === key} onChange={() => setMode(key)} />
              <span><strong>{label}</strong><span>{line}</span></span>
            </label>
          ))}
        </fieldset>
        <div className="form-actions">
          {busy ? <button type="button" disabled={state.stopped} onClick={stop}>Stop</button>
            : <button type="button" className="primary" disabled={source === 'computer' && picked.length === 0} onClick={() => run(source, mode, settings, picked)}>Start scan</button>}
        </div>
      </div>

      <ErrorNotice title="The scan could not finish" message={error} />
      {state.phase !== 'idle' && (
        <div className={`card stack ${s.panel}`}>
          <div role="status">
            {busy && state.stopped && 'Stopping…'}
            {state.phase === 'listing' && !state.stopped && 'Listing files…'}
            {state.phase === 'scanning' && !state.stopped && `Checking ${state.done.toLocaleString('en')} of ${state.total.toLocaleString('en')} files`}
            {state.phase === 'done' && `${state.stopped ? 'Stopped' : 'Finished'}: ${state.done.toLocaleString('en')} of ${state.total.toLocaleString('en')} files done${unchecked ? `, ${unchecked.toLocaleString('en')} not fully checked` : ''}`}
            {state.skipped > 0 && <span className="muted"> ({state.skipped.toLocaleString('en')} files or folders left out by your settings)</span>}
          </div>
          <div className={s.bar} role="progressbar" aria-label="Scan progress" aria-valuemin={0} aria-valuemax={100} aria-valuenow={percent}><div style={{ width: `${percent}%` }} /></div>
          {state.incomplete && <p className="notice">There were too many files to list in one go, so this scan does not cover all of them. In Settings, add folders you don’t need to “Trusted folders and files” so they are left out.</p>}
          {state.phase === 'done' && !state.stopped && state.total === 0 && <p className="muted">No files matched. Check the folders and file types in Settings.</p>}
        </div>
      )}
      {(state.results.length > 0 || state.failed.length > 0) && <ScanResults state={state} onTrust={onTrust} />}
    </div>
  );
}

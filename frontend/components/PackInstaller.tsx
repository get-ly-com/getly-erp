// Safe pack installer (migration 3050): Preview -> Approve -> Install, with resume when a step fails.
// The preview comes from the same database code that installs, so what is shown is what runs. Nothing is
// written until Install. Hides itself when the installer is not switched on yet (migration not applied).
import { useCallback, useEffect, useMemo, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export type PlanItem = { step: string; obj: string; label: string; action: 'add' | 'change' | 'exists' | 'conflict' | 'skip'; detail: string | null };
export type Step = { key: string; label: string; status?: 'pending' | 'done' | 'failed'; added?: number; changed?: number; kept?: number; error?: string | null };
type Preview = {
  kind: 'country' | 'industry'; code: string; name: string; pack_version: number; installed_version: number | null; installed_at: string | null;
  state: 'new' | 'same' | 'upgrade' | 'older'; blockers: string[]; warnings: string[]; can_install: boolean; open_run: string | null; open_status: 'approved' | 'running' | 'failed' | null;
  items: PlanItem[]; counts: Record<PlanItem['action'], number>; steps: Step[]; hash: string;
};
type RunResult = { id: string; status: 'done' | 'failed'; step?: string; error?: string; added?: number; changed?: number };

export const ACTION: Record<PlanItem['action'], { label: string; cls: string }> = {
  add: { label: 'Will add', cls: 'new' },
  change: { label: 'Will change', cls: 'pending' },
  exists: { label: 'Already there', cls: 'active' },
  conflict: { label: 'Yours is kept', cls: 'failed' },
  skip: { label: 'Not added', cls: 'cancelled' }
};

const STATE: Record<Preview['state'], string> = {
  new: 'Not installed yet',
  same: 'Installed at this version. Installing again only adds anything missing.',
  upgrade: 'A newer version of this pack is available.',
  older: 'The pack is now older than what you installed.'
};

export default function PackInstaller({ kind, code, onChanged }: { kind: 'country' | 'industry'; code: string; onChanged?: () => void }) {
  const [preview, setPreview] = useState<Preview | null>(null);
  const [hidden, setHidden] = useState(false);
  const [error, setError] = useState('');
  const [approved, setApproved] = useState<string | null>(null);
  const [note, setNote] = useState('');
  const [result, setResult] = useState<RunResult | null>(null);
  const [showKept, setShowKept] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setPreview(await rpc<Preview>('accounting', 'pack_preview', { p_kind: kind, p_code: code }));
      setError('');
    } catch (err: any) {
      if (err?.status === 501) setHidden(true);
      else setError(err.message);
    }
  }, [kind, code]);
  useEffect(() => { setPreview(null); setApproved(null); setResult(null); setHidden(false); load(); }, [load]);

  const groups = useMemo(() => {
    if (!preview) return [];
    return preview.steps.map((s) => ({ ...s, items: preview.items.filter((i) => i.step === s.key) })).filter((g) => g.items.length > 0);
  }, [preview]);

  if (hidden) return null;
  if (error && !preview) return <div className="card"><h3>Preview</h3><p className="muted">Couldn’t work out the preview: {error}</p></div>;
  if (!preview) return <div className="card"><h3>Preview</h3><p className="muted">Working out what this pack would change…</p></div>;

  const c = preview.counts;
  const nothingToDo = c.add === 0 && c.change === 0;

  const approve = () => run(async () => {
    try {
      const r = await rpc<{ id: string }>('accounting', 'pack_run_approve', { p_kind: kind, p_code: code, p_hash: preview.hash, p_note: note || null });
      setApproved(r.id);
      toast.success('Approved', { detail: 'Nothing has changed yet. Press Install to run it.' });
    } catch (err: any) {
      toast.error('Couldn’t approve it', { detail: err.message });
      load();
    }
  });
  const install = (runId: string) => run(async () => {
    try {
      const r = await rpc<RunResult>('accounting', 'pack_run_install', { p_run: runId });
      setResult(r);
      if (r.status === 'done') {
        toast.success('Installed', { detail: `${r.added || 0} added, ${r.changed || 0} setting(s) changed. You can undo it from History.` });
        setApproved(null);
        load();
      } else {
        toast.error(`Stopped at "${r.step}"`, { detail: 'The steps before it are kept. Fix the cause and press Resume.' });
      }
      onChanged?.();
    } catch (err: any) {
      toast.error('Couldn’t install it', { detail: err.message });
    }
  });
  const cancel = (runId: string) => run(async () => {
    try {
      await rpc('accounting', 'pack_run_undo', { p_run: runId, p_check_only: false });
      setApproved(null); setResult(null);
      toast.success('Cancelled');
      load(); onChanged?.();
    } catch (err: any) {
      toast.error('Couldn’t cancel it', { detail: err.message });
    }
  });

  const openRun = approved || preview.open_run;
  const resuming = result?.status === 'failed' || (!approved && preview.open_status === 'failed');

  return (
    <div className="card stack">
      <div>
        <h3>Preview: what installing {preview.name} would do</h3>
        <p className="muted small">
          Pack version {preview.pack_version}
          {preview.installed_version ? ` · you have version ${preview.installed_version}` : ''} · {STATE[preview.state]}
          {' '}Nothing is written until you install. Your own records are never overwritten.
        </p>
      </div>

      <p>
        <strong>{c.add}</strong> to add · <strong>{c.change}</strong> to change · <strong>{c.exists}</strong> already there
        {c.conflict ? <> · <strong>{c.conflict}</strong> where yours is kept</> : null}
        {c.skip ? <> · {c.skip} not added</> : null}
      </p>

      {preview.blockers.map((b) => <p key={b} className="small" style={{ margin: 0, color: 'var(--danger)' }}>{b}</p>)}
      {preview.warnings.map((w) => <p key={w} className="small" style={{ margin: 0, color: 'var(--warn)' }}>{w}</p>)}

      <div className="table-wrap">
        <table>
          <thead><tr><th>What</th><th>Result</th><th>Why</th></tr></thead>
          {groups.map((g) => {
            const rows = showKept ? g.items : g.items.filter((i) => i.action !== 'exists');
            return (
              <tbody key={g.key}>
                <tr><th colSpan={3} className="small">{g.label}</th></tr>
                {rows.map((i) => (
                  <tr key={i.obj}>
                    <td>{i.label}</td>
                    <td><span className={`badge ${ACTION[i.action].cls}`}>{ACTION[i.action].label}</span></td>
                    <td className="muted small">{i.detail || ''}</td>
                  </tr>
                ))}
                {rows.length === 0 && <tr><td colSpan={3} className="muted small">Everything here is already in place.</td></tr>}
              </tbody>
            );
          })}
        </table>
      </div>
      <button type="button" className="link small" onClick={() => setShowKept(!showKept)}>{showKept ? 'Hide' : 'Show'} what is already there</button>

      {result?.status === 'failed' && (
        <p className="small" style={{ margin: 0, color: 'var(--danger)' }}>Stopped at “{result.step}”: {result.error}. The steps before it are kept.</p>
      )}

      <div className="actions">
        {!openRun && (
          <>
            <input type="text" placeholder="Note for the history (optional)" value={note} maxLength={500} onChange={(e) => setNote(e.target.value)} aria-label="Note" />
            <button type="button" disabled={busy || !preview.can_install || nothingToDo} onClick={approve}
              title={nothingToDo ? 'Nothing to add or change' : undefined}>Approve this</button>
            <button type="button" className="ghost" disabled={busy} onClick={load}>Refresh preview</button>
          </>
        )}
        {openRun && (
          <>
            <button type="button" className="primary" disabled={busy} onClick={() => install(openRun)}>
              {busy ? 'Installing…' : resuming ? 'Resume install' : 'Install'}
            </button>
            <button type="button" className="ghost" disabled={busy} onClick={() => cancel(openRun)}>
              {resuming ? 'Undo what it did' : 'Cancel approval'}
            </button>
          </>
        )}
      </div>
      {nothingToDo && !openRun && <p className="muted small" style={{ margin: 0 }}>Nothing to add or change: everything in this pack is already in place.</p>}
    </div>
  );
}

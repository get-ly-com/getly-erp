// Pack install history with Undo (migration 3050). Undo removes only what that install added (or puts back a
// setting it changed), and only if nobody has used or edited it since; otherwise it lists what is in the way.
// Hides itself when the installer is not switched on yet.
import { Fragment, useCallback, useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import type { Step } from '@/components/PackInstaller';

type Run = {
  id: string; kind: 'country' | 'industry'; code: string; name: string; pack_version: number; from_version: number | null;
  status: 'approved' | 'running' | 'failed' | 'done' | 'undone' | 'cancelled'; steps: Step[]; note: string | null; last_error: string | null;
  approved_by: string | null; approved_at: string; installed_by: string | null; finished_at: string | null;
  undone_by: string | null; undone_at: string | null; added: number; changed: number;
};
type Legacy = { kind: string; code: string; version: number; installed_at: string };
type Blocker = { label: string; reason: string };
type Detail = { items: { step: string; label: string; action: string; undone: boolean; gone: boolean }[] };

const STATUS: Record<Run['status'], { label: string; cls: string }> = {
  approved: { label: 'Approved, not installed', cls: 'pending' }, running: { label: 'Running', cls: 'in_progress' },
  failed: { label: 'Stopped part way', cls: 'failed' }, done: { label: 'Installed', cls: 'active' },
  undone: { label: 'Undone', cls: 'cancelled' }, cancelled: { label: 'Cancelled', cls: 'cancelled' }
};
const day = (s: string | null) => (s ? new Date(s).toLocaleString() : '');

export default function PackHistory({ refresh = 0, onChanged }: { refresh?: number; onChanged?: () => void }) {
  const [data, setData] = useState<{ runs: Run[]; legacy: Legacy[] } | null>(null);
  const [hidden, setHidden] = useState(false);
  const [error, setError] = useState('');
  const [open, setOpen] = useState('');
  const [detail, setDetail] = useState<Detail | null>(null);
  const [blockers, setBlockers] = useState<{ run: Run; list: Blocker[] } | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc('accounting', 'pack_runs_list')); setError(''); } catch (err: any) {
      if (err?.status === 501) setHidden(true); else setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load, refresh]);
  useEffect(() => {
    setDetail(null);
    if (open) rpc<Detail>('accounting', 'pack_run_detail', { p_run: open }).then(setDetail).catch((err) => toast.error('Couldn’t open it', { detail: err.message }));
  }, [open]);

  if (hidden) return null;
  if (!data) return <div className="card"><p className="muted">{error || 'Loading history…'}</p></div>;

  const changed = () => { load(); onChanged?.(); if (open) setOpen(''); };

  const undo = (r: Run) => run(async () => {
    try {
      const check = await rpc<{ can_undo: boolean; blockers: Blocker[]; items?: number }>('accounting', 'pack_run_undo', { p_run: r.id, p_check_only: true });
      if (!check.can_undo) { setBlockers({ run: r, list: check.blockers }); return; }
      if (!(await confirmDialog(`Undo the ${r.name} install? This removes the ${check.items ?? 0} thing(s) it added or changed. Nothing you added yourself is touched.`,
        { confirmLabel: 'Undo install' }))) return;
      const res = await rpc<{ undone: boolean; removed?: number; restored?: number; blockers?: Blocker[] }>('accounting', 'pack_run_undo', { p_run: r.id, p_check_only: false });
      if (!res.undone) { setBlockers({ run: r, list: res.blockers || [] }); return; }
      toast.success('Undone', { detail: `${res.removed || 0} removed, ${res.restored || 0} put back.` });
      changed();
    } catch (err: any) { toast.error('Couldn’t undo it', { detail: err.message }); }
  });
  const resume = (r: Run) => run(async () => {
    try {
      const res = await rpc<{ status: string; step?: string; error?: string }>('accounting', 'pack_run_install', { p_run: r.id });
      if (res.status === 'done') toast.success('Installed'); else toast.error(`Stopped at "${res.step}"`, { detail: res.error });
      changed();
    } catch (err: any) { toast.error('Couldn’t resume it', { detail: err.message }); }
  });
  const cancel = (r: Run) => run(async () => {
    try { await rpc('accounting', 'pack_run_undo', { p_run: r.id }); toast.success('Cancelled'); changed(); }
    catch (err: any) { toast.error('Couldn’t cancel it', { detail: err.message }); }
  });

  return (
    <div className="stack">
      <div className="card table-wrap">
        <h3>Install history</h3>
        {data.runs.length === 0 ? <p className="muted">No installs through the preview yet. Open a pack, check the preview, then approve and install it.</p> : (
          <table>
            <thead><tr><th>Pack</th><th>Version</th><th>Status</th><th>Approved</th><th>What it did</th><th /></tr></thead>
            <tbody>
              {data.runs.map((r) => (
                <Fragment key={r.id}>
                  <tr>
                    <td>{r.kind === 'country' ? 'Country' : 'Industry'}: {r.name}{r.note ? <div className="muted small">{r.note}</div> : null}</td>
                    <td>{r.from_version ? `${r.from_version} → ` : ''}{r.pack_version}</td>
                    <td><span className={`badge ${STATUS[r.status].cls}`}>{STATUS[r.status].label}</span>
                      {r.status === 'failed' && r.last_error ? <div className="small" style={{ color: 'var(--danger)' }}>{r.last_error}</div> : null}
                      {r.undone_at ? <div className="muted small">by {r.undone_by} · {day(r.undone_at)}</div> : null}</td>
                    <td className="small">{r.approved_by}<div className="muted">{day(r.approved_at)}</div></td>
                    <td className="small">{r.added} added · {r.changed} changed</td>
                    <td className="actions">
                      <button type="button" className="link small" onClick={() => setOpen(open === r.id ? '' : r.id)}>{open === r.id ? 'Hide' : 'Details'}</button>
                      {r.status === 'failed' && <button type="button" className="small" disabled={busy} onClick={() => resume(r)}>Resume</button>}
                      {r.status === 'approved' && <button type="button" className="small" disabled={busy} onClick={() => resume(r)}>Install</button>}
                      {r.status === 'approved' && <button type="button" className="ghost small" disabled={busy} onClick={() => cancel(r)}>Cancel</button>}
                      {(r.status === 'done' || r.status === 'failed') && <button type="button" className="ghost small" disabled={busy} onClick={() => undo(r)}>Undo</button>}
                    </td>
                  </tr>
                  {open === r.id && (
                    <tr><td colSpan={6}>
                      <ol className="small" style={{ margin: '0 0 8px', paddingLeft: 18 }}>
                        {r.steps.map((s) => (
                          <li key={s.key}>{s.label}: {s.status === 'done' ? `done (${s.added || 0} added${s.changed ? `, ${s.changed} changed` : ''}${s.kept ? `, ${s.kept} kept as they were` : ''})`
                            : s.status === 'failed' ? <span style={{ color: 'var(--danger)' }}>failed: {s.error}</span> : 'not run yet'}</li>
                        ))}
                      </ol>
                      {!detail ? <p className="muted small">Loading…</p> : detail.items.length === 0 ? <p className="muted small">It did not add or change anything.</p> : (
                        <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
                          {detail.items.map((i, n) => (
                            <li key={n}>{i.action === 'insert' ? 'Added' : 'Changed'}: {i.label}
                              {i.undone ? <span className="muted"> (undone)</span> : i.gone ? <span className="muted"> (removed since)</span> : null}</li>
                          ))}
                        </ul>
                      )}
                    </td></tr>
                  )}
                </Fragment>
              ))}
            </tbody>
          </table>
        )}
        {data.legacy.length > 0 && (
          <p className="muted small" style={{ marginBottom: 0 }}>
            Installed before this history was kept (can’t be undone here): {data.legacy.map((l) => `${l.kind} ${l.code} v${l.version}`).join(', ')}.
          </p>
        )}
      </div>

      {blockers && (
        <Modal title="This install can’t be undone yet" onClose={() => setBlockers(null)}>
          <p>Nothing was changed. These things from the {blockers.run.name} install have been used or edited since, so removing them could lose your work:</p>
          <ul>{blockers.list.map((b, i) => <li key={i}><strong>{b.label}</strong>: {b.reason}</li>)}</ul>
          <p className="muted small">Remove the uses or put the edits back, then try again. Or keep the install.</p>
          <div className="actions"><button type="button" onClick={() => setBlockers(null)}>OK</button></div>
        </Modal>
      )}
    </div>
  );
}

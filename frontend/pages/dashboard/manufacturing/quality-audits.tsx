import { FormEvent, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ManufacturingNav from '@/components/ManufacturingNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { AUDIT_KIND, Options, removeRecord, txt, useQualityOverview } from '@/components/QualityKit';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function QualityAuditsPage() {
  return <AppShell><QualityAudits /></AppShell>;
}

function QualityAudits() {
  const canEdit = useAccount()?.canEdit;
  const { data, error, setError, load } = useQualityOverview();
  const [editing, setEditing] = useState<any>(null);
  const { run } = useSubmit();

  const del = (a: any) => run(async () => {
    try { await removeRecord('audit', a.id, `the audit "${a.title}"`, load); } catch (err: any) { setError(err.message); }
  });

  const audits = data?.audits || [];
  const late = audits.filter((a) => a.overdue).length;

  return (
    <>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Quality audits</h1>
          <p className="muted">Plan audits of your own work, your suppliers or for a certificate, then record the score and how many findings came out of each.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setEditing({})}>Plan an audit</button>}
      </div>
      <ErrorNotice message={error} onRetry={() => load()} />
      {late > 0 && <p className="muted" role="status">{late} audit{late === 1 ? ' is' : 's are'} past the planned date and not recorded as done.</p>}

      {!data ? (error ? null : <SkeletonTable rows={4} columns={6} />) : audits.length === 0 ? (
        <div className="card"><EmptyState icon="check" title="No audits planned" line="Plan the next internal, supplier or certification audit so it does not get missed." /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Audit</th><th>Type</th><th>Planned</th><th>Done</th><th>Score</th><th>Findings</th><th /></tr></thead>
            <tbody>
              {audits.map((a) => (
                <tr key={a.id}>
                  <td><strong>{a.title}</strong><div className="muted">{[a.area, a.auditor].filter(Boolean).join(' · ')}</div></td>
                  <td>{AUDIT_KIND[a.kind]}</td>
                  <td style={a.overdue ? { color: 'var(--danger)' } : undefined}>{formatDate(a.planned_on)}{a.overdue ? ' (late)' : ''}</td>
                  <td>{a.done_on ? formatDate(a.done_on) : 'Not yet'}</td>
                  <td>{a.score == null ? '—' : `${a.score}%`}</td>
                  <td>{a.findings}</td>
                  <td style={{ whiteSpace: 'nowrap' }}>
                    {canEdit && <button onClick={() => setEditing(a)}>Open</button>}
                    {canEdit && <button onClick={() => del(a)}>Delete</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {editing && <AuditForm audit={editing} onClose={() => setEditing(null)} onSaved={load} />}
    </>
  );
}

function AuditForm({ audit, onClose, onSaved }: { audit: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({
    title: txt(audit.title), kind: audit.kind || 'internal', area: txt(audit.area), auditor: txt(audit.auditor),
    planned_on: txt(audit.planned_on), done_on: txt(audit.done_on), score: txt(audit.score ?? ''),
    findings: txt(audit.findings ?? ''), notes: txt(audit.notes)
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((f) => ({ ...f, [k]: v }));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'qm_save_audit', { p_id: audit.id || null, p_data: form });
        toast.success('Audit saved', { detail: form.title });
        await onSaved();
        onClose();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={audit.id ? 'Audit' : 'Plan an audit'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Audit<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
          <label>Type<select value={form.kind} onChange={(e) => set('kind', e.target.value)}><Options map={AUDIT_KIND} /></select></label>
          <label>Area or supplier<input maxLength={200} value={form.area} onChange={(e) => set('area', e.target.value)} /></label>
          <label>Who audits<input maxLength={200} value={form.auditor} onChange={(e) => set('auditor', e.target.value)} /></label>
          <label>Planned for<input type="date" required value={form.planned_on} onChange={(e) => set('planned_on', e.target.value)} /></label>
          <label>Done on<input type="date" value={form.done_on} onChange={(e) => set('done_on', e.target.value)} /></label>
          <label>Score (0 to 100)<input type="number" min={0} max={100} step="any" value={form.score} onChange={(e) => set('score', e.target.value)} /></label>
          <label>Number of findings<input type="number" min={0} step={1} value={form.findings} onChange={(e) => set('findings', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={3} maxLength={4000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

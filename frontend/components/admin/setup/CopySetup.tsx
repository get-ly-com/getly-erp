import { useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import CompanyPicker from '@/components/admin/features/CompanyPicker';
import { formatDate } from '@/lib/api';
import { SETUP_PARTS, SetupCopy, SetupPart, SetupPreview, companiesApi, countsText } from '@/lib/platformCompanies';
import type { CompanyHit } from '@/lib/platformFeatures';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';
import { Banner, Section } from '../AdminKit';

const STATUS: Record<SetupCopy['status'], { text: string; badge: string }> = {
  waiting: { text: 'waiting for the owner', badge: 'pending' }, done: { text: 'added', badge: 'approved' },
  refused: { text: 'refused', badge: 'rejected' }, cancelled: { text: 'cancelled', badge: '' }
};

// Add one company's setup to another. Only what is missing is added; nothing already there is changed.
export default function CopySetup() {
  const [copies, setCopies] = useState<SetupCopy[] | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(() => companiesApi.copies().then((r) => { setCopies(r); setError(''); }).catch((err) => setError(err.message)), []);
  useEffect(() => { load(); }, [load]);
  const { busy, run } = useSubmit();
  const cancel = (id: string) => run(async () => {
    try { await companiesApi.cancelCopy(id); toast.success('Offer cancelled'); } catch (err: any) { toast.error(err.message); }
    await load();
  });
  return (
    <div className="card stack">
      <CopyForm onDone={load} />
      <Section title="Past copies">
        {error && <ErrorNotice message={error} onRetry={load} />}
        {!copies && !error && <Skeleton width="100%" height={48} />}
        {copies?.length === 0 && <p className="muted small" style={{ margin: 0 }}>Nothing copied yet.</p>}
        {copies?.map((c) => (
          <div key={c.id} className={a.rule}>
            <strong>{c.source} to {c.target}</strong><span className={`badge ${STATUS[c.status].badge}`}>{STATUS[c.status].text}</span>
            <span className="muted small">{formatDate(c.created_at)}{c.status === 'done' && ` · ${countsText(c.copied)}`}</span>
            {c.status === 'waiting' && <button type="button" className="small ghost" disabled={busy} onClick={() => cancel(c.id)}>Cancel<span className="sr-only"> the offer to {c.target}</span></button>}
          </div>
        ))}
      </Section>
    </div>
  );
}

function CopyForm({ onDone }: { onDone: () => Promise<unknown> }) {
  const [source, setSource] = useState<CompanyHit | null>(null);
  const [target, setTarget] = useState<CompanyHit | null>(null);
  const [preview, setPreview] = useState<SetupPreview | null>(null);
  const [parts, setParts] = useState<SetupPart[]>([]);
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    setPreview(null); setParts([]); setError('');
    if (!source || !target) return;
    let on = true;
    companiesApi.preview(source.tenant_id, target.tenant_id).then((r) => { if (on) setPreview(r); }).catch((err) => { if (on) setError(err.message); });
    return () => { on = false; };
  }, [source, target]);

  const send = () => run(async () => {
    if (!source || !target) return;
    try {
      const r = await companiesApi.copy(source.tenant_id, target.tenant_id, parts, note);
      toast.success(r.status === 'waiting' ? `${target.company} has been asked` : `Added: ${countsText(r.copied || {})}`);
      setTarget(null); setNote('');
      await onDone();
    } catch (err: any) { setError(err.message); }
  });
  const toggle = (key: SetupPart) => setParts(parts.includes(key) ? parts.filter((p) => p !== key) : [...parts, key]);

  return (
    <Section title="Copy a setup" line="Adds what the second company is missing. Nothing it already has is changed, and no customers, invoices or people are copied.">
      <div className={a.row}>
        <CompanyPicker id="setup-source" label="Copy from" value={source} onPick={setSource} />
        <CompanyPicker id="setup-target" label="Add to" value={target} onPick={setTarget} />
      </div>
      {error && <p role="alert" className="error">{error}</p>}
      {preview && !preview.allowed && <Banner tone="danger">You can copy from a test company, or between companies of the same customer. One customer’s setup is never given to another.</Banner>}
      {preview?.allowed && (
        <>
          {preview.source_currency !== preview.target_currency && <Banner tone="warn">These companies use different currencies ({preview.source_currency || 'not set'} and {preview.target_currency || 'not set'}). Prices are copied as they are, not converted.</Banner>}
          <fieldset style={{ border: 0, margin: 0, padding: 0 }}>
            <legend className="small">What to add</legend>
            {SETUP_PARTS.map((p) => (
              <label key={p.key} className="check" style={{ display: 'flex', gap: 8, alignItems: 'center', padding: '4px 0' }}>
                <input type="checkbox" checked={parts.includes(p.key)} disabled={!preview.source[p.key]} onChange={() => toggle(p.key)} />
                <span>{p.label}</span><span className="muted small">{preview.source[p.key] || 0} to copy, {preview.target[p.key] || 0} already there</span>
              </label>
            ))}
          </fieldset>
          {preview.asks_owner && <label>Note to the owner <span className="muted small">(optional)</span><input value={note} maxLength={500} onChange={(e) => setNote(e.target.value)} /></label>}
          <div><button type="button" className="primary" disabled={busy || parts.length === 0} onClick={send}>{preview.asks_owner ? 'Ask the owner' : 'Add now'}</button></div>
          <p className="muted small" style={{ margin: 0 }}>{preview.asks_owner ? 'This is a live company. Nothing is added until its owner agrees on their Access page.' : 'This is a test company, so it is added straight away.'}</p>
        </>
      )}
    </Section>
  );
}

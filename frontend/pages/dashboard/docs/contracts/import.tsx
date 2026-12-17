import Link from 'next/link';
import { ChangeEvent, DragEvent, FormEvent, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { currentTenantId, rpc } from '@/lib/db';
import { safeFileName } from '@/lib/people';
import { getSupabase } from '@/lib/supabase';
import { KIND_LABEL, errorText } from '@/lib/revenue';
import { Extracted, Field, HIGH, ReviewForm, extractContract, isConfident, toReviewForm } from '@/lib/contractExtract';
import { readContractFile, sha256Hex } from '@/lib/contractFileText';
import d from '@/styles/docs.module.css';

// Bulk import of old signed contracts (migration 8500). Files are read in this browser with plain rules; nothing
// becomes a contract until someone accepts it here.
export default function ContractImport() {
  return <AppShell><ImportApp /></AppShell>;
}

const BUCKET = 'contract-imports';
type Batch = { id: string; name: string; created_at: string; total: number; to_review: number; accepted: number };
type Item = {
  id: string; file_name: string; storage_path: string; size_bytes: number; fields: Partial<Extracted>; status: 'pending' | 'needs_ocr' | 'accepted' | 'rejected';
  contract_id: string | null; review_note: string | null; text_preview: string;
};
type Progress = { name: string; state: 'waiting' | 'reading' | 'saved' | 'ocr' | 'failed'; note?: string };

const STATUS: Record<Item['status'], [string, string]> = {
  pending: ['sent', 'To review'], needs_ocr: ['overdue', 'Scanned, type the terms'], accepted: ['paid', 'Contract made'], rejected: ['', 'Skipped'],
};
const PROGRESS: Record<Progress['state'], string> = { waiting: 'Waiting', reading: 'Reading…', saved: 'Read', ocr: 'Scanned, no text', failed: 'Not added' };

const shown = (f: Field<unknown> | undefined) => (f && f.value !== null && f.value !== undefined && f.value !== '' ? String(f.value) : '—');
const unsure = (f: Field<unknown> | undefined) => !!f && f.value !== null && f.confidence < HIGH;

function ImportApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const ourName = (account?.me as any)?.tenant?.name as string | undefined;
  const [batches, setBatches] = useState<Batch[] | null>(null);
  const [batchId, setBatchId] = useState('');
  const [items, setItems] = useState<Item[]>([]);
  const [error, setError] = useState('');
  const [progress, setProgress] = useState<Progress[]>([]);
  const [busy, setBusy] = useState(false);
  const [reviewing, setReviewing] = useState<Item | null>(null);
  const [dragging, setDragging] = useState(false);
  const input = useRef<HTMLInputElement>(null);

  const load = useCallback(async (batch = batchId) => {
    try {
      const res = await rpc<{ imports: Batch[]; items: Item[] }>('accounting', 'contract_import_list', { p_import: batch || null });
      setBatches(res.imports);
      setItems(res.items);
      if (!batch && res.imports[0]) setBatchId(res.imports[0].id);
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, [batchId]);
  useEffect(() => { load(); }, [load]);

  const addFiles = async (files: File[]) => {
    if (!files.length || busy) return;
    setBusy(true);
    setProgress(files.map((f) => ({ name: f.name, state: 'waiting' })));
    const mark = (i: number, state: Progress['state'], note?: string) => setProgress((p) => p.map((x, n) => (n === i ? { ...x, state, note } : x)));
    try {
      const tenant = await currentTenantId();
      const batch = await rpc<string>('accounting', 'contract_import_start', { p_name: `${files.length} file${files.length === 1 ? '' : 's'}, ${new Date().toLocaleDateString()}` });
      for (let i = 0; i < files.length; i += 1) {
        const file = files[i];
        mark(i, 'reading');
        try {
          const { buffer, text, type } = await readContractFile(file);
          const fields = extractContract(text, { ourNames: ourName ? [ourName] : [] });
          const path = `${tenant}/${batch}/${crypto.randomUUID()}-${safeFileName(file.name)}`.slice(0, 300);
          const { error: upErr } = await getSupabase().storage.from(BUCKET).upload(path, file, { upsert: false, contentType: type });
          if (upErr) throw new Error('The file could not be uploaded. Try again in a moment.');
          await rpc('accounting', 'contract_import_add', {
            p_import: batch, p_path: path, p_file_name: file.name.slice(0, 200), p_size: file.size,
            p_sha256: await sha256Hex(buffer), p_text: text, p_fields: fields, p_needs_ocr: fields.needs_ocr,
          });
          mark(i, fields.needs_ocr ? 'ocr' : 'saved');
        } catch (err) {
          mark(i, 'failed', errorText(err));
        }
      }
      setBatchId(batch);
      await load(batch);
    } catch (err) {
      toast.error('The import did not start', { detail: errorText(err) });
    } finally {
      setBusy(false);
    }
  };

  const choose = (e: ChangeEvent<HTMLInputElement>) => { const files = Array.from(e.target.files || []); e.target.value = ''; addFiles(files); };
  const drop = (e: DragEvent) => { e.preventDefault(); setDragging(false); if (canEdit) addFiles(Array.from(e.dataTransfer.files || [])); };

  const accept = async (item: Item, form: ReviewForm) => {
    await rpc('accounting', 'contract_import_accept', { p_item: item.id, p_data: form });
  };

  const confident = useMemo(() => items.filter((x) => x.status === 'pending' && isConfident(x.fields)), [items]);
  const acceptConfident = async () => {
    if (!(await confirmDialog(`Make ${confident.length} contract${confident.length === 1 ? '' : 's'} from the files we read clearly? You can still edit each one after.`))) return;
    setBusy(true);
    let made = 0;
    for (const item of confident) {
      try { await accept(item, toReviewForm(item.fields, item.file_name)); made += 1; } catch (err) { toast.error(`${item.file_name} was not made`, { detail: errorText(err) }); }
    }
    if (made) toast.success(`${made} contract${made === 1 ? '' : 's'} made`);
    setBusy(false);
    await load();
  };

  const skip = async (item: Item) => {
    if (!(await confirmDialog(`Skip ${item.file_name}? The file is kept but no contract is made.`))) return;
    try { await rpc('accounting', 'contract_import_reject', { p_item: item.id, p_note: null }); await load(); } catch (err) { toast.error('Not skipped', { detail: errorText(err) }); }
  };

  const openFile = async (item: Item) => {
    const tab = window.open('', '_blank');
    const { data, error: urlErr } = await getSupabase().storage.from(BUCKET).createSignedUrl(item.storage_path, 60);
    if (urlErr || !data) { tab?.close(); toast.error('The file could not be opened'); return; }
    if (tab) tab.location.href = data.signedUrl;
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>Import old contracts</h1>
        <p className="muted">Drop in your signed contracts. We read who each one is with, the dates, renewal and notice terms, and the value. You check them before anything is saved as a contract.</p>
      </div>
      <Link href="/dashboard/docs/contracts" className="button">Back to contracts</Link>
    </div>
  );
  if (error && !batches) return <div className={`stack ${d.page}`}><DocsNav />{head}<ErrorNotice title="Imports didn’t load" message={error} onRetry={() => load()} /></div>;

  const batch = batches?.find((b) => b.id === batchId);
  return (
    <div className={`stack ${d.page}`}>
      <DocsNav />
      {head}

      {canEdit && (
        <div className="card" onDragOver={(e) => { e.preventDefault(); setDragging(true); }} onDragLeave={() => setDragging(false)} onDrop={drop}
          style={{ borderStyle: 'dashed', textAlign: 'center', padding: '2rem', background: dragging ? 'var(--surface-2, #f4f6fb)' : undefined }}>
          <p style={{ margin: 0 }}><strong>Drop PDF, Word (.docx) or text files here</strong></p>
          <p className="muted small">Up to 20 MB each. Scanned PDFs with no text are kept, and you type their terms in. Nothing is sent to AI.</p>
          <input ref={input} type="file" multiple accept=".pdf,.docx,.txt" hidden onChange={choose} />
          <button className="primary" disabled={busy} aria-busy={busy} onClick={() => input.current?.click()}>{busy ? 'Reading files…' : 'Choose files'}</button>
        </div>
      )}

      {progress.length > 0 && (
        <div className="card">
          <h3 style={{ marginTop: 0 }}>This drop: {progress.filter((p) => p.state === 'saved' || p.state === 'ocr').length} of {progress.length} added</h3>
          <ul style={{ listStyle: 'none', padding: 0, margin: 0, display: 'grid', gap: 6 }}>
            {progress.map((p, i) => <li key={i}><span className={`badge ${p.state === 'failed' ? 'failed' : p.state === 'ocr' ? 'due' : p.state === 'saved' ? 'done' : 'waiting'}`}>{PROGRESS[p.state]}</span> · {p.name}{p.note ? <span className="muted small"> – {p.note}</span> : null}</li>)}
          </ul>
        </div>
      )}

      {batches && batches.length > 0 && (
        <label style={{ maxWidth: 420 }}>Import
          <select value={batchId} onChange={(e) => { setBatchId(e.target.value); load(e.target.value); }}>
            {batches.map((b) => <option key={b.id} value={b.id}>{b.name} · {b.to_review} to review, {b.accepted} made</option>)}
          </select>
        </label>
      )}

      {batches && batches.length === 0 && !progress.length && (
        <div className="card"><EmptyState compact icon="file" title="No imports yet" line="Drop in your old contracts above to start." /></div>
      )}

      {batch && items.length > 0 && (
        <div className="card table-wrap">
          <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: '1rem', flexWrap: 'wrap' }}>
            <p className="muted small" style={{ margin: 0 }}>Amber means we weren’t sure. Open it, check against the file, and fix before saving.</p>
            {canEdit && confident.length > 0 && <button disabled={busy} onClick={acceptConfident}>Make {confident.length} clear one{confident.length === 1 ? '' : 's'} into contracts</button>}
          </div>
          <table>
            <caption className="sr-only">Files in this import</caption>
            <thead><tr><th scope="col">File</th><th scope="col">With</th><th scope="col" className={d.hideSm}>Starts</th><th scope="col" className={d.hideSm}>Ends</th><th scope="col" className={d.hideSm}>Notice</th><th scope="col" className="num">Value</th><th scope="col">Status</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {items.map((x) => {
                const f = x.fields;
                const cell = (k: keyof Extracted, extra = '') => <span style={unsure(f[k] as Field<unknown>) ? { color: 'var(--warn, #b45309)', fontWeight: 600 } : undefined}>{shown(f[k] as Field<unknown>)}{extra && shown(f[k] as Field<unknown>) !== '—' ? extra : ''}</span>;
                const [cls, label] = STATUS[x.status];
                const open = x.status === 'pending' || x.status === 'needs_ocr';
                return (
                  <tr key={x.id}>
                    <td><button type="button" className="link" onClick={() => openFile(x)}>{x.file_name}</button></td>
                    <td>{cell('counterparty')}</td>
                    <td className={d.hideSm}>{cell('start_date')}</td>
                    <td className={d.hideSm}>{cell('end_date')}{f.auto_renew?.value ? <span className="muted small"> renews</span> : null}</td>
                    <td className={d.hideSm}>{cell('notice_days', ' days')}</td>
                    <td className="num">{f.currency?.value ? `${f.currency.value} ` : ''}{cell('value')}</td>
                    <td><span className={`badge ${cls}`}>{label}</span></td>
                    <td style={{ whiteSpace: 'nowrap' }}>
                      {x.contract_id && <Link href={`/dashboard/docs/contracts/${x.contract_id}`}>Open contract</Link>}
                      {open && canEdit && <><button className="small primary" onClick={() => setReviewing(x)}>Check</button> <button className="small" onClick={() => skip(x)}>Skip</button></>}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {reviewing && <ReviewDialog item={reviewing} onOpenFile={() => openFile(reviewing)} onClose={() => setReviewing(null)}
        onSave={async (form) => { await accept(reviewing, form); toast.success('Contract made'); setReviewing(null); await load(); }} />}
    </div>
  );
}

function ReviewDialog({ item, onSave, onClose, onOpenFile }: { item: Item; onSave: (f: ReviewForm) => Promise<void>; onClose: () => void; onOpenFile: () => void }) {
  const [form, setForm] = useState<ReviewForm>(() => toReviewForm(item.fields, item.file_name));
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const set = <K extends keyof ReviewForm>(k: K, v: ReviewForm[K]) => setForm((f) => ({ ...f, [k]: v }));
  const f = item.fields;
  // Under each field: where in the file we found it, amber when unsure
  const hint = (k: keyof Extracted) => {
    const x = f[k] as Field<unknown> | undefined;
    if (!x || x.value === null) return item.status === 'needs_ocr' ? null : <span className="muted small">Not found in the file</span>;
    return <span className="small" style={{ color: x.confidence < HIGH ? 'var(--warn, #b45309)' : 'var(--muted, #6b7280)' }}>{x.confidence < HIGH ? 'Not sure: ' : 'From: '}“{x.evidence}”</span>;
  };

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true);
    try { await onSave(form); } catch (err) { setError(errorText(err)); setBusy(false); }
  };

  return (
    <Modal title={`Check ${item.file_name}`} onClose={onClose} wide>
      <form onSubmit={submit} className="stack">
        {item.status === 'needs_ocr' && <p className="muted">This looks like a scan with no text we can read. Open the file and type the terms in.</p>}
        <p><button type="button" className="link" onClick={onOpenFile}>Open the file</button> to compare.</p>
        <div className="form-grid">
          <label>Title<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} />{hint('title')}</label>
          <label>Who it is with<input required maxLength={200} value={form.counterparty} onChange={(e) => set('counterparty', e.target.value)} />{hint('counterparty')}
            {f.parties?.value && f.parties.value.length > 1 && <span className="small">Parties found: {f.parties.value.map((p) => <button key={p} type="button" className="link" onClick={() => set('counterparty', p)} style={{ marginRight: 8 }}>{p}</button>)}</span>}
          </label>
          <label>Kind
            <select value={form.kind} onChange={(e) => set('kind', e.target.value as ReviewForm['kind'])}>
              {Object.entries(KIND_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>{hint('kind')}
          </label>
          <label>Starts<input type="date" value={form.start_date} onChange={(e) => set('start_date', e.target.value)} />{hint('start_date')}</label>
          <label>Ends<input type="date" value={form.end_date} onChange={(e) => set('end_date', e.target.value)} />{hint('end_date')}</label>
          <label>Notice (days)<input type="number" min="0" max="730" value={form.notice_days} onChange={(e) => set('notice_days', e.target.value)} />{hint('notice_days')}</label>
          <label className="check"><input type="checkbox" checked={form.auto_renew} onChange={(e) => set('auto_renew', e.target.checked)} /> Renews by itself</label>
          {form.auto_renew && <label>Renews for (months)<input type="number" min="1" max="120" value={form.renewal_months} onChange={(e) => set('renewal_months', e.target.value)} />{hint('renewal_months')}</label>}
          <label>Value<input type="number" min="0" step="0.01" value={form.value} onChange={(e) => set('value', e.target.value)} />{hint('value')}</label>
          <label>Currency<input maxLength={3} value={form.currency} onChange={(e) => set('currency', e.target.value.toUpperCase())} placeholder="Your base currency" /></label>
          <label>Governing law<input maxLength={120} value={form.governing_law} onChange={(e) => set('governing_law', e.target.value)} />{hint('governing_law')}</label>
        </div>
        {error && <p role="alert" style={{ color: 'var(--danger, #b91c1c)' }}>{error}</p>}
        <p className="muted small">Saving makes a signed contract: active, or ended if the end date has passed and it doesn’t renew. Its renewal and notice reminders start straight away.</p>
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save as contract'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

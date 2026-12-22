import { useEffect, useRef, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import { DOC_COLUMNS, select } from '@/components/DocsUi';
import { rpc } from '@/lib/db';
import type { RecordSource } from '@/lib/signPdf';
import d from '@/styles/docs.module.css';
import s from '@/styles/sign.module.css';

// Step one: what are people signing? A file, a PDF already in Documents, or an invoice, quote or contract.

export type SignSettings = {
  allow_invoice: boolean; allow_quote: boolean; allow_contract: boolean; allow_upload: boolean; remind_days: number; expire_days: number;
  image_types: string[]; wording: Record<string, string>; default_wording: Record<string, string>; email_ready: boolean; can_edit: boolean;
};
type Kind = 'upload' | 'documents' | RecordSource['type'];
const WHERE: Record<RecordSource['type'], string> = {
  quote: 'Only quotes marked as sent can go out for signing.', invoice: 'Drafts and cancelled invoices are left out.', contract: 'Only approved contracts can go out for signing.'
};

export default function SignSource({ settings, only, onFiles, onDocument, onRecord, busy }: {
  settings: SignSettings; only?: boolean; busy: boolean;
  onFiles: (files: File[]) => void; onDocument: (doc: any) => void; onRecord: (type: RecordSource['type'], id: string) => void;
}) {
  const options: { value: Kind; label: string }[] = [
    ...(settings.allow_upload ? [{ value: 'upload' as const, label: 'Upload' }] : []),
    { value: 'documents', label: 'Documents' },
    ...(only ? [] : [
      ...(settings.allow_quote ? [{ value: 'quote' as const, label: 'Quote' }] : []),
      ...(settings.allow_invoice ? [{ value: 'invoice' as const, label: 'Invoice' }] : []),
      ...(settings.allow_contract ? [{ value: 'contract' as const, label: 'Contract' }] : [])])
  ];
  const [kind, setKind] = useState<Kind>(options[0].value);
  const [query, setQuery] = useState('');
  const [list, setList] = useState<{ id: string; label: string; who: string; doc?: any }[] | null>(null);
  const [error, setError] = useState('');
  const [over, setOver] = useState(false);
  const input = useRef<HTMLInputElement>(null);

  useEffect(() => {
    if (kind === 'upload') return;
    let live = true;
    setList(null);
    const timer = setTimeout(() => {
      const words = query.trim().replace(/[%_\\]/g, (c) => `\\${c}`);
      const found = kind === 'documents'
        ? select('documents', DOC_COLUMNS, (q) => q.eq('mime_type', 'application/pdf').is('deleted_at', null).ilike('name', `%${words}%`).order('updated_at', { ascending: false }).limit(50))
          .then((docs) => docs.map((doc: any) => ({ id: doc.id, label: doc.name, who: '', doc })))
        : rpc<any[]>('docs', 'sign_sources', { p_type: kind, p_query: query });
      found.then((rows) => { if (live) { setList(rows); setError(''); } }).catch((err) => { if (live) { setList([]); setError(err.message); } });
    }, query ? 250 : 0);
    return () => { live = false; clearTimeout(timer); };
  }, [kind, query]);

  const types = ['pdf', ...settings.image_types];
  return (
    <div className={`card ${s.pick}`}>
      <h2 style={{ margin: 0 }}>What are people signing?</h2>
      <Segmented<Kind> label="Where the document comes from" value={kind} onChange={(k) => { setKind(k); setQuery(''); }} options={options} />
      {kind === 'upload' ? (
        <div className={`${d.drop} ${over ? d.dropOver : ''}`} onDragOver={(e) => { e.preventDefault(); setOver(true); }} onDragLeave={() => setOver(false)}
          onDrop={(e) => { e.preventDefault(); setOver(false); if (e.dataTransfer.files.length) onFiles([...e.dataTransfer.files]); }}>
          <strong>Drop a file here</strong>
          <span>{types.join(', ').toUpperCase()}. Up to 20 pages and 20 MB. Several files become one document.</span>
          <button type="button" disabled={busy} onClick={() => input.current?.click()}>{busy ? 'Opening…' : 'Choose files'}</button>
          <input ref={input} type="file" hidden multiple accept={types.map((t) => `.${t}`).join(',')} onChange={(e) => { if (e.target.files?.length) onFiles([...e.target.files]); e.target.value = ''; }} />
        </div>
      ) : (
        <>
          <input type="search" aria-label="Search" placeholder={kind === 'documents' ? 'Search PDFs by name' : 'Search by number or customer'} value={query} onChange={(e) => setQuery(e.target.value)} />
          {kind !== 'documents' && <p className="muted small" style={{ margin: 0 }}>{WHERE[kind]}</p>}
          <ErrorNotice message={error} />
          {!list ? <p className="muted" role="status">Loading…</p> : !list.length ? !error && <p className="muted">Nothing found.</p> : (
            <ul className={s.pickList}>
              {list.map((row) => (
                <li key={row.id}>
                  <button type="button" disabled={busy} onClick={() => (kind === 'documents' ? onDocument(row.doc) : onRecord(kind, row.id))}><span>{row.label}</span><span className="muted">{row.who}</span></button>
                </li>
              ))}
            </ul>
          )}
        </>
      )}
    </div>
  );
}

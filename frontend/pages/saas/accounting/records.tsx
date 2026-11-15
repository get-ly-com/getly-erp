import { FormEvent, useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { FilterPills, PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { parseCsv } from '@/lib/csv';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';

// Industry records: the checklists, logs and signed records each industry pack declares
// (HACCP checks, care plans, GMP batch records, meter readings, crate movements, damage photos...).
// Types come from the company's installed industry packs; signed records are locked and every change is logged.
export default function Records() {
  return <AppShell><RecordsApp /></AppShell>;
}

type Field = { key: string; label: string; type: 'text' | 'longtext' | 'number' | 'date' | 'check' | 'select'; options?: string[]; required?: boolean };
type RecType = { code: string; name: string; link: 'customer' | 'item' | 'none'; sign: boolean; photos: boolean; fields: Field[];
  balance?: { in: string; out: string; label: string }; delta?: { field: string; label: string }; pack_name: string };
type Status = 'all' | 'open' | 'done' | 'failed' | 'cancelled';
const STATUS: Record<string, string> = { open: 'Open', done: 'Done', failed: 'Failed', cancelled: 'Cancelled' };
const BUCKET = 'industry-records';

const show = (f: Field, v: any) => {
  if (v === null || v === undefined || v === '') return '—';
  if (f.type === 'check') return v ? 'Yes' : 'No';
  if (f.type === 'date') return formatDate(v);
  return String(v);
};

function RecordsApp() {
  const [start, setStart] = useState<any | null>(null);
  const [type, setType] = useState('');
  const [rows, setRows] = useState<any[] | null>(null);
  const [balances, setBalances] = useState<any[]>([]);
  const [search, setSearch] = useState('');
  const [status, setStatus] = useState<Status>('all');
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any | null>(null);
  const [openId, setOpenId] = useState<string | null>(null);
  const [importing, setImporting] = useState(false);
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc('commerce', 'ir_start').then((data) => {
      setStart(data);
      const fromUrl = typeof window !== 'undefined' ? new URLSearchParams(window.location.search).get('type') : null;
      const first = (data.types || []).find((t: RecType) => t.code === fromUrl) || data.types?.[0];
      if (first) setType(first.code);
      setError('');
    }).catch((err) => setError(err.message));
  }, []);

  const rt: RecType | undefined = useMemo(() => (start?.types || []).find((t: RecType) => t.code === type), [start, type]);

  const load = async () => {
    if (!type) return;
    try {
      const [list, bal] = await Promise.all([rpc<any[]>('commerce', 'ir_list', { p_type: type, p_search: search || null }),
        rt?.balance ? rpc<any[]>('commerce', 'ir_balances', { p_type: type }) : Promise.resolve([])]);
      setRows(list); setBalances(bal); setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { setRows(null); load(); }, [type]);
  useEffect(() => { const t = setTimeout(load, 300); return () => clearTimeout(t); }, [search]);

  const shown = (rows || []).filter((r) => status === 'all' || r.status === status);
  const open = (rows || []).find((r) => r.id === openId) || null;
  const canEdit = !!start?.can_edit;

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const saved = await rpc('commerce', 'ir_save', { p_id: editing.id || null, p_type: type, p_customer: editing.customer_id || null, p_item: editing.item_id || null,
          p_title: editing.title || null, p_data: editing.data || {}, p_status: editing.status || 'open', p_due: editing.due_on || null });
        toast.success(editing.id ? 'Record saved' : 'Record added', { detail: `${rt?.name} ${saved.number}` });
        setEditing(null); await load(); setOpenId(saved.id);
      } catch (err: any) { toast.error('Could not save the record', { detail: err.message }); }
    });
  };

  const sign = (meaning: string) => run(async () => {
    try { await rpc('commerce', 'ir_sign', { p_id: openId, p_meaning: meaning }); toast.success('Signed and locked'); await load(); }
    catch (err: any) { toast.error('Could not sign', { detail: err.message }); }
  });

  if (start && (start.types || []).length === 0) {
    return (
      <div className="stack">
        <AccountingNav />
        <PageHead title="Industry records" line="Checklists, logs and signed records for your industry." />
        <div className="card"><EmptyState icon="docs" title="No record types for your industry yet"
          line="Records come with industry packs such as food processing (HACCP checks), pharma (GMP batch records) or water supply (meter readings). Choose your industry in settings to switch them on." /></div>
      </div>
    );
  }

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title={rt?.name || 'Industry records'} line={rt ? `${rt.pack_name}. ${rt.sign ? 'Signing a record locks it; every change is kept in its history.' : 'Every change is kept in its history.'}` : 'Checklists, logs and signed records for your industry.'}>
        {canEdit && rt && <button onClick={() => setImporting(true)}>Import CSV</button>}
        {canEdit && rt && <button className="primary" onClick={() => setEditing({ status: 'open', data: {} })}>New {rt.name.toLowerCase()}</button>}
      </PageHead>
      {error && <p className="error">{error}</p>}

      {(start?.types || []).length > 1 && (
        <label className="field" style={{ maxWidth: 360 }}>Record type
          <select value={type} onChange={(e) => setType(e.target.value)}>
            {start.types.map((t: RecType) => <option key={t.code} value={t.code}>{t.name}</option>)}
          </select>
        </label>
      )}

      {rt?.balance && balances.length > 0 && (
        <div className="card table-wrap">
          <h2>{rt.balance.label}</h2>
          <table><thead><tr><th>Customer</th><th className="num">Balance</th></tr></thead>
            <tbody>{balances.map((b) => <tr key={b.customer_id}><td>{b.customer}</td><td className="num"><strong>{b.balance}</strong></td></tr>)}</tbody></table>
        </div>
      )}

      <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap', alignItems: 'center' }}>
        <input type="search" placeholder="Search records" aria-label="Search records" value={search} onChange={(e) => setSearch(e.target.value)} style={{ maxWidth: 280 }} />
        <FilterPills<Status> value={status} onChange={setStatus} label="Show"
          options={(['all', 'open', 'done', 'failed', 'cancelled'] as Status[]).map((id) => ({ id, label: id === 'all' ? 'All' : STATUS[id], count: id === 'all' ? undefined : (rows || []).filter((r) => r.status === id).length }))} />
      </div>

      {!rows || !rt ? (error ? null : <SkeletonTable rows={5} columns={5} />) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="docs" title={rows.length ? 'Nothing here' : `No ${rt.name.toLowerCase()} records yet`}
          line={rows.length ? 'Try another filter or search.' : 'Add the first one, or import a CSV.'}
          action={!rows.length && canEdit ? { label: `New ${rt.name.toLowerCase()}`, onClick: () => setEditing({ status: 'open', data: {} }) } : undefined} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>No.</th>{rt.link !== 'none' && <th>{rt.link === 'item' ? 'Item' : 'Customer'}</th>}
              {rt.fields.slice(0, 3).map((f) => <th key={f.key}>{f.label}</th>)}{rt.delta && <th className="num">{rt.delta.label}</th>}<th>Status</th><th>Added</th></tr></thead>
            <tbody>{shown.map((r) => (
              <tr key={r.id} onClick={() => setOpenId(r.id)} style={{ cursor: 'pointer' }}>
                <td><strong>{r.number}</strong>{r.locked && <span className="badge success" style={{ marginLeft: 6 }}>Signed</span>}</td>
                {rt.link !== 'none' && <td>{rt.link === 'item' ? (r.item || '—') : (r.customer || '—')}</td>}
                {rt.fields.slice(0, 3).map((f) => <td key={f.key} className="wrap">{show(f, r.data?.[f.key])}</td>)}
                {rt.delta && <td className="num">{r.data?._usage ?? '—'}</td>}
                <td><span className={`badge ${r.status === 'done' ? 'success' : r.status === 'failed' ? 'danger' : ''}`}>{STATUS[r.status]}</span></td>
                <td className="small">{formatDate(r.created_at)}</td>
              </tr>
            ))}</tbody>
          </table>
        </div>
      )}

      {editing && rt && (
        <Modal title={editing.id ? `Edit ${rt.name.toLowerCase()} ${editing.number}` : `New ${rt.name.toLowerCase()}`} onClose={() => setEditing(null)}>
          <form className="stack" onSubmit={save}>
            {rt.link === 'customer' && (
              <label className="field">Customer
                <select required value={editing.customer_id || ''} onChange={(e) => setEditing({ ...editing, customer_id: e.target.value })}>
                  <option value="">Choose…</option>
                  {start.customers.map((c: any) => <option key={c.id} value={c.id}>{c.name}{c.phone ? ` · ${c.phone}` : ''}</option>)}
                </select>
                {start.customers.length === 0 && <span className="muted small">Add a customer first under Customers.</span>}
              </label>
            )}
            {rt.link === 'item' && (
              <label className="field">Item
                <select required value={editing.item_id || ''} onChange={(e) => setEditing({ ...editing, item_id: e.target.value })}>
                  <option value="">Choose…</option>
                  {start.items.map((i: any) => <option key={i.id} value={i.id}>{i.name}{i.sku ? ` · ${i.sku}` : ''}</option>)}
                </select>
                {start.items.length === 0 && <span className="muted small">Add the item first under Inventory.</span>}
              </label>
            )}
            {rt.fields.map((f) => {
              const v = editing.data?.[f.key];
              const set = (val: any) => setEditing({ ...editing, data: { ...editing.data, [f.key]: val } });
              if (f.type === 'check') return <label key={f.key} className="check"><input type="checkbox" checked={!!v} onChange={(e) => set(e.target.checked)} /> {f.label}</label>;
              return (
                <label key={f.key} className="field">{f.label}{f.required ? '' : ' (optional)'}
                  {f.type === 'longtext' ? <textarea rows={4} required={f.required} value={v ?? ''} onChange={(e) => set(e.target.value)} />
                    : f.type === 'select' ? (
                      <select required={f.required} value={v ?? ''} onChange={(e) => set(e.target.value)}>
                        <option value="">Choose…</option>{(f.options || []).map((o) => <option key={o} value={o}>{o}</option>)}
                      </select>)
                    : <input type={f.type === 'number' ? 'number' : f.type === 'date' ? 'date' : 'text'} step={f.type === 'number' ? 'any' : undefined}
                        required={f.required} value={v ?? ''} onChange={(e) => set(f.type === 'number' && e.target.value !== '' ? Number(e.target.value) : e.target.value)} />}
                </label>
              );
            })}
            <label className="field">Due or review date (optional)<input type="date" value={editing.due_on || ''} onChange={(e) => setEditing({ ...editing, due_on: e.target.value })} /></label>
            <label className="field">Status
              <select value={editing.status} onChange={(e) => setEditing({ ...editing, status: e.target.value })}>
                {Object.entries(STATUS).map(([k, l]) => <option key={k} value={k}>{l}</option>)}
              </select>
            </label>
            <div className="actions"><button type="button" onClick={() => setEditing(null)}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button></div>
          </form>
        </Modal>
      )}

      {importing && rt && <ImportCsv rt={rt} onClose={() => setImporting(false)} onDone={() => { setImporting(false); load(); }} />}

      <RecordDrawer record={open} rt={rt} canEdit={canEdit} busy={busy} onClose={() => setOpenId(null)} onChanged={load}
        onEdit={() => { setEditing({ ...open }); setOpenId(null); }} onSign={sign} />
    </div>
  );
}

function RecordDrawer({ record, rt, canEdit, busy, onClose, onChanged, onEdit, onSign }: {
  record: any | null; rt?: RecType; canEdit: boolean; busy: boolean; onClose: () => void; onChanged: () => void; onEdit: () => void; onSign: (meaning: string) => void;
}) {
  const [history, setHistory] = useState<any[]>([]);
  const [urls, setUrls] = useState<Record<string, string>>({});
  const [meaning, setMeaning] = useState('');
  const [uploading, setUploading] = useState(false);

  useEffect(() => {
    if (!record) return;
    setMeaning(record.signatures?.length ? 'Approved' : 'Done by');
    rpc<any[]>('commerce', 'ir_history', { p_id: record.id }).then(setHistory).catch(() => setHistory([]));
    if (record.photos?.length) {
      getSupabase().storage.from(BUCKET).createSignedUrls(record.photos, 3600).then(({ data }) => {
        const out: Record<string, string> = {};
        for (const row of data || []) if (row.path && row.signedUrl) out[row.path] = row.signedUrl;
        setUrls(out);
      });
    } else setUrls({});
  }, [record?.id, record?.updated_at]);

  const upload = async (files: FileList | null) => {
    if (!files?.length || !record) return;
    setUploading(true);
    try {
      const tenant = await currentTenantId();
      for (const file of Array.from(files)) {
        const ext = (file.name.split('.').pop() || 'jpg').toLowerCase().replace(/[^a-z0-9]/g, '');
        const path = `${tenant}/${record.id}/${Date.now()}-${Math.random().toString(36).slice(2, 8)}.${ext}`;
        const { error } = await getSupabase().storage.from(BUCKET).upload(path, file, { contentType: file.type || undefined, upsert: false });
        if (error) throw new Error('The file did not upload. Pictures and PDFs up to 8 MB.');
        await rpc('commerce', 'ir_photo', { p_id: record.id, p_path: path, p_add: true });
      }
      toast.success('Added'); onChanged();
    } catch (err: any) { toast.error('Could not add the file', { detail: err.message }); }
    finally { setUploading(false); }
  };

  if (!rt) return null;
  return (
    <Drawer open={!!record} title={record ? `${rt.name} ${record.number}` : ''} subtitle={record ? (record.customer || record.item || record.title || '') : ''} onClose={onClose}
      footer={record && canEdit ? (
        <div className="actions" style={{ width: '100%' }}>
          {!record.locked && <button onClick={onEdit}>Edit</button>}
          {rt.sign && (
            <span style={{ display: 'flex', gap: 8, marginLeft: 'auto' }}>
              <input aria-label="Signature meaning" value={meaning} onChange={(e) => setMeaning(e.target.value)} style={{ width: 140 }} />
              <button className="primary" disabled={busy} onClick={() => onSign(meaning)}>{record.locked ? 'Add approval' : 'Sign and lock'}</button>
            </span>
          )}
        </div>
      ) : undefined}>
      {record && (
        <div className="stack">
          <dl className="details">
            {rt.fields.map((f) => <div key={f.key}><dt>{f.label}</dt><dd style={{ whiteSpace: f.type === 'longtext' ? 'pre-wrap' : undefined }}>{show(f, record.data?.[f.key])}</dd></div>)}
            {rt.delta && <div><dt>{rt.delta.label}</dt><dd>{record.data?._usage ?? 'First reading'}{record.data?._previous != null && <span className="muted"> (last reading {record.data._previous})</span>}</dd></div>}
            <div><dt>Status</dt><dd>{STATUS[record.status]}</dd></div>
            {record.due_on && <div><dt>Due</dt><dd>{formatDate(record.due_on)}</dd></div>}
          </dl>

          {record.signatures?.length > 0 && (
            <div><h3>Signatures</h3>
              <ul className="plain">{record.signatures.map((s: any, n: number) => <li key={n}><strong>{s.meaning}</strong>: {s.name} · {new Date(s.at).toLocaleString()}</li>)}</ul>
              <p className="muted small">This record is locked. To correct it, add a new record.</p>
            </div>
          )}

          {rt.photos && (
            <div><h3>Photos and files</h3>
              <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                {(record.photos || []).map((p: string) => urls[p] ? (
                  p.endsWith('.pdf') ? <a key={p} href={urls[p]} target="_blank" rel="noreferrer">PDF</a>
                    : <a key={p} href={urls[p]} target="_blank" rel="noreferrer"><img src={urls[p]} alt="" style={{ width: 96, height: 96, objectFit: 'cover', borderRadius: 8 }} /></a>
                ) : null)}
              </div>
              {canEdit && <label className="field">Add photos or PDFs<input type="file" accept="image/*,application/pdf" capture="environment" multiple disabled={uploading} onChange={(e) => upload(e.target.files)} /></label>}
            </div>
          )}

          <div><h3>History</h3>
            <ul className="plain small">{history.map((h, n) => <li key={n}>{new Date(h.at).toLocaleString()} · {h.by || 'Someone'} · {h.action.replace('_', ' ')}</li>)}</ul>
          </div>
        </div>
      )}
    </Drawer>
  );
}

function ImportCsv({ rt, onClose, onDone }: { rt: RecType; onClose: () => void; onDone: () => void }) {
  const [rows, setRows] = useState<any[] | null>(null);
  const [result, setResult] = useState<any | null>(null);
  const { busy, run } = useSubmit();
  const linkCols = rt.link === 'customer' ? ['customer', 'phone'] : rt.link === 'item' ? ['sku'] : [];
  const columns = [...linkCols, ...rt.fields.map((f) => f.key), 'status'];

  const read = async (file?: File) => {
    if (!file) return;
    const table = parseCsv(await file.text()).filter((r) => r.some((c) => c.trim()));
    if (table.length < 2) { toast.error('The file needs a header row and at least one row'); return; }
    const head = table[0].map((h) => h.trim().toLowerCase().replace(/\s+/g, '_'));
    setRows(table.slice(1).map((r) => Object.fromEntries(head.map((h, n) => [h, (r[n] ?? '').trim()]))));
  };
  const go = () => run(async () => {
    try { setResult(await rpc('commerce', 'ir_import', { p_type: rt.code, p_rows: rows })); }
    catch (err: any) { toast.error('Import failed', { detail: err.message }); }
  });

  return (
    <Modal title={`Import ${rt.name.toLowerCase()} records`} onClose={onClose}>
      <div className="stack">
        <p className="muted">Use a CSV with these columns: <code>{columns.join(', ')}</code>. Up to 2000 rows at a time.{rt.link === 'customer' ? ' New customer names are added as customers.' : ''}</p>
        {!result && <input type="file" accept=".csv,text/csv" onChange={(e) => read(e.target.files?.[0])} />}
        {rows && !result && <p><strong>{rows.length}</strong> rows ready.</p>}
        {result && (
          <div>
            <p><strong>{result.saved}</strong> of {result.rows} rows saved.</p>
            {result.failed.length > 0 && <ul className="plain small">{result.failed.slice(0, 50).map((f: any) => <li key={f.row}>Row {f.row + 1}: {f.error}</li>)}</ul>}
          </div>
        )}
        <div className="actions">
          {result ? <button className="primary" onClick={onDone}>Done</button> : (<>
            <button type="button" onClick={onClose}>Cancel</button>
            <button className="primary" disabled={!rows?.length || busy} onClick={go}>{busy ? 'Importing…' : 'Import'}</button></>)}
        </div>
      </div>
    </Modal>
  );
}

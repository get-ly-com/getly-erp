import { FormEvent, useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { FilterPills, PageHead, rowOpener } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import Stat from '@/components/ui/Stat';
import x from '@/styles/industryScreens.module.css';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { parseCsv } from '@/lib/csv';
import { currentTenantId, rpc } from '@/lib/db';
import { NestingPanel, SharePanel } from '@/components/RecordsExtras';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';

// Industry records: the checklists, logs and signed records each industry pack declares
// (HACCP checks, care plans, GMP batch records, meter readings, crate movements, damage photos...).
// Types come from the company's installed industry packs; signed records are locked and every change is logged.
export default function Records() {
  return <AppShell><RecordsApp /></AppShell>;
}

type Field = { key: string; label: string; type: 'text' | 'longtext' | 'number' | 'date' | 'datetime' | 'check' | 'select'; options?: string[]; required?: boolean };
type RecType = { code: string; name: string; link: 'customer' | 'item' | 'none'; sign: boolean; photos: boolean; fields: Field[];
  balance?: { in?: string; out: string; label: string }; delta?: { field: string; label: string }; pack_name: string };
type Status = 'all' | 'late' | 'open' | 'done' | 'failed' | 'cancelled';
const STATUS: Record<string, string> = { open: 'Open', done: 'Done', failed: 'Failed', cancelled: 'Cancelled' };
const BUCKET = 'industry-records';

const show = (f: Field, v: any) => {
  if (v === null || v === undefined || v === '') return '—';
  if (f.type === 'check') return v ? 'Yes' : 'No';
  if (f.type === 'date') return formatDate(v);
  if (f.type === 'datetime') { const d = new Date(String(v)); return isNaN(d.getTime()) ? String(v) : d.toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }); }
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

  const boot = () => {
    rpc('commerce', 'ir_start').then((data) => {
      setStart(data);
      const fromUrl = typeof window !== 'undefined' ? new URLSearchParams(window.location.search).get('type') : null;
      const first = (data.types || []).find((t: RecType) => t.code === fromUrl) || data.types?.[0];
      if (first) setType(first.code);
      setError('');
    }).catch((err) => setError(err.message));
  };
  useEffect(boot, []);
  // Keep the chosen record type in the address so the screen can be bookmarked and shared.
  useEffect(() => {
    if (!type || typeof window === 'undefined') return;
    const url = new URL(window.location.href);
    if (url.searchParams.get('type') === type) return;
    url.searchParams.set('type', type);
    window.history.replaceState(window.history.state, '', url.toString());
  }, [type]);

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

  const today = new Date().toISOString().slice(0, 10);
  const isLate = (r: any) => r.status === 'open' && !!r.due_on && String(r.due_on).slice(0, 10) < today;
  const lateCount = (rows || []).filter(isLate).length;
  const openCount = (rows || []).filter((r) => r.status === 'open').length;
  const failedCount = (rows || []).filter((r) => r.status === 'failed').length;
  const unsigned = rt?.sign ? (rows || []).filter((r) => r.status === 'done' && !r.locked).length : 0;
  const shown = (rows || []).filter((r) => status === 'all' || (status === 'late' ? isLate(r) : r.status === status));
  const filtered = !!search || status !== 'all';
  const clearFilters = () => { setSearch(''); setStatus('all'); };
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
      {error && <ErrorNotice title="Records didn’t load" message={error} onRetry={() => { setError(''); if (start) load(); else boot(); }} />}

      {rt && rows && rows.length > 0 && (
        <section className={x.attention} aria-label="What needs attention">
          <Stat label="Past due" value={lateCount} tone={lateCount ? 'bad' : 'good'} note={lateCount ? 'Open past their due date' : 'Nothing overdue'} />
          <Stat label="Open" value={openCount} note="Still to finish" />
          {failedCount > 0 && <Stat label="Failed" value={failedCount} tone="bad" note="Need follow-up" />}
          {rt.sign && <Stat label="Done, not signed" value={unsigned} tone={unsigned ? 'warn' : undefined} note={unsigned ? 'Sign to lock them' : 'All signed'} />}
        </section>
      )}

      {(start?.types || []).length > 1 && (
        <label className="field" style={{ maxWidth: 360 }}>Record type
          <select value={type} onChange={(e) => setType(e.target.value)}>
            {Array.from(new Set<string>(start.types.map((t: RecType) => t.pack_name))).map((g) => (
              <optgroup key={g} label={g}>
                {start.types.filter((t: RecType) => t.pack_name === g).map((t: RecType) => <option key={t.code} value={t.code}>{t.name}</option>)}
              </optgroup>))}
          </select>
        </label>
      )}

      {rt?.balance && balances.length > 0 && (
        <div className="card table-wrap">
          <h2>{rt.balance.label}</h2>
          <table><thead><tr><th>{rt.link === 'item' ? 'Item' : 'Customer'}</th><th className="num">Total</th></tr></thead>
            <tbody>{balances.map((b) => <tr key={b.customer_id}><td>{b.customer}</td><td className={`num ${x.num}`}><strong>{Number(b.balance).toLocaleString()}</strong></td></tr>)}</tbody></table>
        </div>
      )}

      {rt?.delta && <TariffPanel rt={rt} canEdit={canEdit} onBilled={load} />}

      <div className={x.toolbar}>
        <input type="search" placeholder={`Search ${rt ? rt.name.toLowerCase() : 'records'}`} aria-label="Search records" value={search} onChange={(e) => setSearch(e.target.value)} />
        <FilterPills<Status> value={status} onChange={setStatus} label="Show"
          options={(['all', 'late', 'open', 'done', 'failed', 'cancelled'] as Status[]).filter((id) => id !== 'late' || lateCount > 0).map((id) => ({ id, label: id === 'all' ? 'All' : id === 'late' ? 'Past due' : STATUS[id], count: id === 'all' ? rows?.length : id === 'late' ? lateCount : (rows || []).filter((r) => r.status === id).length }))} />
        <span className="sr-only" role="status" aria-live="polite">{rows ? `${shown.length} ${shown.length === 1 ? 'record' : 'records'} shown` : ''}</span>
      </div>

      {!rows || !rt ? (error ? null : <SkeletonTable rows={5} columns={5} />) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="docs" title={filtered ? 'No records match' : `No ${rt.name.toLowerCase()} records yet`}
          line={filtered ? 'Nothing matches this search or filter.' : 'Add the first one, or import a CSV.'}
          action={filtered ? { label: 'Clear filters', onClick: clearFilters } : canEdit ? { label: `New ${rt.name.toLowerCase()}`, onClick: () => setEditing({ status: 'open', data: {} }) } : undefined} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>No.</th>{rt.link !== 'none' && <th>{rt.link === 'item' ? 'Item' : 'Customer'}</th>}
              {rt.fields.slice(0, 3).map((f, i) => <th key={f.key} className={i ? x.lowValue : undefined}>{f.label}</th>)}{rt.delta && <th className="num">{rt.delta.label}</th>}<th>Status</th><th className={x.lowValue}>Due</th></tr></thead>
            <tbody>{shown.map((r) => (
              <tr key={r.id} {...rowOpener(() => setOpenId(r.id))} aria-label={`Open ${rt.name.toLowerCase()} ${r.number}`}>
                <td><strong>{r.number}</strong>{r.locked && <span className="badge success" style={{ marginLeft: 6 }}>Signed</span>}</td>
                {rt.link !== 'none' && <td>{rt.link === 'item' ? (r.item || '—') : (r.customer || '—')}</td>}
                {rt.fields.slice(0, 3).map((f, i) => <td key={f.key} className={`wrap ${i ? x.lowValue : ''}`}>{show(f, r.data?.[f.key])}</td>)}
                {rt.delta && <td className="num">{r.data?._usage ?? '—'}</td>}
                <td><span className={`badge ${r.status === 'done' ? 'success' : r.status === 'failed' || isLate(r) ? 'danger' : ''}`}>{isLate(r) ? 'Past due' : STATUS[r.status]}</span></td>
                <td className={`small ${x.lowValue}`}>{r.due_on ? <span className={isLate(r) ? x.due : undefined}>{formatDate(r.due_on)}</span> : <span className="muted">Added {formatDate(r.created_at)}</span>}</td>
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
                <label key={f.key} className="field">{f.label}{f.required ? <span aria-hidden="true"> *</span> : ' (optional)'}
                  {f.type === 'longtext' ? <textarea rows={4} required={f.required} value={v ?? ''} onChange={(e) => set(e.target.value)} />
                    : f.type === 'select' ? (
                      <select required={f.required} value={v ?? ''} onChange={(e) => set(e.target.value)}>
                        <option value="">Choose…</option>{(f.options || []).map((o) => <option key={o} value={o}>{o}</option>)}
                      </select>)
                    : <input type={f.type === 'number' ? 'number' : f.type === 'date' ? 'date' : f.type === 'datetime' ? 'datetime-local' : 'text'} step={f.type === 'number' ? 'any' : undefined}
                        required={f.required} value={f.type === 'datetime' && v ? String(v).slice(0, 16).replace(' ', 'T') : v ?? ''} onChange={(e) => set(f.type === 'number' && e.target.value !== '' ? Number(e.target.value) : e.target.value)} />}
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

          {rt.code === 'cutting_list' && <NestingPanel record={record} />}

          {rt.photos && canEdit && <SharePanel record={record} onChanged={onChanged} />}

          {record.billed_invoice_id && <p className="muted small">Billed on an invoice. <a href={`/saas/accounting/invoice/${record.billed_invoice_id}`}>Open invoice</a></p>}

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

// Price bands for usage readings and the "bill unbilled usage" run (preview first, then invoices)
function TariffPanel({ rt, canEdit, onBilled }: { rt: RecType; canEdit: boolean; onBilled: () => void }) {
  const [tariff, setTariff] = useState<any | null | undefined>(undefined);
  const [form, setForm] = useState<any | null>(null);
  const [preview, setPreview] = useState<any | null>(null);
  const { busy, run } = useSubmit();

  const load = () => rpc('commerce', 'ir_tariff_get', { p_type: rt.code }).then(setTariff).catch(() => setTariff(null));
  useEffect(() => { load(); }, [rt.code]);

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const tiers = form.tiers.map((b: any, n: number) => ({ upto: n === form.tiers.length - 1 ? null : Number(b.upto), rate: Number(b.rate) }));
        setTariff(await rpc('commerce', 'ir_tariff_save', { p_type: rt.code, p_unit: form.unit, p_fixed: Number(form.fixed_charge || 0), p_tiers: tiers, p_due_days: Number(form.due_days || 14) }));
        setForm(null); toast.success('Tariff saved');
      } catch (err: any) { toast.error('Could not save the tariff', { detail: err.message }); }
    });
  };
  const bill = (confirm: boolean) => run(async () => {
    try {
      const result = await rpc('commerce', 'ir_bill', { p_type: rt.code, p_confirm: confirm });
      if (confirm) { toast.success(`${result.invoices} invoice${result.invoices === 1 ? '' : 's'} raised`); setPreview(null); onBilled(); }
      else setPreview(result);
    } catch (err: any) { toast.error(confirm ? 'Could not raise the invoices' : 'Could not work out the bills', { detail: err.message }); }
  });

  if (tariff === undefined) return null;
  const startForm = () => setForm(tariff ? { ...tariff, tiers: tariff.tiers.map((b: any) => ({ upto: b.upto ?? '', rate: b.rate })) }
    : { unit: 'units', fixed_charge: 0, due_days: 14, tiers: [{ upto: 10, rate: 1 }, { upto: '', rate: 1.5 }] });
  const total = (preview?.customers || []).reduce((s: number, c: any) => s + Number(c.total), 0);

  return (
    <div className="card stack">
      <div style={{ display: 'flex', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap', alignItems: 'baseline' }}>
        <div>
          <h2 style={{ margin: 0 }}>Tariff and billing</h2>
          {tariff ? (
            <p className="muted small" style={{ margin: 0 }}>
              {Number(tariff.fixed_charge) > 0 && `Fixed ${tariff.fixed_charge} · `}
              {tariff.tiers.map((b: any, n: number) => `${n === 0 ? 0 : tariff.tiers[n - 1].upto}${b.upto == null ? '+' : `–${b.upto}`} ${tariff.unit} at ${b.rate}`).join(' · ')}
              {` · due in ${tariff.due_days} days`}
            </p>
          ) : <p className="muted small" style={{ margin: 0 }}>Set price bands to bill customers for what they use.</p>}
        </div>
        <div style={{ display: 'flex', gap: 8 }}>
          {canEdit && <button onClick={startForm}>{tariff ? 'Edit tariff' : 'Set tariff'}</button>}
          {canEdit && tariff && <button className="primary" disabled={busy} onClick={() => bill(false)}>Bill unbilled usage</button>}
        </div>
      </div>

      {preview && (
        preview.customers.length === 0 ? <p className="muted">Nothing to bill: every reading with usage is already on an invoice.</p> : (
          <div className="stack">
            <div className="table-wrap"><table>
              <thead><tr><th>Customer</th><th className="num">Readings</th><th className="num">Usage</th><th className="num">Bill</th></tr></thead>
              <tbody>{preview.customers.map((c: any) => <tr key={c.customer_id}><td>{c.customer}</td><td className="num">{c.readings}</td><td className="num">{c.usage} {tariff.unit}</td><td className="num"><strong>{Number(c.total).toFixed(2)}</strong></td></tr>)}</tbody>
            </table></div>
            <div className="actions">
              <button onClick={() => setPreview(null)}>Cancel</button>
              <button className="primary" disabled={busy} onClick={() => bill(true)}>Raise {preview.customers.filter((c: any) => c.total > 0).length} invoices ({total.toFixed(2)})</button>
            </div>
          </div>
        )
      )}

      {form && (
        <Modal title="Tariff" onClose={() => setForm(null)}>
          <form className="stack" onSubmit={save}>
            <label className="field">Unit<input value={form.unit} onChange={(e) => setForm({ ...form, unit: e.target.value })} placeholder="m3, kWh, litres" /></label>
            <label className="field">Fixed charge per bill<input type="number" step="any" min="0" value={form.fixed_charge} onChange={(e) => setForm({ ...form, fixed_charge: e.target.value })} /></label>
            <div className="stack">
              <strong>Price bands</strong>
              {form.tiers.map((b: any, n: number) => {
                const last = n === form.tiers.length - 1;
                const setBand = (k: string, v: string) => setForm({ ...form, tiers: form.tiers.map((x: any, i: number) => (i === n ? { ...x, [k]: v } : x)) });
                return (
                  <div key={n} style={{ display: 'flex', gap: 8, alignItems: 'end' }}>
                    <label className="field">{last ? 'Everything above' : 'Up to'}{last ? <input disabled value={n === 0 ? 0 : form.tiers[n - 1].upto} /> : <input type="number" step="any" required value={b.upto} onChange={(e) => setBand('upto', e.target.value)} />}</label>
                    <label className="field">Price per unit<input type="number" step="any" min="0" required value={b.rate} onChange={(e) => setBand('rate', e.target.value)} /></label>
                    {form.tiers.length > 1 && <button type="button" className="ghost" aria-label="Remove band" onClick={() => setForm({ ...form, tiers: form.tiers.filter((_: any, i: number) => i !== n) })}>Remove</button>}
                  </div>
                );
              })}
              {form.tiers.length < 12 && <button type="button" className="ghost" onClick={() => setForm({ ...form, tiers: [...form.tiers.slice(0, -1), { upto: '', rate: form.tiers[form.tiers.length - 1].rate }, form.tiers[form.tiers.length - 1]] })}>Add band</button>}
            </div>
            <label className="field">Invoice due after (days)<input type="number" min="0" max="120" value={form.due_days} onChange={(e) => setForm({ ...form, due_days: e.target.value })} /></label>
            <div className="actions"><button type="button" onClick={() => setForm(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}


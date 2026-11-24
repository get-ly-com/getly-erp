import { FormEvent, useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { DrawerHero, DrawerSection, FilterPills, PageHead, rowOpener } from '@/components/AccountingKit';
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
import { currentTenantId, rpc, rpcMaybe } from '@/lib/db';
import { DoorPanel, FamilyPanel, NestingPanel, SharePanel, SupplierFeed } from '@/components/RecordsExtras';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';

// Industry records: the checklists, logs and signed records each industry pack declares
// (HACCP checks, care plans, GMP batch records, meter readings, crate movements, damage photos...).
// Types come from the company's installed industry packs; signed records are locked and every change is logged.
export default function Records() {
  return <AppShell><RecordsApp /></AppShell>;
}

type Field = { key: string; label: string; type: 'text' | 'longtext' | 'number' | 'date' | 'datetime' | 'check' | 'select'; options?: string[]; required?: boolean };
type RecType = { code: string; name: string; link: 'customer' | 'item' | 'none'; sign: boolean; photos: boolean; family?: boolean; fields: Field[];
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
  const [feeding, setFeeding] = useState(false);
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
  const canEdit = rt ? (rt as any).can_edit ?? !!start?.can_edit : !!start?.can_edit;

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
        {canEdit && rt?.code === 'supplier_rate' && <button onClick={() => setFeeding(true)}>Supplier feed</button>}
        {canEdit && rt?.code === 'supplier_rate' && <button onClick={() => setFeeding(true)}>Supplier feed</button>}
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

      {feeding && <SupplierFeed onClose={() => setFeeding(false)} onDone={load} />}
      {importing && rt && <ImportCsv rt={rt} onClose={() => setImporting(false)} onDone={() => { setImporting(false); load(); }} />}

      <RecordDrawer record={open} rt={rt} canEdit={canEdit} busy={busy} onClose={() => setOpenId(null)} onChanged={load}
        onEdit={() => { setEditing({ ...open }); setOpenId(null); }} onSign={sign} />
    </div>
  );
}

function RecordDrawer({ record, rt, canEdit, busy, onClose, onChanged, onEdit, onSign }: {
  record: any | null; rt?: RecType; canEdit: boolean; busy: boolean; onClose: () => void; onChanged: () => void; onEdit: () => void; onSign: (meaning: string) => void;
}) {
  const [history, setHistory] = useState<any[] | null>(null);
  const [historyError, setHistoryError] = useState('');
  const [urls, setUrls] = useState<Record<string, string>>({});
  const [meaning, setMeaning] = useState('');
  const [uploading, setUploading] = useState(0);

  const loadHistory = () => {
    if (!record) return;
    setHistory(null); setHistoryError('');
    rpc<any[]>('commerce', 'ir_history', { p_id: record.id }).then(setHistory).catch((err) => { setHistory([]); setHistoryError(err.message); });
  };

  useEffect(() => {
    if (!record) return;
    setMeaning(record.signatures?.length ? 'Approved' : 'Done by');
    loadHistory();
    if (record.photos?.length) {
      getSupabase().storage.from(BUCKET).createSignedUrls(record.photos, 3600).then(({ data }) => {
        const out: Record<string, string> = {};
        for (const row of data || []) if (row.path && row.signedUrl) out[row.path] = row.signedUrl;
        setUrls(out);
      });
    } else setUrls({});
  }, [record?.id, record?.updated_at]); // eslint-disable-line react-hooks/exhaustive-deps

  const upload = async (files: FileList | null) => {
    if (!files?.length || !record) return;
    const list = Array.from(files);
    setUploading(list.length);
    try {
      const tenant = await currentTenantId();
      for (const file of list) {
        const ext = (file.name.split('.').pop() || 'jpg').toLowerCase().replace(/[^a-z0-9]/g, '');
        const path = `${tenant}/${record.id}/${Date.now()}-${Math.random().toString(36).slice(2, 8)}.${ext}`;
        const { error } = await getSupabase().storage.from(BUCKET).upload(path, file, { contentType: file.type || undefined, upsert: false });
        if (error) throw new Error(`${file.name} did not upload. Pictures and PDFs up to 8 MB.`);
        await rpc('commerce', 'ir_photo', { p_id: record.id, p_path: path, p_add: true });
      }
      toast.success(list.length === 1 ? 'File added' : `${list.length} files added`); onChanged();
    } catch (err: any) { toast.error('Could not add the file', { detail: err.message }); }
    finally { setUploading(0); }
  };

  // Signing locks the record for good, so say so and ask first.
  const signNow = () => {
    const text = record.locked
      ? `Add your approval as "${meaning}" to ${rt?.name.toLowerCase()} ${record.number}?`
      : `Sign ${rt?.name.toLowerCase()} ${record.number} as "${meaning}"? It will be locked and can no longer be edited.`;
    if (window.confirm(text)) onSign(meaning);
  };

  if (!rt) return null;
  const today = new Date().toISOString().slice(0, 10);
  const late = record && record.status === 'open' && record.due_on && String(record.due_on).slice(0, 10) < today;
  const files: string[] = record?.photos || [];
  const next = !record ? null
    : late ? { tone: 'danger', text: `Past due since ${formatDate(record.due_on)}. Finish it or move the due date.` }
    : record.status === 'failed' ? { tone: 'danger', text: 'Marked failed. Record the follow-up, or add a new record once it is fixed.' }
    : rt.sign && record.status === 'done' && !record.locked ? { tone: 'warn', text: 'Done but not signed. Sign it to lock it.' }
    : record.locked ? { tone: 'good', text: 'Signed and locked. To correct it, add a new record.' }
    : record.status === 'open' ? { tone: '', text: record.due_on ? `Due ${formatDate(record.due_on)}.` : 'Open. Set a due date so it shows up when late.' }
    : null;

  return (
    <Drawer open={!!record} title={record ? `${rt.name} ${record.number}` : ''} subtitle={record ? (record.customer || record.item || record.title || '') : ''} onClose={onClose}
      footer={record && canEdit ? (
        <div className={x.drawerFoot}>
          {!record.locked && <button type="button" onClick={onEdit}>Edit</button>}
          {rt.sign && (
            <div className={x.signRow}>
              <label className="field">Sign as
                <input value={meaning} onChange={(e) => setMeaning(e.target.value)} list="sign-meanings" required />
                <datalist id="sign-meanings"><option value="Done by" /><option value="Checked by" /><option value="Approved" /><option value="Reviewed" /></datalist>
              </label>
              <button type="button" className="primary" disabled={busy || !meaning.trim()} aria-busy={busy} onClick={signNow}>
                {busy ? 'Signing…' : record.locked ? 'Add approval' : 'Sign and lock'}
              </button>
            </div>
          )}
        </div>
      ) : undefined}>
      {record && (
        <div className="stack">
          <DrawerHero label={rt.name} value={record.number}
            pill={<span className={`badge ${record.status === 'done' ? 'success' : record.status === 'failed' || late ? 'danger' : ''}`}>{late ? 'Past due' : STATUS[record.status]}{record.locked ? ' · Signed' : ''}</span>}
            line={`Added ${formatDate(record.created_at)}${record.due_on ? ` · Due ${formatDate(record.due_on)}` : ''}`} />

          {next && <p className={`${x.callout} ${next.tone ? x[next.tone] : ''}`} role="note">{next.text}</p>}

          <DrawerSection title="Details">
            <dl className={x.facts}>
              {rt.fields.map((f) => (
                <div key={f.key}><dt>{f.label}</dt>
                  <dd className={f.type === 'number' ? x.num : undefined} style={{ whiteSpace: f.type === 'longtext' ? 'pre-wrap' : undefined }}>{show(f, record.data?.[f.key])}</dd></div>))}
              {rt.delta && <div><dt>{rt.delta.label}</dt><dd className={x.num}>{record.data?._usage ?? 'First reading'}{record.data?._previous != null && <span className="muted"> (last reading {record.data._previous})</span>}</dd></div>}
            </dl>
          </DrawerSection>

          {record.signatures?.length > 0 && (
            <DrawerSection title="Signatures">
              <ol className={x.timeline}>{record.signatures.map((s: any, n: number) => (
                <li key={n}><strong>{s.meaning}</strong> · {s.name}<br /><time className="muted small" dateTime={s.at}>{new Date(s.at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })}</time></li>))}</ol>
            </DrawerSection>
          )}

          {rt.photos && (
            <DrawerSection title={`Photos and files${files.length ? ` (${files.length})` : ''}`}>
              {files.length === 0 ? <p className="muted small">No photos or files yet.{canEdit ? ' Add a picture of the work or a signed PDF.' : ''}</p> : (
                <ul className={x.thumbs}>
                  {files.map((p, n) => (
                    <li key={p}>{urls[p] ? (
                      p.endsWith('.pdf')
                        ? <a href={urls[p]} target="_blank" rel="noreferrer" className={x.pdf}>PDF {n + 1}<span className="sr-only"> (opens in a new tab)</span></a>
                        : <a href={urls[p]} target="_blank" rel="noreferrer"><img src={urls[p]} alt={`Photo ${n + 1} of ${rt.name.toLowerCase()} ${record.number}`} loading="lazy" width={96} height={96} /></a>
                    ) : <span className={x.thumbWait} aria-label="Loading file" />}</li>))}
                </ul>
              )}
              {canEdit && (
                <label className={`button ${x.fileButton}`} aria-disabled={uploading > 0}>
                  {uploading ? `Uploading ${uploading} ${uploading === 1 ? 'file' : 'files'}…` : 'Add photos or PDFs'}
                  <input type="file" className="sr-only" accept="image/*,application/pdf" capture="environment" multiple disabled={uploading > 0} onChange={(e) => { upload(e.target.files); e.target.value = ''; }} />
                </label>
              )}
              <span className="sr-only" role="status" aria-live="polite">{uploading ? 'Uploading' : ''}</span>
            </DrawerSection>
          )}

          {rt.code === 'cutting_list' && <NestingPanel record={record} />}

          {rt.photos && canEdit && <SharePanel record={record} onChanged={onChanged} />}

          {rt.family && canEdit && record.customer_id && <FamilyPanel customerId={record.customer_id} />}

          {rt.code === 'door_access' && <DoorPanel canManage={canEdit} />}

          {record.billed_invoice_id && <p className="muted small">Billed on an invoice. <a href={`/dashboard/accounting/invoice/${record.billed_invoice_id}`}>Open invoice</a></p>}

          <DrawerSection title="History">
            {historyError ? <ErrorNotice title="History didn’t load" message={historyError} onRetry={loadHistory} />
              : !history ? <div role="status" aria-label="Loading history"><SkeletonTable rows={3} columns={2} /></div>
              : history.length === 0 ? <p className="muted small">No changes recorded yet.</p>
              : <ol className={x.timeline}>{history.map((h, n) => (
                  <li key={n}><strong>{String(h.action).replace(/_/g, ' ')}</strong> · {h.by || 'Someone'}<br /><time className="muted small" dateTime={h.at}>{new Date(h.at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })}</time></li>))}</ol>}
          </DrawerSection>
        </div>
      )}
    </Drawer>
  );
}

function ImportCsv({ rt, onClose, onDone }: { rt: RecType; onClose: () => void; onDone: () => void }) {
  const [rows, setRows] = useState<any[] | null>(null);
  const [head, setHead] = useState<string[]>([]);
  const [fileName, setFileName] = useState('');
  const [readError, setReadError] = useState('');
  const [result, setResult] = useState<any | null>(null);
  const { busy, run } = useSubmit();
  const linkCols = rt.link === 'customer' ? ['customer', 'phone'] : rt.link === 'item' ? ['sku'] : [];
  const columns = [...linkCols, ...rt.fields.map((f) => f.key), 'status'];
  const needed = [...(rt.link === 'customer' ? ['customer'] : rt.link === 'item' ? ['sku'] : []), ...rt.fields.filter((f) => f.required).map((f) => f.key)];
  const missing = rows ? needed.filter((c) => !head.includes(c)) : [];
  const unknown = rows ? head.filter((c) => !columns.includes(c)) : [];

  const template = () => {
    const blob = new Blob([`${columns.join(',')}\n`], { type: 'text/csv' });
    const a = document.createElement('a');
    a.href = URL.createObjectURL(blob); a.download = `${rt.code}-template.csv`; a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 1000);
  };

  const read = async (file?: File) => {
    if (!file) return;
    setFileName(file.name); setReadError(''); setRows(null);
    const table = parseCsv(await file.text()).filter((r) => r.some((c) => c.trim()));
    if (table.length < 2) { setReadError('The file needs a header row and at least one row of data.'); return; }
    if (table.length > 2001) { setReadError(`The file has ${(table.length - 1).toLocaleString()} rows. Import up to 2,000 at a time.`); return; }
    const h = table[0].map((c) => c.trim().toLowerCase().replace(/\s+/g, '_'));
    setHead(h);
    setRows(table.slice(1).map((r) => Object.fromEntries(h.map((c, n) => [c, (r[n] ?? '').trim()]))));
  };
  const go = () => run(async () => {
    try { setResult(await rpc('commerce', 'ir_import', { p_type: rt.code, p_rows: rows })); }
    catch (err: any) { toast.error('Import failed', { detail: err.message }); }
  });

  const shownCols = head.filter((c) => columns.includes(c)).slice(0, 4);

  return (
    <Modal title={`Import ${rt.name.toLowerCase()} records`} onClose={onClose}>
      <div className="stack">
        {!result && (
          <>
            <ol className={x.steps}>
              <li>Download the template, or use your own CSV with these column names: <code>{columns.join(', ')}</code>.{needed.length ? <> Required: <code>{needed.join(', ')}</code>.</> : null}</li>
              <li>Up to 2,000 rows at a time.{rt.link === 'customer' ? ' New customer names are added as customers.' : ''}</li>
            </ol>
            <div className={x.toolbar}>
              <button type="button" onClick={template}>Download template</button>
              <label className={`button ${x.fileButton}`}>{fileName ? 'Choose another file' : 'Choose CSV file'}
                <input type="file" className="sr-only" accept=".csv,text/csv" onChange={(e) => { read(e.target.files?.[0]); e.target.value = ''; }} />
              </label>
              {fileName && <span className="muted small">{fileName}</span>}
            </div>
          </>
        )}

        <div role="status" aria-live="polite">
          {readError && <p className={`${x.callout} ${x.danger}`}>{readError}</p>}
          {rows && !result && (
            <p><strong>{rows.length.toLocaleString()}</strong> {rows.length === 1 ? 'row' : 'rows'} ready to import.</p>
          )}
          {result && (
            <p className={`${x.callout} ${result.failed.length ? x.warn : x.good}`}>
              <strong>{result.saved.toLocaleString()}</strong> of {result.rows.toLocaleString()} rows saved.{result.failed.length ? ` ${result.failed.length} need fixing; correct them in the file and import just those rows again.` : ' All rows imported.'}
            </p>
          )}
        </div>

        {rows && !result && missing.length > 0 && (
          <p className={`${x.callout} ${x.danger}`} role="alert">Missing required {missing.length === 1 ? 'column' : 'columns'}: <code>{missing.join(', ')}</code>. Add {missing.length === 1 ? 'it' : 'them'} to the header row and choose the file again.</p>
        )}
        {rows && !result && unknown.length > 0 && (
          <p className={`${x.callout} ${x.warn}`}>These columns will be ignored: <code>{unknown.join(', ')}</code>.</p>
        )}

        {rows && !result && shownCols.length > 0 && (
          <div className="table-wrap">
            <table>
              <caption className="sr-only">First rows of {fileName}</caption>
              <thead><tr><th scope="col" className="num">Row</th>{shownCols.map((c) => <th key={c} scope="col">{c}</th>)}</tr></thead>
              <tbody>{rows.slice(0, 5).map((r, n) => <tr key={n}><td className="num">{n + 1}</td>{shownCols.map((c) => <td key={c} className="wrap">{r[c] || <span className="muted">—</span>}</td>)}</tr>)}</tbody>
            </table>
            {rows.length > 5 && <p className="muted small">Showing the first 5 of {rows.length.toLocaleString()} rows.</p>}
          </div>
        )}

        {result?.failed.length > 0 && (
          <div className="table-wrap">
            <table>
              <caption className="sr-only">Rows that were not saved</caption>
              <thead><tr><th scope="col" className="num">Row</th><th scope="col">Problem</th></tr></thead>
              <tbody>{result.failed.slice(0, 50).map((f: any) => <tr key={f.row}><td className="num">{f.row + 1}</td><td className="wrap">{f.error}</td></tr>)}</tbody>
            </table>
            {result.failed.length > 50 && <p className="muted small">Showing the first 50 of {result.failed.length} problems.</p>}
          </div>
        )}

        <div className="actions">
          {result ? <button type="button" className="primary" onClick={onDone}>Done</button> : (<>
            <button type="button" onClick={onClose}>Cancel</button>
            <button type="button" className="primary" disabled={!rows?.length || missing.length > 0 || busy} aria-busy={busy} onClick={go}>
              {busy ? 'Importing…' : rows?.length ? `Import ${rows.length.toLocaleString()} ${rows.length === 1 ? 'row' : 'rows'}` : 'Import'}
            </button></>)}
        </div>
      </div>
    </Modal>
  );
}

// Price bands for usage readings and the "bill unbilled usage" run (preview first, then invoices)

// What one customer would pay for `use` units: fixed charge plus each band's share.
const priceFor = (use: number, fixed: number, tiers: { upto: number | null; rate: number }[]) => {
  let left = use, from = 0, sum = fixed;
  for (const b of tiers) {
    const span = b.upto == null ? left : Math.max(0, Math.min(left, b.upto - from));
    sum += span * b.rate; left -= span; from = b.upto ?? from;
    if (left <= 0) break;
  }
  return sum;
};

function TariffPanel({ rt, canEdit, onBilled }: { rt: RecType; canEdit: boolean; onBilled: () => void }) {
  const [tariff, setTariff] = useState<any | null | undefined>(undefined);
  const [loadError, setLoadError] = useState('');
  const [form, setForm] = useState<any | null>(null);
  const [preview, setPreview] = useState<any | null>(null);
  const [example, setExample] = useState('25');
  const { busy, run } = useSubmit();

  const load = () => { setLoadError(''); rpcMaybe('commerce', 'ir_tariff_get', { p_type: rt.code }).then(setTariff).catch((err) => { setTariff(null); setLoadError(err.message); }); };
  useEffect(() => { setPreview(null); load(); }, [rt.code]); // eslint-disable-line react-hooks/exhaustive-deps

  // Each band must end above the one before it; the last band has no end.
  const bandError = (n: number) => {
    if (!form || n === form.tiers.length - 1) return '';
    const v = form.tiers[n].upto;
    if (v === '' || v === null) return '';
    const prev = n === 0 ? 0 : Number(form.tiers[n - 1].upto);
    return Number(v) <= prev ? `Must be more than ${prev}` : '';
  };
  const formTiers = () => (form?.tiers || []).map((b: any, n: number) => ({ upto: n === form.tiers.length - 1 ? null : Number(b.upto), rate: Number(b.rate) }));
  const hasBandError = !!form && form.tiers.some((_: any, n: number) => !!bandError(n));

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (hasBandError) { toast.error('Fix the price bands first', { detail: 'Each band must end above the one before it.' }); return; }
    run(async () => {
      try {
        setTariff(await rpc('commerce', 'ir_tariff_save', { p_type: rt.code, p_unit: form.unit, p_fixed: Number(form.fixed_charge || 0), p_tiers: formTiers(), p_due_days: Number(form.due_days || 14) }));
        setForm(null); setPreview(null); toast.success('Tariff saved', { detail: 'New bills use these prices. Invoices already raised do not change.' });
      } catch (err: any) { toast.error('Could not save the tariff', { detail: err.message }); }
    });
  };
  const bill = (confirm: boolean) => run(async () => {
    try {
      const result = await rpc('commerce', 'ir_bill', { p_type: rt.code, p_confirm: confirm });
      if (confirm) { toast.success(`${result.invoices} invoice${result.invoices === 1 ? '' : 's'} raised`, { detail: 'They are in Invoices, ready to send.' }); setPreview(null); onBilled(); }
      else setPreview(result);
    } catch (err: any) { toast.error(confirm ? 'Could not raise the invoices' : 'Could not work out the bills', { detail: err.message }); }
  });

  if (loadError) return <ErrorNotice title="Tariff didn’t load" message={loadError} onRetry={load} />;
  if (tariff === undefined) return <div className="card" role="status" aria-label="Loading tariff"><SkeletonTable rows={2} columns={3} /></div>;

  const startForm = () => setForm(tariff ? { ...tariff, tiers: tariff.tiers.map((b: any) => ({ upto: b.upto ?? '', rate: b.rate })) }
    : { unit: 'units', fixed_charge: 0, due_days: 14, tiers: [{ upto: 10, rate: 1 }, { upto: '', rate: 1.5 }] });
  const billable = (preview?.customers || []).filter((c: any) => Number(c.total) > 0);
  const total = billable.reduce((s: number, c: any) => s + Number(c.total), 0);
  const fmt = (v: any) => Number(v || 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  const from = (tiers: any[], n: number) => (n === 0 ? 0 : tiers[n - 1].upto);
  const exampleUse = Number(example);

  return (
    <section className="card stack" aria-labelledby="tariff-title">
      <div className={x.panelHead}>
        <div>
          <h2 id="tariff-title" style={{ margin: 0 }}>Tariff and billing</h2>
          <p className="muted small" style={{ margin: 0 }}>{tariff
            ? `Customers pay for what they use, read from each ${rt.name.toLowerCase()}. Invoices are due ${tariff.due_days} days after billing.`
            : 'Set price bands to bill customers for what they use.'}</p>
        </div>
        {canEdit && (
          <div className={x.toolbar}>
            <button type="button" onClick={startForm}>{tariff ? 'Edit tariff' : 'Set tariff'}</button>
            {tariff && !preview && <button type="button" className="primary" disabled={busy} aria-busy={busy} onClick={() => bill(false)}>{busy ? 'Working out bills…' : 'Bill unbilled usage'}</button>}
          </div>
        )}
      </div>

      {tariff && (
        <div className="table-wrap">
          <table>
            <caption className="sr-only">Price bands</caption>
            <thead><tr><th scope="col">Usage ({tariff.unit})</th><th scope="col" className="num">Price per {tariff.unit}</th></tr></thead>
            <tbody>
              {tariff.tiers.map((b: any, n: number) => (
                <tr key={n}><td>{b.upto == null ? `Above ${from(tariff.tiers, n)}` : `${from(tariff.tiers, n)} to ${b.upto}`}</td><td className="num">{fmt(b.rate)}</td></tr>))}
              {Number(tariff.fixed_charge) > 0 && <tr><td>Fixed charge on every bill</td><td className="num">{fmt(tariff.fixed_charge)}</td></tr>}
            </tbody>
          </table>
        </div>
      )}

      <div role="status" aria-live="polite">
        {preview && (preview.customers.length === 0
          ? <p className={`${x.callout} ${x.good}`}>Nothing to bill: every reading with usage is already on an invoice.</p>
          : <p className={`${x.callout} ${x.warn}`}><strong>{billable.length}</strong> {billable.length === 1 ? 'invoice' : 'invoices'} totalling <strong className={x.num}>{fmt(total)}</strong> will be raised. Check the amounts, then confirm. Nothing is invoiced yet.</p>)}
      </div>

      {preview && preview.customers.length > 0 && (
        <div className="stack">
          <div className="table-wrap"><table>
            <caption className="sr-only">Bills to raise</caption>
            <thead><tr><th scope="col">Customer</th><th scope="col" className={`num ${x.lowValue}`}>Readings</th><th scope="col" className="num">Usage</th><th scope="col" className="num">Bill</th></tr></thead>
            <tbody>{preview.customers.map((c: any) => (
              <tr key={c.customer_id}><td>{c.customer}{Number(c.total) <= 0 && <span className="badge" style={{ marginLeft: 6 }}>No charge</span>}</td>
                <td className={`num ${x.lowValue}`}>{c.readings}</td><td className="num">{Number(c.usage).toLocaleString()} {tariff.unit}</td><td className="num"><strong>{fmt(c.total)}</strong></td></tr>))}</tbody>
            <tfoot><tr><th scope="row">Total</th><td className={x.lowValue} /><td /><td className="num"><strong>{fmt(total)}</strong></td></tr></tfoot>
          </table></div>
          <div className="actions">
            <button type="button" onClick={() => setPreview(null)}>Cancel</button>
            <button type="button" className="primary" disabled={busy || billable.length === 0} aria-busy={busy} onClick={() => bill(true)}>
              {busy ? 'Raising invoices…' : `Raise ${billable.length} ${billable.length === 1 ? 'invoice' : 'invoices'}`}
            </button>
          </div>
        </div>
      )}

      {form && (
        <Modal title={tariff ? 'Edit tariff' : 'Set tariff'} onClose={() => setForm(null)}>
          <form className="stack" onSubmit={save} noValidate={false}>
            <div className={x.two}>
              <label className="field">Unit of usage<input value={form.unit} required onChange={(e) => setForm({ ...form, unit: e.target.value })} placeholder="m3, kWh, litres" /></label>
              <label className="field">Fixed charge per bill<input type="number" inputMode="decimal" step="any" min="0" value={form.fixed_charge} onChange={(e) => setForm({ ...form, fixed_charge: e.target.value })} /></label>
            </div>
            <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
              <legend><strong>Price bands</strong> <span className="muted small">Each band prices only the usage inside it.</span></legend>
              {form.tiers.map((b: any, n: number) => {
                const last = n === form.tiers.length - 1;
                const err = bandError(n);
                const setBand = (k: string, v: string) => setForm({ ...form, tiers: form.tiers.map((t: any, i: number) => (i === n ? { ...t, [k]: v } : t)) });
                return (
                  <div key={n} className={x.band}>
                    <span className={x.bandName}>Band {n + 1}<span className="muted small"> · from {n === 0 ? 0 : form.tiers[n - 1].upto || '…'}</span></span>
                    <label className="field">{last ? 'Up to' : `Up to (${form.unit || 'units'})`}
                      {last ? <input disabled value="No limit" />
                        : <input type="number" inputMode="decimal" step="any" required value={b.upto} aria-invalid={!!err} aria-describedby={err ? `band-err-${n}` : undefined} onChange={(e) => setBand('upto', e.target.value)} />}
                      {err && <span id={`band-err-${n}`} className="error small">{err}</span>}
                    </label>
                    <label className="field">Price per {form.unit || 'unit'}<input type="number" inputMode="decimal" step="any" min="0" required value={b.rate} onChange={(e) => setBand('rate', e.target.value)} /></label>
                    {form.tiers.length > 1 && <button type="button" className="ghost" aria-label={`Remove band ${n + 1}`} onClick={() => setForm({ ...form, tiers: form.tiers.filter((_: any, i: number) => i !== n) })}>Remove</button>}
                  </div>
                );
              })}
              {form.tiers.length < 12 && <button type="button" className="ghost" style={{ justifySelf: 'start' }} onClick={() => setForm({ ...form, tiers: [...form.tiers.slice(0, -1), { upto: '', rate: form.tiers[form.tiers.length - 1].rate }, form.tiers[form.tiers.length - 1]] })}>Add band</button>}
            </fieldset>
            <div className={`${x.callout}`}>
              <label className="field" style={{ margin: 0 }}>Try it: a customer who uses
                <input type="number" inputMode="decimal" min="0" step="any" value={example} onChange={(e) => setExample(e.target.value)} style={{ maxWidth: 140 }} />
              </label>
              <p className="small" style={{ margin: '4px 0 0' }} aria-live="polite">
                {hasBandError || !(exampleUse >= 0) ? 'Fix the bands to see the bill.' : <>pays <strong className={x.num}>{fmt(priceFor(exampleUse, Number(form.fixed_charge || 0), formTiers()))}</strong> for {exampleUse.toLocaleString()} {form.unit || 'units'}.</>}
              </p>
            </div>
            <label className="field">Invoice due after (days)<input type="number" min="0" max="120" value={form.due_days} onChange={(e) => setForm({ ...form, due_days: e.target.value })} /></label>
            <div className="actions"><button type="button" onClick={() => setForm(null)}>Cancel</button><button className="primary" disabled={busy || hasBandError} aria-busy={busy}>{busy ? 'Saving…' : 'Save tariff'}</button></div>
          </form>
        </Modal>
      )}
    </section>
  );
}

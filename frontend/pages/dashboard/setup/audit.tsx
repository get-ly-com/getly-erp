import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { openRow } from '@/components/GovKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function AuditTrail() {
  return <AppShell><AuditApp /></AppShell>;
}

type Table = { key: string; schema: string; table: string; module: string; private: 'none' | 'fields' | 'full' };
type Person = { id: string; name: string; email: string; role: string; is_me: boolean };
type Options = { tables: Table[]; people: Person[]; sees_hr: boolean; sees_pay: boolean; oldest: string | null };
type Entry = {
  id: string; created_at: string; schema: string; table: string; module: string; row_id: string | null; label: string | null;
  action: 'insert' | 'update' | 'delete'; user_id: string | null; user_email: string | null; masked: boolean;
  changes: Record<string, any>;
};
type Page = { rows: Entry[]; total: number; limit: number; offset: number; sees_hr: boolean; sees_pay: boolean };
type Filters = { module: string; table: string; record: string; user: string; from: string; to: string; action: string };

const PAGE = 50;
const EXPORT_PAGE = 1000;
const EXPORT_MAX = 20000;

const MODULES: Record<string, string> = {
  accounting: 'Accounting', purchasing: 'Purchasing', pricing: 'Prices', inventory: 'Inventory', crm: 'CRM',
  hr: 'HR', payroll: 'Payroll and pay', governance: 'Governance', team: 'Team and access'
};
const ACTIONS: Record<string, { label: string; badge: string }> = {
  insert: { label: 'Added', badge: 'active' },
  update: { label: 'Changed', badge: 'pending' },
  delete: { label: 'Deleted', badge: 'lost' }
};
const SKIP_FIELDS = new Set(['tenant_id']);

const nice = (key: string) => {
  const text = key.replace(/_/g, ' ').replace(/\bid\b/g, 'ID');
  return text.charAt(0).toUpperCase() + text.slice(1);
};
const tableName = (e: { schema: string; table: string }) => nice(e.table);
const when = (v: string) => new Date(v.replace(' ', 'T')).toLocaleString('en-US', { month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit' });
const show = (v: any) => {
  if (v === null || v === undefined) return '';
  if (typeof v === 'object') return JSON.stringify(v);
  return String(v);
};
const stamp = () => new Date().toISOString().slice(0, 10);

// One line per field: [field, before, after]
function fieldLines(e: Entry): [string, any, any][] {
  const out: [string, any, any][] = [];
  for (const [key, value] of Object.entries(e.changes || {})) {
    if (SKIP_FIELDS.has(key)) continue;
    if (e.action === 'update') out.push([key, value?.from, value?.to]);
    else if (e.action === 'insert') out.push([key, null, value]);
    else out.push([key, value, null]);
  }
  return out.sort((a, b) => a[0].localeCompare(b[0]));
}

const params = (f: Filters, limit: number, offset: number) => ({
  p_module: f.module || null, p_table: f.table || null, p_record: f.record.trim() || null, p_user: f.user || null,
  p_from: f.from || null, p_to: f.to || null, p_action: f.action || null, p_limit: limit, p_offset: offset
});

const EMPTY: Filters = { module: '', table: '', record: '', user: '', from: '', to: '', action: '' };

function AuditApp() {
  const account = useAccount();
  const allowed = !!account?.isManager;
  const [options, setOptions] = useState<Options | null>(null);
  const [page, setPage] = useState<Page | null>(null);
  const [error, setError] = useState('');
  const [filters, setFilters] = useState<Filters>(EMPTY);
  const [applied, setApplied] = useState<Filters>(EMPTY);
  const [offset, setOffset] = useState(0);
  const [open, setOpen] = useState<Entry | null>(null);
  const [progress, setProgress] = useState('');
  const { busy, run } = useSubmit();

  const loadOptions = useCallback(async () => {
    try {
      setOptions(await rpc<Options>('accounting', 'audit_trail_options'));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);

  const loadPage = useCallback(async () => {
    try {
      setPage(await rpc<Page>('accounting', 'audit_trail', params(applied, PAGE, offset)));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [applied, offset]);

  useEffect(() => { if (allowed) loadOptions(); }, [allowed, loadOptions]);
  useEffect(() => { if (allowed) loadPage(); }, [allowed, loadPage]);

  const people = useMemo(() => {
    const map = new Map<string, Person>();
    for (const p of options?.people || []) map.set(p.id, p);
    return map;
  }, [options]);
  const who = (e: Entry) => (e.user_id && people.get(e.user_id)?.name) || e.user_email || (e.user_id ? 'Someone who has left' : 'The system');

  const tables = useMemo(() => (options?.tables || []).filter((t) => !filters.module || t.module === filters.module), [options, filters.module]);
  const modules = useMemo(() => Array.from(new Set((options?.tables || []).map((t) => t.module))), [options]);

  const set = (patch: Partial<Filters>) => setFilters((f) => ({ ...f, ...patch }));
  const apply = () => { setOffset(0); setApplied({ ...filters }); };
  const clear = () => { setFilters(EMPTY); setOffset(0); setApplied(EMPTY); };
  const onRecord = (e: Entry) => {
    const next = { ...EMPTY, table: `${e.schema}.${e.table}`, module: e.module, record: e.row_id || '' };
    setOpen(null);
    setFilters(next);
    setOffset(0);
    setApplied(next);
  };

  const exportCsv = () => run(async () => {
    try {
      const out: (string | number | null)[][] = [['When', 'Who', 'Email', 'Module', 'Table', 'Record', 'Record ID', 'Action', 'Field', 'Before', 'After']];
      let fetched = 0;
      for (let off = 0; off < EXPORT_MAX; off += EXPORT_PAGE) {
        setProgress(`Reading the trail, ${fetched.toLocaleString()} entries so far`);
        const p = await rpc<Page>('accounting', 'audit_trail', params(applied, EXPORT_PAGE, off));
        for (const e of p.rows) {
          const lines = fieldLines(e);
          const base = [e.created_at, who(e), e.user_email || '', MODULES[e.module] || e.module, tableName(e), e.label || '', e.row_id || '', ACTIONS[e.action]?.label || e.action];
          if (!lines.length) out.push([...base, '', '', '']);
          for (const [field, before, after] of lines) out.push([...base, nice(field), show(before), show(after)]);
        }
        fetched += p.rows.length;
        if (p.rows.length < EXPORT_PAGE) break;
      }
      if (fetched === 0) { toast.error('Nothing to export', { detail: 'No changes match these filters.' }); return; }
      downloadCsv(`audit-trail-${stamp()}.csv`, out);
      toast.success('The audit trail is downloaded', { detail: `${fetched.toLocaleString()} changes${fetched >= EXPORT_MAX ? ', the first 20,000 only. Narrow the dates to get the rest.' : ''}` });
    } catch (err: any) {
      toast.error('The export stopped', { detail: err.message });
    } finally {
      setProgress('');
    }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Audit trail</h1>
        <p className="muted">Who added, changed or deleted what, and when, across accounting, HR, CRM, inventory, purchasing and prices. Open a change to see each field before and after. Entries can’t be edited or removed.</p>
      </div>
      <div className="actions">
        <button type="button" disabled={busy || !page || page.total === 0} onClick={exportCsv}>Export CSV</button>
        <Link href="/dashboard/setup" className="button ghost">Back to setup</Link>
      </div>
    </div>
  );

  if (!account) return <div className="stack">{head}<SkeletonTable rows={8} columns={5} /></div>;
  if (!allowed) return <div className="stack">{head}<EmptyState icon="lock" title="Only an owner or admin can see the audit trail" line="Ask the owner of your company to look up a change for you, or to make you an admin." /></div>;
  if (!options || !page) {
    return <div className="stack">{head}{error ? <ErrorNotice title="The audit trail didn’t load" message={error} onRetry={() => { loadOptions(); loadPage(); }} /> : <div role="status" aria-label="Loading"><SkeletonTable rows={8} columns={5} /></div>}</div>;
  }

  const filtered = Object.values(applied).some(Boolean);
  const last = Math.min(page.offset + page.rows.length, page.total);
  const lines = open ? fieldLines(open) : [];

  return (
    <div className="stack">
      {head}

      {!options.sees_hr && (
        <p className="muted small" role="note" style={{ margin: 0 }}>You can see that HR records changed, but not the values. Only people who manage HR see personal details, pay and private notes.</p>
      )}
      {options.sees_hr && !options.sees_pay && (
        <p className="muted small" role="note" style={{ margin: 0 }}>Pay and payroll values are hidden for you. Ask someone who runs payroll if you need them.</p>
      )}

      <section className="card stack">
        <form
          onSubmit={(e) => { e.preventDefault(); apply(); }}
          style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(180px, 1fr))', gap: 10, alignItems: 'end' }}
        >
          <label>Module
            <select value={filters.module} onChange={(e) => set({ module: e.target.value, table: '' })}>
              <option value="">All modules</option>
              {modules.map((m) => <option key={m} value={m}>{MODULES[m] || m}</option>)}
            </select>
          </label>
          <label>Table
            <select value={filters.table} onChange={(e) => set({ table: e.target.value })}>
              <option value="">All tables</option>
              {tables.map((t) => <option key={t.key} value={t.key}>{tableName(t)}{filters.module ? '' : ` (${MODULES[t.module] || t.module})`}</option>)}
            </select>
          </label>
          <label>Record
            <input type="search" placeholder="Name, number or ID" value={filters.record} onChange={(e) => set({ record: e.target.value })} />
          </label>
          <label>Who
            <select value={filters.user} onChange={(e) => set({ user: e.target.value })}>
              <option value="">Anyone</option>
              {options.people.map((p) => <option key={p.id} value={p.id}>{p.name}{p.is_me ? ' (you)' : ''}</option>)}
            </select>
          </label>
          <label>What
            <select value={filters.action} onChange={(e) => set({ action: e.target.value })}>
              <option value="">Any change</option>
              <option value="insert">Added</option>
              <option value="update">Changed</option>
              <option value="delete">Deleted</option>
            </select>
          </label>
          <label>From
            <input type="date" value={filters.from} max={filters.to || undefined} onChange={(e) => set({ from: e.target.value })} />
          </label>
          <label>To
            <input type="date" value={filters.to} min={filters.from || undefined} onChange={(e) => set({ to: e.target.value })} />
          </label>
          <div style={{ display: 'flex', gap: 8 }}>
            <button type="submit" className="primary">Show</button>
            {filtered && <button type="button" className="ghost" onClick={clear}>Clear</button>}
          </div>
        </form>
        {progress && <p role="status" aria-live="polite" className="muted small" style={{ margin: 0 }}>{progress}</p>}
        {error && <ErrorNotice title="The audit trail didn’t load" message={error} onRetry={loadPage} />}

        {page.rows.length === 0 ? (
          <EmptyState
            icon="search"
            compact
            title={filtered ? 'No changes match these filters' : 'No changes recorded yet'}
            line={filtered ? 'Try a wider date range or another table.' : 'Changes to records show here as soon as someone makes them.'}
          />
        ) : (
          <>
            <div className="table-wrap">
              <table>
                <thead><tr><th>When</th><th>Who</th><th>What</th><th>Record</th><th>Fields</th></tr></thead>
                <tbody>
                  {page.rows.map((e) => {
                    const fields = fieldLines(e).map(([k]) => nice(k));
                    return (
                      <tr key={e.id} {...openRow(() => setOpen(e))} aria-label={`${ACTIONS[e.action]?.label} ${tableName(e)} ${e.label || ''}, ${when(e.created_at)}`}>
                        <td style={{ whiteSpace: 'nowrap' }}>{when(e.created_at)}</td>
                        <td>{who(e)}</td>
                        <td><span className={`badge ${ACTIONS[e.action]?.badge || ''}`}>{ACTIONS[e.action]?.label || e.action}</span></td>
                        <td>
                          <strong>{e.label || tableName(e)}</strong>
                          <div className="muted small">{tableName(e)} · {MODULES[e.module] || e.module}{e.masked ? ' · values hidden' : ''}</div>
                        </td>
                        <td className="muted small">
                          {e.action === 'update' ? (fields.slice(0, 4).join(', ') + (fields.length > 4 ? ` and ${fields.length - 4} more` : '')) : `${fields.length} fields`}
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
            <div style={{ display: 'flex', gap: 8, alignItems: 'center', justifyContent: 'space-between', flexWrap: 'wrap' }}>
              <span className="muted small" role="status" aria-live="polite">{page.offset + 1} to {last} of {page.total.toLocaleString()} changes</span>
              <span style={{ display: 'flex', gap: 8 }}>
                <button type="button" className="ghost small" disabled={offset === 0} onClick={() => setOffset(Math.max(0, offset - PAGE))}>Newer</button>
                <button type="button" className="ghost small" disabled={last >= page.total} onClick={() => setOffset(offset + PAGE)}>Older</button>
              </span>
            </div>
          </>
        )}
      </section>

      <Drawer
        open={!!open}
        title={open ? `${ACTIONS[open.action]?.label || open.action}: ${open.label || tableName(open)}` : ''}
        subtitle={open ? `${tableName(open)} · ${MODULES[open.module] || open.module} · ${when(open.created_at)} · ${who(open)}` : ''}
        onClose={() => setOpen(null)}
        footer={open?.row_id ? <button type="button" onClick={() => onRecord(open)}>All changes to this record</button> : undefined}
      >
        {open && (
          <div className="stack">
            {open.masked && <p className="muted small" role="note" style={{ margin: 0 }}>This is a private HR record, so its values are hidden from you. You can see which fields changed.</p>}
            {open.row_id && <p className="muted small" style={{ margin: 0 }}>Record ID <code>{open.row_id}</code></p>}
            {lines.length === 0 ? <p className="muted" style={{ margin: 0 }}>No field values were recorded.</p> : (
              <div className="table-wrap">
                <table>
                  <thead>
                    <tr>
                      <th>Field</th>
                      {open.action !== 'insert' && <th>Before</th>}
                      {open.action !== 'delete' && <th>After</th>}
                    </tr>
                  </thead>
                  <tbody>
                    {lines.map(([field, before, after]) => (
                      <tr key={field}>
                        <td><strong>{nice(field)}</strong></td>
                        {open.action !== 'insert' && <td style={{ wordBreak: 'break-word' }}>{open.action === 'update' ? <del className="muted">{show(before) || 'empty'}</del> : (show(before) || <span className="muted">empty</span>)}</td>}
                        {open.action !== 'delete' && <td style={{ wordBreak: 'break-word' }}>{show(after) || <span className="muted">empty</span>}</td>}
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </div>
        )}
      </Drawer>
    </div>
  );
}

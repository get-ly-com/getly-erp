import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { ListFilter, Pill, hasText, openRow, when } from '@/components/GovKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function RecycleBin() {
  return <AppShell><RecycleBinApp /></AppShell>;
}

type Kind = 'invoice' | 'bill' | 'customer' | 'vendor' | 'deal' | 'item';
type Summary = { party?: string; amount?: number | string; currency?: string; lines?: number; email?: string; phone?: string; sku?: string };
type Row = {
  id: string; type: Kind; record_id: string; label: string; summary: Summary; children: number;
  deleted_at: string; deleted_by: string | null; deleted_by_name: string | null; expires_at: string; days_left: number; can_restore: boolean;
};
type Bin = { rows: Row[]; counts: Partial<Record<Kind, number>>; keep_days: number };
type Related = { table: string; name: string; count: number };
type Entry = {
  id: string; type: Kind; record_id: string; label: string; summary: Summary; values: Record<string, any>;
  related: Related[]; relinks: Related[]; children_capped: boolean;
  deleted_at: string; deleted_by_name: string | null; expires_at: string; restored_at: string | null; can_restore: boolean;
};
type Restored = { restored: boolean; type: Kind; record_id: string; label: string; children: number; relinked: number };

const KINDS: Record<Kind, { one: string; many: string; path: (id: string) => string }> = {
  invoice: { one: 'Invoice', many: 'Invoices', path: (id) => `/dashboard/accounting/invoice/${id}` },
  bill: { one: 'Bill', many: 'Bills', path: () => '/dashboard/accounting/bills' },
  customer: { one: 'Customer', many: 'Customers', path: () => '/dashboard/accounting/customers' },
  vendor: { one: 'Supplier', many: 'Suppliers', path: () => '/dashboard/accounting/vendors' },
  deal: { one: 'Deal', many: 'Deals', path: (id) => `/dashboard/crm/deal/${id}` },
  item: { one: 'Item', many: 'Items', path: () => '/dashboard/inventory' }
};
const ORDER: Kind[] = ['invoice', 'bill', 'customer', 'vendor', 'deal', 'item'];

// Fields shown first in the drawer, in this order; the rest follow alphabetically
const FIRST = ['invoice_number', 'bill_number', 'title', 'name', 'sku', 'customer_name', 'email', 'phone', 'status', 'amount', 'value', 'price',
  'currency', 'invoice_date', 'bill_date', 'due_date', 'expected_close'];
const HIDE = new Set(['id', 'tenant_id', 'line_items', 'custom', 'updated_at']);

const nice = (key: string) => {
  const text = key.replace(/_/g, ' ').replace(/\bid\b/g, 'ID');
  return text.charAt(0).toUpperCase() + text.slice(1);
};
const show = (v: any) => {
  if (v === null || v === undefined || v === '') return '';
  if (Array.isArray(v)) return v.length ? v.map((x) => (typeof x === 'object' ? JSON.stringify(x) : String(x))).join(', ') : '';
  if (typeof v === 'object') return JSON.stringify(v);
  if (typeof v === 'boolean') return v ? 'Yes' : 'No';
  return String(v);
};
const plural = (n: number, one: string) => `${n} ${one}${n === 1 ? '' : 's'}`;
const money = (v: number | string | null | undefined, currency = 'USD') => {
  try {
    return new Intl.NumberFormat('en-US', { style: 'currency', currency, minimumFractionDigits: 2, maximumFractionDigits: 2 }).format(Number(v) || 0);
  } catch {
    return `${currency} ${(Number(v) || 0).toFixed(2)}`;
  }
};

function summaryLine(r: { type: Kind; summary: Summary }) {
  const s = r.summary || {};
  const parts: string[] = [];
  if (s.party) parts.push(s.party);
  if (s.sku) parts.push(`SKU ${s.sku}`);
  if (s.amount !== undefined && s.amount !== null && s.amount !== '') parts.push(money(s.amount, s.currency || 'USD'));
  if (s.lines) parts.push(plural(s.lines, 'line'));
  if (s.email) parts.push(s.email);
  else if (s.phone) parts.push(s.phone);
  return parts.join(' · ');
}

function lineItems(values: Record<string, any>) {
  const lines = values?.line_items;
  return Array.isArray(lines) ? lines : [];
}

function RecycleBinApp() {
  const account = useAccount();
  const router = useRouter();
  const [bin, setBin] = useState<Bin | null>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [kind, setKind] = useState<Kind | 'all'>('all');
  const [open, setOpen] = useState<Row | null>(null);
  const [entry, setEntry] = useState<Entry | null>(null);
  const [entryError, setEntryError] = useState('');
  const [restoreError, setRestoreError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setBin(await rpc<Bin>('core', 'recycle_bin_list'));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);

  useEffect(() => { if (account) load(); }, [account, load]);

  useEffect(() => {
    setEntry(null);
    setEntryError('');
    setRestoreError('');
    if (!open) return;
    let live = true;
    rpc<Entry>('core', 'recycle_bin_entry', { p_id: open.id })
      .then((e) => { if (live) setEntry(e); })
      .catch((err: any) => { if (live) setEntryError(err.message); });
    return () => { live = false; };
  }, [open]);

  const rows = useMemo(
    () => (bin?.rows || []).filter((r) => (kind === 'all' || r.type === kind) && hasText(q, r.label, summaryLine(r), r.deleted_by_name, KINDS[r.type].one)),
    [bin, kind, q]
  );
  const total = useMemo(() => Object.values(bin?.counts || {}).reduce((a, b) => a + (b || 0), 0), [bin]);
  const options = useMemo(() => [
    { value: 'all' as const, label: `All (${total})` },
    ...ORDER.filter((k) => (bin?.counts?.[k] || 0) > 0 || kind === k).map((k) => ({ value: k, label: `${KINDS[k].many} (${bin?.counts?.[k] || 0})` }))
  ], [bin, total, kind]);

  const restore = (r: Row) => run(async () => {
    setRestoreError('');
    try {
      const res = await rpc<Restored>('core', 'recycle_bin_restore', { p_id: r.id });
      const extra = [
        res.children ? `${plural(res.children, 'related record')} came back with it` : '',
        res.relinked ? `${plural(res.relinked, 'record')} linked to it again` : ''
      ].filter(Boolean).join('. ');
      toast.success(`${res.label} is restored`, {
        detail: extra ? `${extra}.` : undefined,
        action: { label: 'Open', onClick: () => router.push(KINDS[res.type].path(res.record_id)) }
      });
      setOpen(null);
      await load();
    } catch (err: any) {
      if (open?.id === r.id) setRestoreError(err.message);
      else toast.error('It couldn’t be restored', { detail: err.message });
    }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Recycle bin</h1>
        <p className="muted">Deleted invoices, bills, customers, suppliers, items and deals stay here for {bin?.keep_days || 30} days. Restore one to put it back as it was, with the records that went with it. After {bin?.keep_days || 30} days they are cleared for good.</p>
      </div>
      <div className="actions">
        <Link href="/dashboard/setup/audit" className="button ghost">Audit trail</Link>
        <Link href="/dashboard/setup" className="button ghost">Back to setup</Link>
      </div>
    </div>
  );

  if (!account || (!bin && !error)) return <div className="stack">{head}<div role="status" aria-label="Loading"><SkeletonTable rows={6} columns={4} /></div></div>;
  if (!bin) return <div className="stack">{head}<ErrorNotice title="The recycle bin didn’t load" message={error} onRetry={load} /></div>;

  const lines = entry ? lineItems(entry.values) : [];
  const fields = entry
    ? Object.keys(entry.values || {})
      .filter((k) => !HIDE.has(k) && show(entry.values[k]) !== '')
      .sort((a, b) => {
        const ia = FIRST.indexOf(a), ib = FIRST.indexOf(b);
        if (ia >= 0 || ib >= 0) return (ia < 0 ? 999 : ia) - (ib < 0 ? 999 : ib);
        return a.localeCompare(b);
      })
    : [];

  return (
    <div className="stack">
      {head}

      <section className="card stack">
        <ListFilter<Kind | 'all'>
          q={q}
          onQ={setQ}
          placeholder="Search by name, number or who deleted it"
          value={kind}
          onChange={setKind}
          options={options}
          shown={rows.length}
          noun="deleted records"
        />
        {error && <ErrorNotice title="The recycle bin didn’t refresh" message={error} onRetry={load} />}

        {rows.length === 0 ? (
          <EmptyState
            icon="inbox"
            compact
            title={total === 0 ? 'The recycle bin is empty' : 'Nothing matches'}
            line={total === 0
              ? 'When someone deletes a draft invoice or bill, a customer, a supplier, an item or a deal, it shows here so it can be restored.'
              : 'Try another search or show all deleted records.'}
          />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Record</th><th>Deleted</th><th>Kept for</th><th aria-label="Actions" /></tr></thead>
              <tbody>
                {rows.map((r) => (
                  <tr key={r.id} {...openRow(() => setOpen(r))} aria-label={`${KINDS[r.type].one} ${r.label}, deleted ${when(r.deleted_at)}`}>
                    <td>
                      <strong>{r.label}</strong>
                      <div className="muted small">{KINDS[r.type].one}{summaryLine(r) ? ` · ${summaryLine(r)}` : ''}{r.children ? ` · ${plural(r.children, 'related record')}` : ''}</div>
                    </td>
                    <td>
                      {when(r.deleted_at)}
                      <div className="muted small">{r.deleted_by_name || (r.deleted_by ? 'Someone who has left' : 'The system')}</div>
                    </td>
                    <td>{r.days_left <= 3 ? <Pill tone="warn">{plural(r.days_left, 'day')} left</Pill> : <span className="muted">{plural(r.days_left, 'day')} left</span>}</td>
                    <td style={{ textAlign: 'right' }}>
                      {r.can_restore && (
                        <button type="button" className="small" disabled={busy} aria-label={`Restore ${r.label}`}
                          onClick={(e) => { e.stopPropagation(); restore(r); }}>Restore</button>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        <p className="muted small" style={{ margin: 0 }}>Only draft invoices and bills can be deleted, so posted ones never come here. Void those instead. Deleting and restoring both show in the audit trail.</p>
      </section>

      <Drawer
        open={!!open}
        title={open ? `${KINDS[open.type].one}: ${open.label}` : ''}
        subtitle={open ? `Deleted ${when(open.deleted_at)} by ${open.deleted_by_name || (open.deleted_by ? 'someone who has left' : 'the system')} · ${plural(open.days_left, 'day')} left` : ''}
        onClose={() => setOpen(null)}
        footer={open?.can_restore ? <button type="button" className="primary" disabled={busy} onClick={() => restore(open)}>{busy ? 'Restoring…' : 'Restore'}</button> : undefined}
      >
        {open && (
          <div className="stack">
            {restoreError && <p className="error" role="alert" style={{ margin: 0 }}>{restoreError}</p>}
            {!open.can_restore && <p className="muted small" role="note" style={{ margin: 0 }}>Only the person who deleted it, or an owner or admin, can restore it.</p>}
            {entryError && <ErrorNotice title="The details didn’t load" message={entryError} />}
            {!entry && !entryError && <div role="status" aria-label="Loading"><SkeletonTable rows={4} columns={2} /></div>}
            {entry && (
              <>
                {(entry.related.length > 0 || entry.relinks.length > 0) && (
                  <div className="stack" style={{ gap: 4 }}>
                    {entry.related.length > 0 && (
                      <p style={{ margin: 0 }}><strong>Comes back with it:</strong> {entry.related.map((x) => plural(x.count, x.name)).join(', ')}{entry.children_capped ? ', and more that were too many to keep' : ''}</p>
                    )}
                    {entry.relinks.length > 0 && (
                      <p style={{ margin: 0 }}><strong>Linked to it again:</strong> {entry.relinks.map((x) => plural(x.count, x.name)).join(', ')}, if they have not been linked to something else since</p>
                    )}
                  </div>
                )}
                {lines.length > 0 && (
                  <div className="table-wrap">
                    <table>
                      <thead><tr><th>Line</th><th>Qty</th><th>Amount</th></tr></thead>
                      <tbody>
                        {lines.map((l: any, i: number) => (
                          <tr key={i}>
                            <td>{l?.description || l?.name || `Line ${i + 1}`}</td>
                            <td>{show(l?.quantity) || '-'}</td>
                            <td>{l?.amount !== undefined ? money(l.amount, entry.values.currency || 'USD')
                              : l?.unit_price !== undefined ? money(Number(l.unit_price) * Number(l.quantity || 1), entry.values.currency || 'USD') : '-'}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
                <div className="table-wrap">
                  <table>
                    <thead><tr><th>Field</th><th>Saved value</th></tr></thead>
                    <tbody>
                      {fields.map((k) => (
                        <tr key={k}>
                          <td><strong>{nice(k)}</strong></td>
                          <td style={{ wordBreak: 'break-word' }}>{show(entry.values[k])}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
                <p className="muted small" style={{ margin: 0 }}>Record ID <code>{entry.record_id}</code>. A restored invoice or bill comes back as a draft with its own number, if no other record has taken it.</p>
              </>
            )}
          </div>
        )}
      </Drawer>
    </div>
  );
}

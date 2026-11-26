import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { RULE_KIND, cur, day, errorText, pct } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';
import styles from '@/styles/crm.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Pricing() {
  return <AppShell><PricingApp /></AppShell>;
}

type Entry = { id: string; item_id: string | null; name: string; unit_price: number; floor_price: number | null; sku: string | null };
type Book = { id: string; name: string; currency: string; group_id: string | null; group_name: string | null; is_default: boolean; is_active: boolean;
  valid_from: string | null; valid_to: string | null; notes: string | null; entries: Entry[] };
type Rule = { id: string; name: string; kind: 'volume' | 'bundle' | 'discount'; price_book_id: string | null; entry_id: string | null; entry_name: string | null;
  min_quantity: number | null; bundle_entries: string[]; bundle_names: string[] | null; group_id: string | null; group_name: string | null;
  discount_percent: number; priority: number; is_active: boolean };
type Group = { id: string; name: string; customers: { id: string; name: string }[] };
type Data = {
  base_currency: string; role: string;
  settings: { approvals_on: boolean; manager_percent: number; owner_percent: number; saved: boolean };
  books: Book[]; rules: Rule[]; groups: Group[]; customers: { id: string; name: string; group_id: string | null }[];
  items: { id: string; name: string; sku: string; price: number }[];
  approvals: { quote_id: string; quote_number: string; total: number; needs: string; max_extra_discount: number; request_note: string | null;
    requested_at: string; requested_by: string | null; party: string | null }[];
};

const TABS = [
  { key: 'books', label: 'Price books' },
  { key: 'rules', label: 'Pricing rules' },
  { key: 'groups', label: 'Customer groups' },
  { key: 'approvals', label: 'Discount approvals' },
  { key: 'settings', label: 'Approval limits' }
] as const;
type Tab = typeof TABS[number]['key'];

function PricingApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('books');
  const [bookId, setBookId] = useState('');
  const [editing, setEditing] = useState<{ kind: 'book' | 'entry' | 'rule' | 'group'; row?: any } | null>(null);

  const load = useCallback(async () => {
    try {
      const next = await rpc<Data>('revenue', 'pricing_overview');
      setData(next);
      setBookId((id) => (next.books.some((b) => b.id === id) ? id : next.books[0]?.id || ''));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const { busy, run } = useSubmit();
  const remove = (fn: string, id: string, label: string) => run(async () => {
    if (!(await confirmDialog(`Delete ${label}?`))) return;
    try {
      await rpc('revenue', fn, { p_id: id });
      toast.success('Deleted', { detail: label });
      await load();
    } catch (err) { toast.error('Could not delete', { detail: errorText(err) }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Pricing</h1>
        <p className="muted">Price books, volume tiers, bundles and discounts. Quotes pick these up, and anything beyond the rules goes to a manager to approve.</p>
      </div>
      {canEdit && tab === 'books' && <button className="primary" onClick={() => setEditing({ kind: 'book' })}>New price book</button>}
      {canEdit && tab === 'rules' && <button className="primary" onClick={() => setEditing({ kind: 'rule' })}>New rule</button>}
      {canEdit && tab === 'groups' && <button className="primary" onClick={() => setEditing({ kind: 'group' })}>New group</button>}
    </div>
  );

  if (error && !data) return <div className="stack"><CrmNav />{head}<div className="card"><EmptyState icon="error" title="Pricing didn’t load" line={error} action={{ label: 'Try again', onClick: load }} /></div></div>;
  if (!data) return <div className="stack"><CrmNav />{head}<SkeletonTable rows={6} columns={5} /></div>;

  const book = data.books.find((b) => b.id === bookId);
  const allEntries = data.books.flatMap((b) => b.entries.map((e) => ({ ...e, book: b.name, book_id: b.id })));

  return (
    <div className="stack">
      <CrmNav />
      {head}
      {data.approvals.length > 0 && tab !== 'approvals' && (
        <div className={styles.attention} role="note">
          <span className="grow"><strong>{data.approvals.length} {data.approvals.length === 1 ? 'quote is' : 'quotes are'} waiting for a discount decision.</strong> The customer can't get the quote until someone decides.</span>
          <button type="button" onClick={() => setTab('approvals' as any)}>Review now</button>
        </div>
      )}
      <div className="tabs" role="tablist">
        {TABS.map((t) => (
          <button key={t.key} role="tab" aria-selected={tab === t.key} className={tab === t.key ? 'active' : ''} onClick={() => setTab(t.key)}>
            {t.label}{t.key === 'approvals' && data.approvals.length > 0 && <span className="count-pill">{data.approvals.length}</span>}
          </button>
        ))}
      </div>

      {tab === 'books' && (data.books.length === 0 ? (
        <div className="card"><EmptyState icon="money" title="No price books yet" line="Start with one list price book in your home currency. Quotes use it straight away."
          action={canEdit ? { label: 'New price book', onClick: () => setEditing({ kind: 'book' }) } : undefined} /></div>
      ) : (
        <div className={r.grid}>
          <section className="card">
            <h3 className={r.title}>Books</h3>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Name</th><th>Currency</th><th className={styles.hideSm}>For</th><th className="num">Prices</th></tr></thead>
                <tbody>
                  {data.books.map((b) => (
                    <tr key={b.id} className={b.id === bookId ? r.current : ''} onClick={() => setBookId(b.id)} style={{ cursor: 'pointer' }} tabIndex={0} aria-label={`Show prices in ${b.name}`} aria-current={b.id === bookId ? 'true' : undefined}
                      onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); setBookId(b.id); } }}>
                      <td><strong>{b.name}</strong>{!b.is_active && <> <span className="badge inactive">Off</span></>}</td>
                      <td>{b.currency}</td>
                      <td className={styles.hideSm}>{b.is_default ? <span className="badge new">Default</span> : b.group_name || 'Chosen on the quote'}</td>
                      <td className="num">{b.entries.length}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>
          {book && (
            <section className="card">
              <div className={r.between}>
                <h3 className={r.title}>{book.name} <span className="muted small">{book.currency}{book.valid_from ? `, from ${day(book.valid_from)}` : ''}{book.valid_to ? ` to ${day(book.valid_to)}` : ''}</span></h3>
                {canEdit && (
                  <div className="row-actions">
                    <button className="small" aria-label={`Add a price to ${book.name}`} onClick={() => setEditing({ kind: 'entry', row: { price_book_id: book.id } })}>Add price</button>
                    <button className="small" aria-label={`Edit ${book.name}`} onClick={() => setEditing({ kind: 'book', row: book })}>Edit</button>
                    <button className="small danger" disabled={busy} aria-label={`Delete ${book.name}`} onClick={() => remove('delete_price_book', book.id, book.name)}>Delete</button>
                  </div>
                )}
              </div>
              {book.notes && <p className={r.sub}>{book.notes}</p>}
              {book.entries.length === 0 ? <p className="muted">No prices in this book yet.</p> : (
                <div className="table-wrap">
                  <table>
                    <thead><tr><th>Product or service</th><th className="num">List price</th><th className={`num ${styles.hideSm}`}>Floor</th><th><span className="sr-only">Actions</span></th></tr></thead>
                    <tbody>
                      {book.entries.map((e) => (
                        <tr key={e.id}>
                          <td className="wrap">{e.name}{e.sku && <div className="muted small">{e.sku}</div>}</td>
                          <td className="num">{cur(e.unit_price, book.currency)}</td>
                          <td className={`num ${styles.hideSm}`}>{e.floor_price === null ? <span className="muted">None</span> : cur(e.floor_price, book.currency)}</td>
                          <td>{canEdit && <div className="row-actions">
                            <button className="small" aria-label={`Edit price for ${e.name}`} onClick={() => setEditing({ kind: 'entry', row: { ...e, price_book_id: book.id } })}>Edit</button>
                            <button className="small danger" disabled={busy} aria-label={`Delete price for ${e.name}`} onClick={() => remove('delete_price_entry', e.id, e.name)}>Delete</button>
                          </div>}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
              <p className="muted small">The floor is the lowest a price can go. Rules stop at the floor, and a quote below it can’t be sent, even with approval.</p>
            </section>
          )}
        </div>
      ))}

      {tab === 'rules' && (
        <div className="card table-wrap">
          <p className={r.sub} style={{ padding: 'var(--s-3) var(--s-3) 0' }}>Each quote line gets its single best rule. Rules don’t add together, and none goes below the floor price.</p>
          {data.rules.length === 0 ? <EmptyState compact icon="money" title="No rules yet" line="Add a volume tier, a bundle or a discount for a customer group." /> : (
            <table>
              <thead><tr><th>Rule</th><th className={styles.hideSm}>Kind</th><th>Applies to</th><th className={styles.hideSm}>When</th><th className="num">Discount</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {data.rules.map((rule) => (
                  <tr key={rule.id}>
                    <td><strong>{rule.name}</strong>{!rule.is_active && <> <span className="badge inactive">Off</span></>}</td>
                    <td className={styles.hideSm}>{RULE_KIND[rule.kind]}</td>
                    <td className="wrap">{rule.kind === 'bundle' ? (rule.bundle_names || []).join(' + ') : rule.entry_name || 'Every product'}
                      <div className="muted small">{rule.price_book_id ? data.books.find((b) => b.id === rule.price_book_id)?.name : 'Every price book'}</div></td>
                    <td className={`wrap ${styles.hideSm}`}>{rule.kind === 'volume' ? `${Number(rule.min_quantity)} or more` : rule.kind === 'bundle' ? 'All of them on one quote' : rule.group_name ? `Customer in ${rule.group_name}` : 'Every customer'}</td>
                    <td className="num">{pct(rule.discount_percent)}</td>
                    <td>{canEdit && <div className="row-actions">
                      <button className="small" aria-label={`Edit ${rule.name}`} onClick={() => setEditing({ kind: 'rule', row: rule })}>Edit</button>
                      <button className="small danger" disabled={busy} aria-label={`Delete ${rule.name}`} onClick={() => remove('delete_pricing_rule', rule.id, rule.name)}>Delete</button>
                    </div>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {tab === 'groups' && (
        <div className="card table-wrap">
          {data.groups.length === 0 ? <EmptyState compact icon="company" title="No customer groups yet" line="Group customers to give them their own price book or a discount." /> : (
            <table>
              <thead><tr><th>Group</th><th className={styles.hideSm}>Customers</th><th>Price book</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {data.groups.map((g) => (
                  <tr key={g.id}>
                    <td><strong>{g.name}</strong></td>
                    <td className={`wrap ${styles.hideSm}`}>{g.customers.map((c) => c.name).join(', ') || <span className="muted">Nobody yet</span>}</td>
                    <td>{data.books.filter((b) => b.group_id === g.id).map((b) => b.name).join(', ') || <span className="muted">Default book</span>}</td>
                    <td>{canEdit && <div className="row-actions">
                      <button className="small" aria-label={`Edit ${g.name}`} onClick={() => setEditing({ kind: 'group', row: g })}>Edit</button>
                      <button className="small danger" disabled={busy} aria-label={`Delete ${g.name}`} onClick={() => remove('delete_customer_group', g.id, g.name)}>Delete</button>
                    </div>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {tab === 'approvals' && (
        <div className="card table-wrap">
          {data.approvals.length === 0 ? <EmptyState compact tone="done" icon="check" title="Nothing waiting" line="No quote is waiting for a discount decision." /> : (
            <table>
              <thead><tr><th>Quote</th><th className={styles.hideSm}>For</th><th className="num">Total</th><th className="num">Beyond the rules</th><th className={styles.hideSm}>Needs</th><th className={styles.hideSm}>Asked by</th></tr></thead>
              <tbody>
                {data.approvals.map((a) => (
                  <tr key={a.quote_id}>
                    <td><Link href={`/dashboard/crm/quote/${a.quote_id}`}><strong>{a.quote_number}</strong></Link></td>
                    <td className={`wrap ${styles.hideSm}`}>{a.party}{a.request_note && <div className="muted small">{a.request_note}</div>}</td>
                    <td className="num">{cur(a.total, data.base_currency)}</td>
                    <td className="num">{pct(a.max_extra_discount)}</td>
                    <td className={styles.hideSm}><span className="badge pending">{a.needs === 'owner' ? 'An owner' : 'A manager'}</span></td>
                    <td className={styles.hideSm}>{a.requested_by}<div className="muted small">{day(a.requested_at)}</div></td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {tab === 'settings' && <SettingsCard data={data} onSaved={load} />}

      {editing?.kind === 'book' && <BookForm data={data} row={editing.row} onClose={() => setEditing(null)} onSaved={async (id) => { await load(); setBookId(id); }} />}
      {editing?.kind === 'entry' && <EntryForm data={data} row={editing.row} onClose={() => setEditing(null)} onSaved={load} />}
      {editing?.kind === 'rule' && <RuleForm data={data} entries={allEntries} row={editing.row} onClose={() => setEditing(null)} onSaved={load} />}
      {editing?.kind === 'group' && <GroupForm data={data} row={editing.row} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}

function useForm<T extends Record<string, any>>(initial: T) {
  const [form, setForm] = useState<T>(initial);
  const set = (key: keyof T, value: any) => setForm((f) => ({ ...f, [key]: value }));
  return { form, set };
}

function Saver({ busy, error, onClose, label = 'Save' }: { busy: boolean; error: string; onClose: () => void; label?: string }) {
  return (
    <>
      <ErrorNotice message={error} />
      <div className="form-actions">
        <button className="primary" disabled={busy}>{label}</button>
        <button type="button" onClick={onClose}>Cancel</button>
      </div>
    </>
  );
}

function BookForm({ data, row, onClose, onSaved }: { data: Data; row?: Book; onClose: () => void; onSaved: (id: string) => void }) {
  const { form, set } = useForm({
    name: row?.name || '', currency: row?.currency || data.base_currency, group_id: row?.group_id || '', is_default: row ? row.is_default : data.books.length === 0,
    is_active: row ? row.is_active : true, valid_from: row?.valid_from || '', valid_to: row?.valid_to || '', notes: row?.notes || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      const id = await rpc<string>('revenue', 'save_price_book', { p_id: row?.id || null, p_data: form });
      toast.success(row ? 'Price book saved' : 'Price book added', { detail: form.name });
      await onSaved(id);
      onClose();
    } catch (err) { setError(errorText(err)); }
  }); };
  return (
    <Modal title={row ? `Edit ${row.name}` : 'New price book'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={120} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="Standard USD 2027" /></label>
          <label>Currency<input required maxLength={3} value={form.currency} onChange={(e) => set('currency', e.target.value.toUpperCase())} /></label>
          <label>For customer group
            <select value={form.group_id} onChange={(e) => set('group_id', e.target.value)}>
              <option value="">Anyone</option>
              {data.groups.map((g) => <option key={g.id} value={g.id}>{g.name}</option>)}
            </select>
          </label>
          <label>Valid from<input type="date" value={form.valid_from} onChange={(e) => set('valid_from', e.target.value)} /></label>
          <label>Valid to<input type="date" value={form.valid_to} onChange={(e) => set('valid_to', e.target.value)} /></label>
        </div>
        <label className={r.check}><input type="checkbox" checked={form.is_default} onChange={(e) => set('is_default', e.target.checked)} /> Default book for {form.currency || 'this currency'}</label>
        <label className={r.check}><input type="checkbox" checked={form.is_active} onChange={(e) => set('is_active', e.target.checked)} /> Turned on</label>
        <label>Notes<textarea rows={2} maxLength={1000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        <p className="muted small">A customer in a group gets that group’s book. Everyone else gets the default book for the currency.</p>
        <Saver busy={busy} error={error} onClose={onClose} />
      </form>
    </Modal>
  );
}

function EntryForm({ data, row, onClose, onSaved }: { data: Data; row: any; onClose: () => void; onSaved: () => void }) {
  const book = data.books.find((b) => b.id === row.price_book_id);
  const { form, set } = useForm({ item_id: row.item_id || '', name: row.name || '', unit_price: row.unit_price ?? '', floor_price: row.floor_price ?? '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const pick = (id: string) => {
    const item = data.items.find((i) => i.id === id);
    set('item_id', id);
    if (item) { set('name', item.name); if (form.unit_price === '') set('unit_price', item.price ?? ''); }
  };
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('revenue', 'save_price_entry', { p_id: row.id || null, p_data: { ...form, price_book_id: row.price_book_id } });
      toast.success('Price saved', { detail: form.name });
      await onSaved();
      onClose();
    } catch (err) { setError(errorText(err)); }
  }); };
  return (
    <Modal title={row.id ? `Edit ${row.name}` : `Add a price to ${book?.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Stock item
            <select value={form.item_id} onChange={(e) => pick(e.target.value)}>
              <option value="">A service, not a stock item</option>
              {data.items.map((i) => <option key={i.id} value={i.id}>{i.sku} {i.name}</option>)}
            </select>
          </label>
          <label>Name on the quote<input required maxLength={200} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>List price ({book?.currency})<input required type="number" min="0" step="0.01" value={form.unit_price} onChange={(e) => set('unit_price', e.target.value)} /></label>
          <label>Floor price (optional)<input type="number" min="0" step="0.01" value={form.floor_price} onChange={(e) => set('floor_price', e.target.value)} /></label>
        </div>
        <p className="muted small">Quote lines match a price by stock item, or by the exact name for services.</p>
        <Saver busy={busy} error={error} onClose={onClose} />
      </form>
    </Modal>
  );
}

function RuleForm({ data, entries, row, onClose, onSaved }: { data: Data; entries: (Entry & { book: string; book_id: string })[]; row?: Rule; onClose: () => void; onSaved: () => void }) {
  const { form, set } = useForm({
    name: row?.name || '', kind: row?.kind || 'volume', price_book_id: row?.price_book_id || '', entry_id: row?.entry_id || '',
    min_quantity: row?.min_quantity ?? '', group_id: row?.group_id || '', discount_percent: row?.discount_percent ?? '',
    bundle_entries: row?.bundle_entries || [] as string[], priority: row?.priority ?? 100, is_active: row ? row.is_active : true
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const shown = entries.filter((e) => !form.price_book_id || e.book_id === form.price_book_id);
  const toggle = (id: string) => set('bundle_entries', form.bundle_entries.includes(id) ? form.bundle_entries.filter((x: string) => x !== id) : [...form.bundle_entries, id]);
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('revenue', 'save_pricing_rule', { p_id: row?.id || null, p_data: form });
      toast.success(row ? 'Rule saved' : 'Rule added', { detail: form.name });
      await onSaved();
      onClose();
    } catch (err) { setError(errorText(err)); }
  }); };
  return (
    <Modal title={row ? `Edit ${row.name}` : 'New pricing rule'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={120} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="Beans, 50 bags or more" /></label>
          <label>Kind
            <select value={form.kind} onChange={(e) => set('kind', e.target.value)}>
              <option value="volume">Volume tier: a lower price from a quantity</option>
              <option value="bundle">Bundle: products bought together</option>
              <option value="discount">Discount: for a customer group or everyone</option>
            </select>
          </label>
          <label>Price book
            <select value={form.price_book_id} onChange={(e) => set('price_book_id', e.target.value)}>
              <option value="">Every price book</option>
              {data.books.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}
            </select>
          </label>
          {form.kind !== 'bundle' && (
            <label>Product
              <select required={form.kind === 'volume'} value={form.entry_id} onChange={(e) => set('entry_id', e.target.value)}>
                <option value="">{form.kind === 'volume' ? 'Choose a product' : 'Every product'}</option>
                {shown.map((e) => <option key={e.id} value={e.id}>{e.name} ({e.book})</option>)}
              </select>
            </label>
          )}
          {form.kind === 'volume' && <label>From quantity<input required type="number" min="0.01" step="0.01" value={form.min_quantity} onChange={(e) => set('min_quantity', e.target.value)} /></label>}
          {form.kind === 'discount' && (
            <label>Customer group
              <select value={form.group_id} onChange={(e) => set('group_id', e.target.value)}>
                <option value="">Every customer</option>
                {data.groups.map((g) => <option key={g.id} value={g.id}>{g.name}</option>)}
              </select>
            </label>
          )}
          <label>Discount (%)<input required type="number" min="0.01" max="100" step="0.01" value={form.discount_percent} onChange={(e) => set('discount_percent', e.target.value)} /></label>
        </div>
        {form.kind === 'bundle' && (
          <fieldset className={r.stack} style={{ border: 0, padding: 0 }}>
            <legend className="small muted">Products in the bundle (at least two)</legend>
            {shown.map((e) => <label key={e.id} className={r.check}><input type="checkbox" checked={form.bundle_entries.includes(e.id)} onChange={() => toggle(e.id)} /> {e.name} <span className="muted small">{e.book}</span></label>)}
          </fieldset>
        )}
        <label className={r.check}><input type="checkbox" checked={form.is_active} onChange={(e) => set('is_active', e.target.checked)} /> Turned on</label>
        <Saver busy={busy} error={error} onClose={onClose} />
      </form>
    </Modal>
  );
}

function GroupForm({ data, row, onClose, onSaved }: { data: Data; row?: Group; onClose: () => void; onSaved: () => void }) {
  const [name, setName] = useState(row?.name || '');
  const [members, setMembers] = useState<string[]>(row?.customers.map((c) => c.id) || []);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('revenue', 'save_customer_group', { p_id: row?.id || null, p_name: name, p_customers: members });
      toast.success('Group saved', { detail: `${name}, ${members.length} ${members.length === 1 ? 'customer' : 'customers'}` });
      await onSaved();
      onClose();
    } catch (err) { setError(errorText(err)); }
  }); };
  return (
    <Modal title={row ? `Edit ${row.name}` : 'New customer group'} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Name<input required maxLength={80} value={name} onChange={(e) => setName(e.target.value)} placeholder="Coffee shops" /></label>
        <p className="muted small">A customer is in one group at a time. Ticking someone here moves them from their old group.</p>
        <div className={r.stack} style={{ maxHeight: 320, overflow: 'auto' }}>
          {data.customers.map((c) => {
            const other = c.group_id && c.group_id !== row?.id ? data.groups.find((g) => g.id === c.group_id)?.name : null;
            return (
              <label key={c.id} className={r.check}>
                <input type="checkbox" checked={members.includes(c.id)} onChange={() => setMembers(members.includes(c.id) ? members.filter((x) => x !== c.id) : [...members, c.id])} />
                {c.name}{other && <span className="muted small">now in {other}</span>}
              </label>
            );
          })}
        </div>
        <Saver busy={busy} error={error} onClose={onClose} />
      </form>
    </Modal>
  );
}

function SettingsCard({ data, onSaved }: { data: Data; onSaved: () => void }) {
  const isManager = ['owner', 'admin'].includes(data.role);
  const { form, set } = useForm({ approvals_on: data.settings.saved ? data.settings.approvals_on : true, manager_percent: data.settings.manager_percent, owner_percent: data.settings.owner_percent });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('revenue', 'save_pricing_settings', { p_data: form });
      toast.success('Approval limits saved');
      setError('');
      await onSaved();
    } catch (err) { setError(errorText(err)); }
  }); };
  return (
    <form className="card" onSubmit={submit} style={{ maxWidth: 640 }}>
      <h3 className={r.title}>Who approves bigger discounts</h3>
      <p className={r.sub}>Only the discount beyond what the pricing rules give counts. A quote that needs approval can’t be sent until it has it, and changing a line asks again.</p>
      {!data.settings.saved && <p className="notice">Approvals are off until these limits are saved.</p>}
      <label className={r.check}><input type="checkbox" disabled={!isManager} checked={form.approvals_on} onChange={(e) => set('approvals_on', e.target.checked)} /> Ask for approval above these limits</label>
      <div className="form-grid">
        <label>A manager approves more than (%)<input type="number" min="0" max="100" step="0.5" disabled={!isManager} value={form.manager_percent} onChange={(e) => set('manager_percent', e.target.value)} /></label>
        <label>An owner approves more than (%)<input type="number" min="0" max="100" step="0.5" disabled={!isManager} value={form.owner_percent} onChange={(e) => set('owner_percent', e.target.value)} /></label>
      </div>
      <p className="muted small">Managers are owners and admins on the team. People can’t approve their own request unless they are an owner.</p>
      <ErrorNotice message={error} />
      {isManager ? <div className="form-actions"><button className="primary" disabled={busy}>Save limits</button></div>
        : <p className="muted small">Only owners and admins can change these.</p>}
    </form>
  );
}

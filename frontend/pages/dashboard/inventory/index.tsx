import { FormEvent, KeyboardEvent, MouseEvent, useEffect, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/router';
import AppShell, { useAccount, useWords } from '@/components/AppShell';
import SavedViews, { Filters } from '@/components/SavedViews';
import BulkBar, { BulkAction, BulkResult, useSelection } from '@/components/BulkBar';
import { rpc } from '@/lib/db';
import ErrorNotice from '@/components/ErrorNotice';
import AdjustStock, { levelAt } from '@/components/AdjustStock';
import ItemCategories, { Category, inCategory } from '@/components/ItemCategories';
import ItemPhotos, { ItemThumb, useItemPhotos } from '@/components/ItemPhotos';
import { TagInput, TagList, useItemTags } from '@/components/ItemTags';
import PriceItems, { PriceSuggestion } from '@/components/PriceFromCost';
import { StockControls, useStockControls } from '@/lib/stockControls';
import { ScanWithCamera } from '@/components/BarcodeScanner';
import Drawer from '@/components/Drawer';
import Attachments from '@/components/Attachments';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import InventoryNav, { Attention, SearchBox, StockBar, stockLevel } from '@/components/InventoryNav';
import LotsPanel from '@/components/LotsPanel';
import CostMethodPanel from '@/components/CostMethodPanel';
import StockStatusPanel from '@/components/StockStatusPanel';
import ShrinkTracker from '@/components/ShrinkTracker';
import StockBalancer from '@/components/StockBalancer';
import DeadStock from '@/components/DeadStock';
import { AvailabilityPanel, CommittedNote, UnitsPanel, useCommitted } from '@/components/StockUnits';
import Modal from '@/components/Modal';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { ShareBar } from '@/components/ui/DataViz';
import Skeleton, { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { ListFieldCells, ListFieldHeads, RecordFieldInputs, useListFields, useRecordFields } from '@/components/RecordCustomFields';
import { api, formatDate, money } from '@/lib/api';
import { count } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/inventory.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';
import DuplicateItems from '@/components/DuplicateItems';
import { OriginBadge, useOrigins } from '@/components/OriginBadge';
import CountCoach from '@/components/CountCoach';
import ItemDataGaps from '@/components/ItemDataGaps';

const blankItem = {
  sku: '', name: '', barcode: '', unit: 'units', category_id: '', vendor_id: '',
  quantity: '0', unit_cost: '', location_id: '', price: '', reorder_level: '0', reorder_to: '0'
};

const UNITS = ['units', 'pcs', 'boxes', 'packs', 'pairs', 'kg', 'g', 'litres', 'ml', 'metres', 'rolls', 'sets'];

const STOCK_WORDS: Record<string, string> = { good: 'In stock', low: 'Low', out: 'Out of stock' };

const margin = (item: any) => {
  const price = Number(item.price);
  if (!item.price || !price || !Number(item.avg_cost)) return '—';
  return `${Math.round(((price - Number(item.avg_cost)) / price) * 100)}%`;
};

export default function Inventory() {
  return <AppShell><InventoryApp /></AppShell>;
}

function InventoryApp() {
  const words = useWords();
  const itemWord = words.item.toLowerCase();
  const itemsWord = words.items.toLowerCase();
  const [items, setItems] = useState<any[]>([]);
  const listFields = useListFields('item', items.map((item) => item.id));
  const origins = useOrigins('item', items.map((item) => item.id));
  const committed = useCommitted(items);
  const [places, setPlaces] = useState<any[]>([]);
  const [categories, setCategories] = useState<Category[]>([]);
  const [suppliers, setSuppliers] = useState<any[]>([]);
  const [search, setSearch] = useState('');
  const [category, setCategory] = useState('');
  const [place, setPlace] = useState('');
  const [level, setLevel] = useState('');
  const [tag, setTag] = useState('');
  const tags = useItemTags();
  const { photos, reload: reloadPhotos } = useItemPhotos();
  const hasPhotos = Object.keys(photos).length > 0;
  const { controls } = useStockControls();
  const [pricing, setPricing] = useState(false);
  const [scan, setScan] = useState('');
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [itemForm, setItemForm] = useState<any>(null);
  const [adjusting, setAdjusting] = useState<any>(null);
  const [costing, setCosting] = useState<any>(null);
  const [open, setOpen] = useState<any>(null);
  const [managingCategories, setManagingCategories] = useState(false);
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const tenant = account?.tenantId;

  const load = async () => {
    try {
      const [itemRows, placeRows, categoryRows, supplierRows] = await Promise.all([
        api.get('/api/inventory/items'),
        api.get('/api/inventory/locations'),
        // Items must still open when the categories don't: the ones already shown are kept
        rpc<Category[]>('inventory', 'categories_overview').catch(() => null),
        api.get('/api/inventory/suppliers').catch(() => [])
      ]);
      setItems(itemRows);
      setPlaces(placeRows);
      if (categoryRows) setCategories(categoryRows);
      setSuppliers(supplierRows);
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const remove = (item: any) => run(async () => {
    if (!(await confirmDialog(`Delete ${item.name} and its history? This can't be undone.`))) return;
    try {
      await api.delete(`/api/inventory/items/${item.id}`);
      setOpen(null);
      await load();
      toast.success(`${words.item} deleted`, { detail: item.name });
    } catch (err: any) {
      toast.error('Could not delete', { detail: err.message });
    }
  });

  // Scanners type the code and press Enter
  const { busy, run } = useSubmit();
  const lookUp = async (event: FormEvent) => {
    event.preventDefault();
    return findCode(scan);
  };
  // The camera fills the box and looks the code up at once
  const scannedWithCamera = (code: string) => {
    setScan(code);
    findCode(code);
  };
  const findCode = (typed: string) => {
    return run(async () => {
      const code = typed.trim();
      if (!code) return;
      try {
        const found = await api.get(`/api/inventory/items/lookup?code=${encodeURIComponent(code)}`);
        setOpen(items.find((row) => row.id === found.id) || found);
        setScan('');
        setError('');
      } catch (err: any) {
        toast.error('No item with that code', { detail: err.message });
      }
    });
  };

  const editForm = (item: any) => ({
    ...item,
    price: item.price ?? '',
    barcode: item.barcode || '',
    category_id: item.category_id || '',
    vendor_id: item.vendor_id || ''
  });

  // Opening a form closes the drawer, so only one panel is ever on top
  const fromDrawer = (show: () => void) => {
    setOpen(null);
    show();
  };

  const openRow = (event: KeyboardEvent<HTMLTableRowElement>, item: any) => {
    if (event.key === 'Enter' || event.key === ' ') {
      event.preventDefault();
      setOpen(item);
    }
  };

  const activePlaces = places.filter((row) => row.active);
  const query = search.trim().toLowerCase();
  const visible = items.filter((item) =>
    `${item.name} ${item.sku} ${item.barcode || ''}`.toLowerCase().includes(query)
    && (!category || (category === 'none' ? !item.category_id : inCategory(categories, item.category_id, category)))
    && (!tag || (tags.items[item.id] || []).includes(tag))
    && (!place || levelAt(item, place) > 0)
    && (!level || stockLevel(item) === level || (level === 'low' && stockLevel(item) === 'out')));
  const costValue = items.reduce((sum, item) => sum + Number(item.stock_value || 0), 0);
  const priceValue = items.reduce((sum, item) => sum + item.quantity * Number(item.price || 0), 0);
  const uncosted = items.filter((item) => item.quantity > 0 && !Number(item.stock_value)).length;
  const lowCount = items.filter((item) => item.quantity <= item.reorder_level).length;
  const outCount = items.filter((item) => item.quantity === 0).length;
  const placeName = places.find((row) => row.id === place)?.name;
  const filtered = Boolean(query || category || place || level || tag);
  const goodCount = items.length - lowCount;
  const clearFilters = () => { setSearch(''); setCategory(''); setPlace(''); setLevel(''); setTag(''); };
  const selection = useSelection(canEdit ? visible.map(({ id }) => id) : []);
  // A saved view keeps the search, category, place, stock level and tag
  const viewFilters: Filters = { search, category, place, level, tag };
  const applyView = (view: Filters) => {
    setSearch(view.search || '');
    setCategory(view.category || '');
    setPlace(view.place || '');
    setLevel(view.level || '');
    setTag(view.tag || '');
  };
  const bulkActions: BulkAction[] = [
    { value: 'category', label: 'Move to a category', blank: 'No category', options: categories.map((row) => ({ value: row.id, label: row.path })) },
    { value: 'supplier', label: 'Set supplier', blank: 'No supplier', options: suppliers.map((row) => ({ value: row.id, label: row.name })) },
    { value: 'reorder_level', label: 'Set reorder level', input: 'number', placeholder: 'Reorder at' },
    { value: 'delete', label: 'Delete', danger: true, done: 'Deleted', confirm: 'Delete {count} and their history? Items used on other records are kept. This can’t be undone.' }
  ];
  const runBulk = (action: string, value: string) => rpc<BulkResult>('inventory', 'bulk_items', { p_ids: selection.selected, p_action: action, p_value: value });

  // Links from comments and the bell (?open=<item id>) open that item's panel
  useEffect(() => {
    const wanted = router.query.open;
    if (typeof wanted !== 'string' || loading) return;
    const found = items.find((row) => row.id === wanted);
    if (found) setOpen(found);
  }, [router.query.open, loading]);

  return (
    <div className={`stack ${styles.screen}`}>
      <div className="page-head">
        <div>
          <h1>Inventory</h1>
          <p className="muted">{loading ? '\u00a0' : `${count(items.length)} ${itemsWord}, ${money(costValue)} at cost`}</p>
        </div>
        <div className="row-actions">
          {canEdit && <Link className="button" href="/dashboard/import?list=items">Import</Link>}
          <button type="button" onClick={() => setManagingCategories(true)}>Categories</button>
          <button type="button" className="primary" onClick={() => setItemForm({ ...blankItem })}>New {itemWord}</button>
        </div>
      </div>
      <InventoryNav />
      <ItemDataGaps tenant={account?.tenantId || ''} />

      <ErrorNotice title="Could not load inventory" message={error} onRetry={() => load()} />
      <p className="sr-only" role="status" aria-live="polite">{loading ? `Loading ${itemsWord}` : `${visible.length} ${visible.length === 1 ? itemWord : itemsWord} shown`}</p>

      {loading ? <SkeletonStats count={4} /> : items.length > 0 && (
        <>
          <StockBalancer canEdit={canEdit} />
          <DeadStock />
          <Attention
            clear={`Every ${itemWord} is above its reorder level and has a cost.`}
            tone={outCount > 0 ? 'bad' : 'warn'}
            points={[
              outCount > 0 && { label: `${count(outCount)} out of stock`, action: 'Show', onClick: () => setLevel('out') },
              lowCount - outCount > 0 && { label: `${count(lowCount - outCount)} at or under the reorder level`, action: 'Show', onClick: () => setLevel('low') },
              lowCount > 0 && { label: 'Order what is running low', action: 'Open Reorder', href: '/dashboard/inventory/reorder' },
              uncosted > 0 && { label: `${count(uncosted)} with stock but no cost, so their sales show full profit. Open one and use Set cost.` }
            ]} />
          <div className={styles.statRow}>
            <Stat label="Stock value at cost" value={money(costValue)} note="Matches the Inventory account" />
            <Stat label={words.items} value={count(items.length)} note={`${categories.length} ${categories.length === 1 ? 'category' : 'categories'}`} />
            <Stat label="At selling price" value={money(priceValue)} note={priceValue > costValue && costValue > 0 ? `${money(priceValue - costValue)} above cost` : 'Where a price is set'} />
            <Stat label="Low or out of stock" value={count(lowCount)} tone={outCount > 0 ? 'bad' : lowCount > 0 ? 'warn' : 'good'}
              note={lowCount > 0 ? `${count(outCount)} out, ${count(lowCount - outCount)} low` : 'All stocked up'} />
          </div>
          {account?.isManager && account.tenantId && <ShrinkTracker tenant={account.tenantId} />}
          <ShareBar title="Stock health" total={items.length} fmt={(n) => `${count(n)} items`} parts={[
            { label: 'In stock', amount: goodCount, tone: 'good' },
            { label: 'Low', amount: lowCount - outCount, tone: 'warn' },
            { label: 'Out', amount: outCount, tone: 'danger' }
          ]} />
          {tenant && <CountCoach tenant={tenant} />}
        </>
      )}

      {!loading && items.length > 1 && <DuplicateItems />}

      <form className={styles.toolbar} onSubmit={lookUp} role="search" aria-label={`Find ${itemsWord}`}>
        <label className={styles.grow}>Scan or type a barcode
          <span className="scan-box">
            <input placeholder="Barcode or SKU, then Enter" value={scan} onChange={(e) => setScan(e.target.value)} />
            <ScanWithCamera onCode={scannedWithCamera} label="Camera" />
          </span>
        </label>
        <SearchBox value={search} onChange={setSearch} label={`Search ${itemsWord}`} placeholder="Name, SKU or barcode" />
        <label>Category
          <select value={category} onChange={(e) => setCategory(e.target.value)}>
            <option value="">All categories</option>
            {categories.map((row) => <option key={row.id} value={row.id}>{row.path}</option>)}
            <option value="none">No category</option>
          </select>
        </label>
        {tags.tags.length > 0 && (
          <label>Tag
            <select value={tag} onChange={(e) => setTag(e.target.value)}>
              <option value="">All tags</option>
              {tags.tags.map((row) => <option key={row.id} value={row.name}>{row.name}</option>)}
            </select>
          </label>
        )}
        {places.length > 1 && (
          <label>Place
            <select value={place} onChange={(e) => setPlace(e.target.value)}>
              <option value="">All places</option>
              {places.map((row) => <option key={row.id} value={row.id}>{row.name}{row.active ? '' : ' (archived)'}</option>)}
            </select>
          </label>
        )}
      </form>
      {!loading && items.length > 0 && <SavedViews entity="item" filters={viewFilters} onApply={applyView} />}
      <div className="row-actions" style={{ flexWrap: 'wrap', justifyContent: 'space-between' }}>
        <Segmented label="Stock level" value={level || 'all'} onChange={(v) => setLevel(v === 'all' ? '' : v)} options={[
          { value: 'all', label: `All ${count(items.length)}` },
          { value: 'low', label: `Low or out ${count(lowCount)}` },
          { value: 'out', label: `Out ${count(outCount)}` },
          { value: 'good', label: `In stock ${count(goodCount)}` }
        ]} />
        {filtered && <button type="button" className="small ghost always" onClick={clearFilters}>Clear filters</button>}
      </div>

      <BulkBar entity="item" nouns={[itemWord, itemsWord]} selected={selection.selected} onClear={selection.clear} actions={bulkActions}
        run={runBulk} onDone={async (message) => { toast.success('Done', { detail: message }); await load(); }} />

      {selection.selected.length > 0 && <div className="row-actions"><button type="button" className="small" onClick={() => setPricing(true)}>Set prices from cost</button></div>}

      {loading ? <SkeletonTable rows={8} columns={6} /> : items.length === 0 ? (
        <div className="card">
          <EmptyState icon="inventory" title={`No ${itemsWord} yet`} line="Add what you sell or keep on the shelf, and we track stock and its value as it moves."
            action={{ label: `New ${itemWord}`, onClick: () => setItemForm({ ...blankItem }) }}
            secondary={{ label: 'Import a file', href: '/dashboard/import?list=items' }} />
        </div>
      ) : visible.length === 0 ? (
        <div className="card">
          <EmptyState compact icon="search" title={level === 'low' && !query && !category && !place ? 'Nothing low on stock' : 'No matches'}
            line={level === 'low' && !query && !category && !place ? 'Every item is above its reorder level.' : 'Try another name or code, or clear the filters.'}
            tone={level === 'low' && !query && !category && !place ? 'done' : 'plain'}
            action={filtered ? { label: 'Clear filters', onClick: clearFilters } : undefined} />
        </div>
      ) : (
        <div className={`card table-wrap ${styles.list}`}>
          <table>
            <thead>
              <tr>
                {canEdit && <th className="pick"><input type="checkbox" aria-label="Select all shown" checked={selection.all} onChange={selection.toggleAll} /></th>}
                <th>{words.item}</th><th className={styles.hideSm}>SKU</th>
                <th>{placeName ? `At ${placeName}` : 'Stock'}</th>
                <th className={`num ${styles.hideSm}`}>Average cost</th><th className="num">Value</th><th className={`num ${styles.hideMd}`}>Price</th><th className={`num ${styles.hideMd}`}>Margin</th><ListFieldHeads list={listFields} /><th><span className="sr-only">Actions</span></th>
              </tr>
            </thead>
            <tbody>
              {visible.map((item) => (
                <tr key={item.id} tabIndex={0} onClick={() => setOpen(item)} onKeyDown={(e) => openRow(e, item)} aria-label={`Open ${item.name}`}>
                  {canEdit && (
                    <td className="pick" onClick={(e) => e.stopPropagation()} onKeyDown={(e) => e.stopPropagation()}>
                      <input type="checkbox" aria-label={`Select ${item.name}`} checked={selection.has(item.id)} onChange={() => selection.toggle(item.id)} />
                    </td>
                  )}
                  <td className="wrap">
                    <div className={hasPhotos ? styles.withThumb : undefined}>
                      {hasPhotos && <ItemThumb url={photos[item.id]} />}
                      <div>
                        <div className={styles.itemName}>{item.name}<OriginBadge origin={origins[item.id]} /></div>
                        {item.category && <span className="muted small">{item.category.name}</span>}<TagList tags={tags.items[item.id]} />
                      </div>
                    </div>
                  </td>
                  <td className={styles.hideSm}><span className={styles.sku}>{item.sku}</span></td>
                  <td>
                    <StockBar item={item} quantity={place ? levelAt(item, place) : undefined} />
                    {place && <div className="muted small">of {item.quantity} in all</div>}
                    <CommittedNote row={committed[item.id]} />
                  </td>
                  <td className={`num ${styles.hideSm}`}>{Number(item.avg_cost) ? money(item.avg_cost) : '—'}</td>
                  <td className="num">{money(item.stock_value)}</td>
                  <td className={`num ${styles.hideMd}`}>{item.price === null ? '—' : money(item.price)}</td>
                  <td className={`num ${styles.hideMd}`}>{margin(item)}</td>
                  <ListFieldCells list={listFields} id={item.id} />
                  <td>
                    <div className="row-actions">
                      <button type="button" className="small" aria-label={`Adjust stock of ${item.name}`} onClick={(e: MouseEvent) => { e.stopPropagation(); setAdjusting(item); }} onKeyDown={(e) => e.stopPropagation()}>Adjust</button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      <Drawer open={!!open} title={open?.name || ''} subtitle={open ? <span className={styles.sku}>{open.sku}</span> : undefined} onClose={() => setOpen(null)}
        footer={open && (
          <>
            <button type="button" className="danger" disabled={busy} aria-busy={busy || undefined} onClick={() => remove(open)}>{busy ? 'Working…' : 'Delete'}</button>
            <button onClick={() => fromDrawer(() => setItemForm(editForm(open)))}>Edit</button>
            <button onClick={() => fromDrawer(() => setCosting(open))}>Set cost</button>
            <button className="primary" onClick={() => fromDrawer(() => setAdjusting(open))}>Adjust stock</button>
          </>
        )}>
        {open && <><ItemPhotos key={open.id} item={open} tenantId={tenant || ''} canEdit={canEdit} onChanged={reloadPhotos} /><ItemDetails item={open} places={places} suppliers={suppliers} tags={tags.items[open.id]} /><Attachments recordType="item" recordId={open.id} /></>}
      </Drawer>

      {itemForm && (
        <ItemForm initial={itemForm} controls={controls} tags={tags.loaded ? tags.items[itemForm.id] || [] : null} knownTags={tags.tags.map((row) => row.name)} categories={categories} suppliers={suppliers} places={activePlaces}
          onClose={() => setItemForm(null)} onSaved={async () => { await Promise.all([load(), tags.reload()]); toast.success(itemForm.id ? `${words.item} saved` : `${words.item} added`, { detail: itemForm.name }); }} />
      )}
      {adjusting && (
        <AdjustStock item={adjusting} places={places} onClose={() => setAdjusting(null)} onSaved={load} />
      )}
      {costing && (
        <CostForm item={costing} onClose={() => setCosting(null)}
          onSaved={async () => { await load(); toast.success('Cost set', { detail: `${costing.name} is valued at the new cost.` }); }} />
      )}
      {managingCategories && <ItemCategories rows={categories} onClose={() => setManagingCategories(false)} onSaved={load} />}
      {pricing && <PriceItems ids={selection.selected} controls={controls} onClose={() => setPricing(false)} onDone={load} />}
    </div>
  );
}

// What the drawer shows: the numbers, where it is, and every stock change
function ItemDetails({ item, places, suppliers, tags }: { item: any; places: any[]; suppliers: any[]; tags?: string[] }) {
  const [rows, setRows] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [moved, setMoved] = useState(0);

  useEffect(() => {
    setRows(null);
    setError('');
    api.get(`/api/inventory/items/${item.id}/movements`).then(setRows).catch((err) => setError(err.message));
  }, [item.id, moved]);

  const state = stockLevel(item);
  const held = places.filter((row) => levelAt(item, row.id) > 0);
  const most = Math.max(1, ...held.map((row) => levelAt(item, row.id)));
  const supplier = suppliers.find((row) => row.id === item.vendor_id)?.name;

  return (
    <>
      <div className={styles.drawerTop}>
        <div className={styles.tile}><span className="stat-label">On hand</span><strong>{count(item.quantity)} <span className="muted small">{item.unit}</span></strong></div>
        <div className={styles.tile}><span className="stat-label">Value</span><strong>{money(item.stock_value)}</strong></div>
        <div className={styles.tile}><span className="stat-label">Margin</span><strong>{margin(item)}</strong></div>
      </div>
      <div style={{ marginBottom: 20 }}>
        <div className="row-actions" style={{ justifyContent: 'space-between', marginBottom: 8 }}>
          <span className={`badge ${state === 'good' ? 'active' : state}`}>{STOCK_WORDS[state]}</span>
          <span className="muted small">Reorder at {item.reorder_level}{item.reorder_to > item.reorder_level ? `, up to ${item.reorder_to}` : ''}</span>
        </div>
        <StockBar item={item} bare />
      </div>
      <dl className={styles.facts}>
        <div><dt>SKU</dt><dd className={styles.sku}>{item.sku}</dd></div>
        <div><dt>Barcode</dt><dd className={styles.sku}>{item.barcode || '—'}</dd></div>
        <div><dt>Category</dt><dd>{item.category?.name || 'None'}</dd></div>
        <div><dt>Usual supplier</dt><dd>{supplier || 'None'}</dd></div>
        <div><dt>Tags</dt><dd>{tags?.length ? tags.join(', ') : 'None'}</dd></div>
        <div><dt>Average cost</dt><dd>{Number(item.avg_cost) ? money(item.avg_cost) : '—'}</dd></div>
        <div><dt>Selling price</dt><dd>{item.price === null ? '—' : money(item.price)}</dd></div>
      </dl>

      <AvailabilityPanel item={item} reloadKey={moved} />

      {places.length > 1 && (
        <>
          <h3 className={styles.section}>Where it is</h3>
          {held.length === 0 ? <p className="muted">None in any place.</p> : (
            <div className={styles.places}>
              {held.map((row) => (
                <div key={row.id} className={styles.place}>
                  <span>{row.name}</span>
                  <span className={styles.bar}><span style={{ width: `${Math.round((levelAt(item, row.id) / most) * 100)}%` }} /></span>
                  <strong className="num">{levelAt(item, row.id)}</strong>
                </div>
              ))}
            </div>
          )}
        </>
      )}

      <UnitsPanel item={item} />
      <CostMethodPanel item={item} reloadKey={moved} onChanged={() => setMoved((n) => n + 1)} />
      <StockStatusPanel item={item} reloadKey={moved} />
      <LotsPanel item={item} places={places} onChanged={() => setMoved((n) => n + 1)} />

      <h3 className={styles.section}>Stock changes</h3>
      <ErrorNotice message={error} onRetry={() => setMoved((n) => n + 1)} />
      {!rows && !error && <div style={{ display: 'grid', gap: 12 }}>{[0, 1, 2].map((n) => <Skeleton key={n} height={28} />)}</div>}
      {rows && rows.length === 0 && <EmptyState compact icon="inventory" title="No stock changes yet" line="Sales, bills, counts and adjustments show up here." />}
      {rows && rows.length > 0 && (
        <ul className={styles.moves}>
          {rows.map((row) => {
            const way = row.change > 0 ? 'in' : row.change < 0 ? 'out' : '';
            return (
              <li key={row.id} className={styles.move}>
                <span className={`${styles.moveIcon} ${way ? styles[way] : ''}`} aria-hidden="true">
                  <Icon name={row.change > 0 ? 'plus' : row.change < 0 ? 'arrow-right' : 'money'} size={14} />
                </span>
                <span className={styles.moveText}>
                  <span>{row.reason || 'Stock change'}</span>
                  <span className="muted small">{formatDate(row.created_at)}{row.location?.name ? ` · ${row.location.name}` : ''}
                    {Number(row.cost) ? ` · ${Number(row.cost) > 0 ? '+' : '−'}${money(Math.abs(Number(row.cost)))}` : ''}</span>
                </span>
                <span className={`${styles.moveQty} ${way ? styles[way] : ''}`}>{row.change > 0 ? `+${row.change}` : row.change || '—'}</span>
              </li>
            );
          })}
        </ul>
      )}
    </>
  );
}

function ItemForm({ initial, controls, tags, knownTags, categories, suppliers, places, onClose, onSaved }: {
  initial: any; controls: StockControls | null; tags: string[] | null; knownTags: string[]; categories: Category[]; suppliers: any[]; places: any[]; onClose: () => void; onSaved: () => void;
}) {
  const [form, setForm] = useState<any>(initial);
  // Null until someone changes them, so tags that load late (or not at all) are never overwritten
  const [chosenTags, setChosenTags] = useState<string[] | null>(null);
  const [error, setError] = useState('');
  const set = (field: string, value: string) => setForm({ ...form, [field]: value });

  const custom = useRecordFields('item', initial.id);

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      const { sku, name, barcode, unit, category_id, vendor_id, quantity, unit_cost, location_id, price, reorder_level, reorder_to } = form;
      const details = { sku, name, barcode, unit, category_id, vendor_id, price, reorder_level, reorder_to };
      try {
        const saved = form.id ? await api.put(`/api/inventory/items/${form.id}`, details) : await api.post('/api/inventory/items', { ...details, quantity, unit_cost, location_id });
        const id = form.id || saved?.id || saved?.item?.id;
        await custom.save(id).catch((err: any) => toast.error('Custom fields not saved', { detail: err.message }));
        if (id && chosenTags) {
          await rpc('inventory', 'set_item_tags', { p_item: id, p_names: chosenTags }).catch((err: any) => toast.error('Tags not saved', { detail: err.message }));
        }
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={form.id ? 'Edit item' : 'New item'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid" style={{ alignItems: 'start' }}>
          <label>SKU<input required maxLength={100} value={form.sku} onChange={(e) => set('sku', e.target.value)} /></label>
          <label>Name<input required maxLength={200} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Barcode<input maxLength={64} placeholder="Optional" value={form.barcode} onChange={(e) => set('barcode', e.target.value)} /></label>
          <label>Counted in
            <input list="inventory-units" maxLength={20} value={form.unit} onChange={(e) => set('unit', e.target.value)} />
            <datalist id="inventory-units">{UNITS.map((unit) => <option key={unit} value={unit} />)}</datalist>
          </label>
          <label>Category
            <select value={form.category_id} onChange={(e) => set('category_id', e.target.value)}>
              <option value="">None</option>
              {categories.map((row) => <option key={row.id} value={row.id}>{row.path}</option>)}
            </select>
          </label>
          <label>Usual supplier
            <select value={form.vendor_id} onChange={(e) => set('vendor_id', e.target.value)}>
              <option value="">None</option>
              {suppliers.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
            </select>
          </label>
          {!form.id && (
            <>
              <label>Opening stock<input type="number" min="0" step="1" value={form.quantity} onChange={(e) => set('quantity', e.target.value)} /></label>
              <label>Cost of each<input type="number" min="0" step="0.0001" placeholder="Unknown" value={form.unit_cost} onChange={(e) => set('unit_cost', e.target.value)} /></label>
              {places.length > 1 && (
                <label>Kept at
                  <select value={form.location_id} onChange={(e) => set('location_id', e.target.value)}>
                    <option value="">{places.find((row) => row.is_main)?.name || 'Main warehouse'}</option>
                    {places.filter((row) => !row.is_main).map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
                  </select>
                </label>
              )}
            </>
          )}
          <div>
            <label>Selling price<input type="number" min="0" step="0.01" value={form.price} onChange={(e) => set('price', e.target.value)} /></label>
            <PriceSuggestion cost={Number(form.id ? form.avg_cost : form.unit_cost)} controls={controls} onUse={(price) => set('price', price)} />
          </div>
          <label>Reorder level<input type="number" min="0" step="1" value={form.reorder_level} onChange={(e) => set('reorder_level', e.target.value)} /></label>
          <label>Order up to<input type="number" min="0" step="1" value={form.reorder_to} onChange={(e) => set('reorder_to', e.target.value)} /></label>
          <TagInput disabled={!tags} value={chosenTags || tags || []} known={knownTags} onChange={setChosenTags} />
        </div>
        <RecordFieldInputs custom={custom} />
        <p className="muted">
          When stock (plus what's already on order) falls to the reorder level, Reorder suggests enough to get back to "order up to".
        </p>
        {!form.id && Number(form.quantity) > 0 && Number(form.unit_cost) > 0 && (
          <p className="muted">Opening stock of {money(Number(form.quantity) * Number(form.unit_cost))} goes on the books against Owner's Equity.</p>
        )}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function CostForm({ item, onClose, onSaved }: { item: any; onClose: () => void; onSaved: () => void }) {
  const [cost, setCost] = useState(Number(item.avg_cost) ? String(Number(item.avg_cost)) : '');
  const [error, setError] = useState('');
  const newValue = Math.round(item.quantity * Number(cost || 0) * 100) / 100;
  const difference = newValue - Number(item.stock_value);

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await api.post(`/api/inventory/items/${item.id}/cost`, { unit_cost: cost });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Set cost of ${item.name}`} onClose={onClose}>
      <p className="muted">
        For stock you had before costs were tracked, or a cost that was wrong. The {item.quantity} on hand will be valued at this cost,
        and the difference goes to Owner's Equity. Only owners and admins can do this.
      </p>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Cost of each<input required type="number" min="0" step="0.0001" value={cost} onChange={(e) => setCost(e.target.value)} /></label>
        </div>
        {cost !== '' && (
          <p>Value {money(item.stock_value)} → {money(newValue)}{Math.round(difference * 100) !== 0 && ` (${difference > 0 ? '+' : ''}${money(difference)})`}</p>
        )}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{busy ? 'Saving…' : 'Set cost'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

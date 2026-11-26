import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import { TIERS, TIER_LABELS, loadPriceBook } from '@/components/FieldPriceBook';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function FieldPriceBookPage() {
  return <AppShell><PriceBookApp /></AppShell>;
}

type Tab = 'services' | 'materials';
const blank = (value: any) => (value === null || value === undefined ? '' : String(value));

function PriceBookApp() {
  const router = useRouter();
  const account = useAccount();
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [editService, setEditService] = useState<any>(null);
  const [editMaterial, setEditMaterial] = useState<any>(null);
  const [search, setSearch] = useState('');
  const tab: Tab = router.query.tab === 'materials' ? 'materials' : 'services';
  const setTab = (key: Tab) => router.replace({ pathname: router.pathname, query: key === 'services' ? {} : { tab: key } }, undefined, { shallow: true, scroll: false });
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await loadPriceBook(true));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const manager = !!data?.can_manage || !!account?.isManager;
  const currency = data?.currency;
  const q = search.trim().toLowerCase();
  const services: any[] = useMemo(() => (data?.services || []).filter((sv: any) => !q
    || [sv.code, sv.name, sv.category, sv.family].some((v) => String(v || '').toLowerCase().includes(q))), [data, q]);
  const materials: any[] = useMemo(() => (data?.materials || []).filter((m: any) => !q
    || [m.name, m.sku].some((v) => String(v || '').toLowerCase().includes(q))), [data, q]);

  const removeService = (sv: any) => run(async () => {
    if (!(await confirmDialog(`Delete ${sv.code} ${sv.name}? Estimates and jobs that already use it keep their lines.`))) return;
    try {
      await rpc('field', 'pb_delete_service', { p_id: sv.id });
      toast.success('Service deleted');
      await load();
    } catch (err: any) {
      toast.error('The service wasn’t deleted', { detail: err.message });
    }
  });
  const removeMaterial = (m: any) => run(async () => {
    if (!(await confirmDialog(`Take ${m.name} out of the price book? The stock item stays in Inventory.`))) return;
    try {
      await rpc('field', 'pb_delete_material', { p_id: m.id });
      toast.success('Material removed');
      await load();
    } catch (err: any) {
      toast.error('The material wasn’t removed', { detail: err.message });
    }
  });

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Price book</h1>
          <p className="muted">Fixed prices for the work you do most, and the markup on materials. Pick them into estimates and jobs instead of typing each line.</p>
        </div>
        {manager && <button className="primary" onClick={() => (tab === 'materials' ? setEditMaterial({}) : setEditService({}))}><Icon name="plus" size={16} /> {tab === 'materials' ? 'Add material' : 'New service'}</button>}
      </div>
      <ErrorNotice message={error} onRetry={load} />

      <div className={s.toolbar}>
        <div className={s.segWrap}>
          <Segmented label="Price book" value={tab} onChange={setTab}
            options={[{ value: 'services', label: `Flat-rate services (${(data?.services || []).length})` }, { value: 'materials', label: `Materials (${(data?.materials || []).length})` }]} />
        </div>
        <input type="search" aria-label="Search the price book" placeholder={tab === 'materials' ? 'Search by name or SKU' : 'Search by code, name, category or family'} value={search} onChange={(e) => setSearch(e.target.value)} />
      </div>

      {!data && !error && <SkeletonTable rows={4} columns={5} />}

      {data && tab === 'services' && (
        (data.services || []).length === 0 ? (
          <div className="card">
            <EmptyState icon="docs" title="No flat-rate services yet" line="Set a fixed price for jobs like an annual boiler service, with the labour and materials it includes. Group versions into Good, Better and Best."
              action={manager ? { label: 'New service', onClick: () => setEditService({}) } : undefined} />
          </div>
        ) : services.length === 0 ? (
          <div className="card"><EmptyState compact icon="search" title="No services match" line="Try another word." action={{ label: 'Clear search', onClick: () => setSearch('') }} /></div>
        ) : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Service</th><th className={s.hidePhone}>Category</th><th className={`num ${s.hidePhone}`}>Includes</th><th className="num">Price</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {services.map((sv) => (
                  <tr key={sv.id} style={sv.active ? undefined : { opacity: 0.6 }}>
                    <td>
                      <strong>{sv.code}</strong> {sv.name}
                      {sv.tier && <span className="badge" style={{ marginLeft: 6 }}>{sv.family}: {TIER_LABELS[sv.tier]}</span>}
                      {!sv.active && <span className="badge" style={{ marginLeft: 6 }}>Off</span>}
                      {sv.customer_description && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{sv.customer_description}</div>}
                    </td>
                    <td className={s.hidePhone}>{sv.category || <span className="muted">None</span>}</td>
                    <td className={`num ${s.hidePhone}`}>
                      {sv.labour_hours > 0 ? `${Number(sv.labour_hours)} h` : '0 h'}{sv.materials?.length ? ` + ${sv.materials.length} material${sv.materials.length === 1 ? '' : 's'}` : ''}
                      <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>Cost of materials {money(sv.materials_cost, currency)}</div>
                    </td>
                    <td className="num"><strong>{money(sv.price, currency)}</strong>
                      {Number(sv.suggested_price) > 0 && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>Built up {money(sv.suggested_price, currency)}</div>}
                    </td>
                    <td className={s.rowActions}>
                      {manager && <button className="small ghost" onClick={() => setEditService(sv)} aria-label={`Edit ${sv.code}`}>Edit</button>}
                      {manager && <button className="small ghost danger" onClick={() => removeService(sv)} disabled={busy} aria-label={`Delete ${sv.code}`}>Delete</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )
      )}

      {data && tab === 'materials' && (
        (data.materials || []).length === 0 ? (
          <div className="card">
            <EmptyState icon="inventory" title="No materials yet" line="Add stock items with a markup. Their sell price is the average cost plus your markup, and it follows the cost as it changes."
              action={manager ? { label: 'Add material', onClick: () => setEditMaterial({}) } : undefined} />
          </div>
        ) : materials.length === 0 ? (
          <div className="card"><EmptyState compact icon="search" title="No materials match" line="Try another word." action={{ label: 'Clear search', onClick: () => setSearch('') }} /></div>
        ) : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Material</th><th className={`num ${s.hidePhone}`}>Average cost</th><th className="num">Markup</th><th className="num">Sell price</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {materials.map((m) => (
                  <tr key={m.id} style={m.active ? undefined : { opacity: 0.6 }}>
                    <td><strong>{m.name}</strong>{!m.active && <span className="badge" style={{ marginLeft: 6 }}>Off</span>}
                      <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{[m.sku, `${Number(m.in_stock)} in stock`].filter(Boolean).join(' · ')}</div></td>
                    <td className={`num ${s.hidePhone}`}>{m.no_cost ? <span className="muted">No cost yet</span> : money(m.cost, currency)}</td>
                    <td className="num">{m.no_cost ? <span className="muted">Uses list price</span> : `${Number(m.markup_pct)}%`}</td>
                    <td className="num"><strong>{money(m.sell, currency)}</strong></td>
                    <td className={s.rowActions}>
                      {manager && <button className="small ghost" onClick={() => setEditMaterial(m)} aria-label={`Edit ${m.name}`}>Edit</button>}
                      {manager && <button className="small ghost danger" onClick={() => removeMaterial(m)} disabled={busy} aria-label={`Remove ${m.name}`}>Remove</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )
      )}

      {editService && <ServiceForm service={editService} book={data} onClose={() => setEditService(null)} onSaved={async () => { setEditService(null); await load(); }} />}
      {editMaterial && <MaterialForm material={editMaterial} onClose={() => setEditMaterial(null)} onSaved={async () => { setEditMaterial(null); await load(); }} />}
    </div>
  );
}

// Search inventory items, for materials and for what a service includes
function ItemSearch({ onPick, exclude = [] }: { onPick: (item: any) => void; exclude?: string[] }) {
  const [search, setSearch] = useState('');
  const [items, setItems] = useState<any[] | null>(null);
  useEffect(() => {
    const timer = setTimeout(() => {
      rpc('field', 'pb_items', { p_search: search || null }).then(setItems).catch(() => setItems([]));
    }, search ? 250 : 0);
    return () => clearTimeout(timer);
  }, [search]);
  const shown = (items || []).filter((i) => !exclude.includes(i.id));
  return (
    <div style={{ display: 'grid', gap: 6 }}>
      <input type="search" aria-label="Find a stock item" placeholder="Find a stock item by name, SKU or barcode" value={search} onChange={(e) => setSearch(e.target.value)} />
      <div style={{ display: 'grid', gap: 2, maxHeight: 180, overflowY: 'auto' }} role="list" aria-label="Stock items">
        {items === null && <span className="muted">Loading…</span>}
        {items !== null && shown.length === 0 && <span className="muted">No stock items found. Add them in Inventory first.</span>}
        {shown.map((i) => (
          <div key={i.id} role="listitem" style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'center', padding: '3px 0', borderBottom: '1px solid var(--border)' }}>
            <span style={{ minWidth: 0 }}>{i.name}<span className="muted" style={{ fontSize: 'var(--text-xs)' }}>{i.sku ? ` · ${i.sku}` : ''} · cost {money(i.cost)}</span></span>
            <button type="button" className="small" onClick={() => onPick(i)} aria-label={`Choose ${i.name}`}>Choose</button>
          </div>
        ))}
      </div>
    </div>
  );
}

function ServiceForm({ service, book, onClose, onSaved }: { service: any; book: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({
    code: blank(service.code), name: blank(service.name), customer_description: blank(service.customer_description), category: blank(service.category),
    family: blank(service.family), tier: blank(service.tier), price: blank(service.price), labour_hours: blank(service.labour_hours || ''),
    active: service.active !== false
  });
  const [mats, setMats] = useState<any[]>((service.materials || []).map((m: any) => ({ ...m, quantity: String(m.quantity) })));
  const [adding, setAdding] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: any) => setForm((f) => ({ ...f, [key]: value }));
  const currency = book?.currency;
  const labour = (Number(form.labour_hours) || 0) * Number(book?.labour_rate || 0);
  const priceOf = (m: any) => {
    const known = (book?.materials || []).find((row: any) => row.item_id === m.item_id);
    return known ? Number(known.sell) : Number(m.sell ?? m.list_price ?? 0);
  };
  const matSell = mats.reduce((sum, m) => sum + priceOf(m) * (Number(m.quantity) || 0), 0);
  const matCost = mats.reduce((sum, m) => sum + Number(m.cost || 0) * (Number(m.quantity) || 0), 0);
  const price = Number(form.price) || 0;

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('field', 'pb_save_service', { p_id: service.id || null, p_data: { ...form, materials: mats.map((m) => ({ item_id: m.item_id, quantity: m.quantity })) } });
        toast.success(service.id ? 'Service saved' : 'Service added');
        await onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={service.id ? `Edit ${service.code}` : 'New flat-rate service'} onClose={onClose}>
      <form onSubmit={submit} style={{ display: 'grid', gap: 14 }}>
        <div className="form-grid">
          <label>Code<input required maxLength={40} value={form.code} onChange={(e) => set('code', e.target.value)} placeholder="BOIL-01" /></label>
          <label>Name<input required maxLength={200} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="Annual boiler service" /></label>
          <label style={{ gridColumn: '1 / -1' }}>What the customer reads<textarea rows={2} maxLength={2000} value={form.customer_description} onChange={(e) => set('customer_description', e.target.value)}
            placeholder="Full safety check, clean and test, with a written report" /></label>
          <label>Category<input maxLength={80} list="pb-categories" value={form.category} onChange={(e) => set('category', e.target.value)} placeholder="Heating" />
            <datalist id="pb-categories">{(book?.categories || []).map((c: string) => <option key={c} value={c} />)}</datalist>
          </label>
          <label>Fixed price ({currency || 'USD'})<input required type="number" min="0" step="0.01" value={form.price} onChange={(e) => set('price', e.target.value)} /></label>
          <label>Labour hours included<input type="number" min="0" max="1000" step="0.25" value={form.labour_hours} onChange={(e) => set('labour_hours', e.target.value)} /></label>
          <label>Family (for tiers)<input maxLength={120} list="pb-families" value={form.family} onChange={(e) => set('family', e.target.value)} placeholder="Boiler replacement" />
            <datalist id="pb-families">{(book?.families || []).map((f: string) => <option key={f} value={f} />)}</datalist>
          </label>
          <label>Tier
            <select value={form.tier} onChange={(e) => set('tier', e.target.value)}>
              <option value="">No tier</option>
              {TIERS.map((t) => <option key={t} value={t}>{TIER_LABELS[t]}</option>)}
            </select>
          </label>
          <label className={s.inlineCheck} style={{ alignSelf: 'end' }}><input type="checkbox" checked={form.active} onChange={(e) => set('active', e.target.checked)} /> Can be picked</label>
        </div>

        <fieldset className="card" style={{ display: 'grid', gap: 8, margin: 0 }}>
          <legend style={{ fontWeight: 600 }}>Materials included</legend>
          {mats.length === 0 && <p className="muted" style={{ margin: 0, fontSize: 'var(--text-sm)' }}>Parts the fixed price covers. On a job they can come off stock at no extra charge.</p>}
          {mats.map((m, i) => (
            <div key={m.item_id} style={{ display: 'grid', gridTemplateColumns: 'minmax(0, 3fr) minmax(70px, 1fr) auto', gap: 6, alignItems: 'center' }}>
              <span style={{ minWidth: 0, overflowWrap: 'anywhere' }}>{m.name}<span className="muted" style={{ fontSize: 'var(--text-xs)' }}> · {money(priceOf(m), currency)} each</span></span>
              <input type="number" min="0.001" step="any" aria-label={`Quantity of ${m.name}`} value={m.quantity} onChange={(e) => setMats(mats.map((r, n) => (n === i ? { ...r, quantity: e.target.value } : r)))} />
              <button type="button" className="ghost small" aria-label={`Remove ${m.name}`} onClick={() => setMats(mats.filter((_, n) => n !== i))}><Icon name="x" size={14} /></button>
            </div>
          ))}
          {adding ? (
            <>
              <ItemSearch exclude={mats.map((m) => m.item_id)} onPick={(item) => { setMats([...mats, { item_id: item.id, name: item.name, cost: item.cost, list_price: item.list_price, quantity: '1' }]); setAdding(false); }} />
              <div><button type="button" className="small ghost" onClick={() => setAdding(false)}>Done</button></div>
            </>
          ) : mats.length < 30 && <div><button type="button" className="small ghost" onClick={() => setAdding(true)}><Icon name="plus" size={14} /> Add a material</button></div>}
        </fieldset>

        <div className={s.statLine}><span className="muted">Labour {money(labour, currency)} + materials {money(matSell, currency)} = built-up price</span><strong>{money(labour + matSell, currency)}</strong></div>
        {price > 0 && <div className={s.statLine}><span className="muted">Left after the cost of materials</span><strong>{money(price - matCost, currency)}</strong></div>}
        {!Number(book?.labour_rate) && <p className="muted" style={{ margin: 0, fontSize: 'var(--text-sm)' }}>Set a labour rate in Settings, Billing and planning, to see labour in the built-up price.</p>}
        <ErrorNotice message={error} />
        <div className="form-actions" style={{ marginTop: 0 }}>
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : service.id ? 'Save' : 'Add service'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function MaterialForm({ material, onClose, onSaved }: { material: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [item, setItem] = useState<any>(material.item_id ? { id: material.item_id, name: material.name, cost: material.cost, list_price: material.list_price } : null);
  const [markup, setMarkup] = useState(blank(material.markup_pct ?? '30'));
  const [active, setActive] = useState(material.active !== false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const cost = Number(item?.cost || 0);
  const sell = cost > 0 ? Math.round(cost * (1 + (Number(markup) || 0) / 100) * 100) / 100 : Number(item?.list_price || 0);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!item) return setError('Choose a stock item');
    return run(async () => {
      try {
        await rpc('field', 'pb_save_material', { p_item: item.id, p_data: { markup_pct: markup, active } });
        toast.success('Material saved', { detail: `${item.name} sells at ${money(sell)}` });
        await onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={material.id ? `Edit ${material.name}` : 'Add material'} onClose={onClose}>
      <form onSubmit={submit} style={{ display: 'grid', gap: 12 }}>
        {item ? (
          <div className={s.statLine}><span><strong>{item.name}</strong> <span className="muted">· cost {cost > 0 ? money(cost) : 'not known yet'}</span></span>
            {!material.id && <button type="button" className="small ghost" onClick={() => setItem(null)}>Change</button>}</div>
        ) : <ItemSearch onPick={setItem} />}
        <label>Markup on cost (%)<input type="number" min="0" max="1000" step="0.1" required value={markup} onChange={(e) => setMarkup(e.target.value)} /></label>
        <label className={s.inlineCheck}><input type="checkbox" checked={active} onChange={(e) => setActive(e.target.checked)} /> Can be picked</label>
        {item && <div className={s.statLine}><span className="muted">{cost > 0 ? 'Sell price' : 'No cost yet, so it sells at the list price'}</span><strong>{money(sell)}</strong></div>}
        <ErrorNotice message={error} />
        <div className="form-actions" style={{ marginTop: 0 }}>
          <button className="primary" disabled={busy || !item} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

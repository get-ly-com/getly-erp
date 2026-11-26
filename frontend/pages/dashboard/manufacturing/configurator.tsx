import Link from 'next/link';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import ManufacturingNav from '@/components/ManufacturingNav';
import { ItemSelect, qty, text, useLookups } from '@/components/MfgKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, money } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';

export default function ProductConfigurator() {
  return <AppShell><ConfiguratorApp /></AppShell>;
}

function ConfiguratorApp() {
  const canEdit = useAccount()?.canEdit;
  const lookups = useLookups();
  const [products, setProducts] = useState<any[] | null>(null);
  const [options, setOptions] = useState<any[]>([]);
  const [rules, setRules] = useState<any[]>([]);
  const [chosen, setChosen] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [error, setError] = useState('');

  const load = async () => {
    try {
      const [p, o, r] = await Promise.all([
        rows('mfg', 'config_products', (q) => q.order('name')),
        rows('mfg', 'config_options', (q) => q.eq('active', true).order('position')),
        rows('mfg', 'config_rules')
      ]);
      setProducts(p);
      setOptions(o);
      setRules(r);
      setChosen((c) => c || p.find((x: any) => x.active)?.id || '');
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);
  const product = (products || []).find((p) => p.id === chosen);

  return (
    <div className={`stack ${s.page}`}>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Product configurator</h1>
          <p className="muted">Pick options for a made-to-order product. The price adds up as you go, the rules stop combinations you can&apos;t build, and you get a quote line and a matching bill of materials.</p>
        </div>
        {canEdit && <button type="button" onClick={() => setEditing({})}>New configurable product</button>}
      </div>
      <ErrorNotice message={error} onRetry={() => load()} />
      {products === null ? <div className="card"><SkeletonTable rows={3} columns={3} /></div> : products.length === 0 ? (
        <div className="card"><EmptyState icon="manufacturing" title="No configurable products yet" line="Start with a product that has a bill of materials, then add option groups like Size, Finish or Motor, each with a price add-on and the parts it adds."
          action={canEdit ? { label: 'New configurable product', onClick: () => setEditing({}) } : undefined} /></div>
      ) : (
        <>
          <div className={s.toolbar}>
            <label>Product{' '}
              <select value={chosen} onChange={(e) => setChosen(e.target.value)}>
                {products.map((p) => <option key={p.id} value={p.id}>{p.name}{p.active ? '' : ' (paused)'}</option>)}
              </select>
            </label>
            {canEdit && product && <button type="button" id="cfg-edit" onClick={() => setEditing(product)}>Edit options</button>}
          </div>
          {product && <Builder key={product.id} product={product} options={options.filter((o) => o.product_id === product.id)} canEdit={!!canEdit} />}
        </>
      )}
      {editing && (
        <ProductForm product={editing.id ? editing : undefined} options={options.filter((o) => o.product_id === editing.id)}
          rules={rules.filter((r) => r.product_id === editing.id)} lookups={lookups} onClose={() => setEditing(null)} onSaved={load} />
      )}
    </div>
  );
}

function Builder({ product, options, canEdit }: { product: any; options: any[]; canEdit: boolean }) {
  const groups = useMemo(() => {
    const map = new Map<string, any[]>();
    options.forEach((o) => map.set(o.group_name, [...(map.get(o.group_name) || []), o]));
    return Array.from(map.entries());
  }, [options]);
  const [picked, setPicked] = useState<Record<string, string>>({});
  const [count, setCount] = useState('1');
  const [check, setCheck] = useState<any>(null);
  const [contacts, setContacts] = useState<any[]>([]);
  const [contact, setContact] = useState('');
  const [made, setMade] = useState<any>(null);
  const { busy, run } = useSubmit();
  const ids = Object.values(picked).filter(Boolean);

  useEffect(() => { api.get('/api/crm/contacts').then((l) => setContacts(Array.isArray(l) ? l : l?.contacts || [])).catch(() => setContacts([])); }, []);
  useEffect(() => {
    if (!Number(count)) return;
    const timer = setTimeout(() => {
      rpc('mfg', 'configure', { p_product: product.id, p_options: ids, p_quantity: Number(count), p_contact: null, p_company: null, p_make: false })
        .then(setCheck).catch((err) => setCheck({ ok: false, problems: [err.message] }));
    }, 150);
    return () => clearTimeout(timer);
  }, [JSON.stringify(picked), count, product.id]);

  const make = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        const r = await rpc<any>('mfg', 'configure', { p_product: product.id, p_options: ids, p_quantity: Number(count), p_contact: contact, p_company: null, p_make: true });
        if (!r.ok) { setCheck(r); return; }
        setMade(r);
        toast.success(`Quote ${r.quote_number} drafted`, { detail: r.bom_version ? `Bill of materials version ${r.bom_version} saved for this build` : r.summary });
      } catch (err: any) {
        toast.error(err.message);
      }
    });
  };

  return (
    <div className="card stack">
      {groups.length === 0 && (
        <EmptyState compact icon="manufacturing" title="No options yet" line="Add option groups like Size or Finish so people can build this product."
          action={canEdit ? { label: 'Edit options', onClick: () => document.getElementById('cfg-edit')?.click() } : undefined} />
      )}
      <div className="form-grid">
        {groups.map(([group, list]) => (
          <label key={group}>{group}{product.required_groups?.includes(group) ? '' : ' (optional)'}
            <select value={picked[group] || ''} onChange={(e) => setPicked({ ...picked, [group]: e.target.value })}>
              <option value="">{product.required_groups?.includes(group) ? 'Choose' : 'None'}</option>
              {list.map((o) => <option key={o.id} value={o.id}>{o.label}{Number(o.price_add) ? ` (${Number(o.price_add) > 0 ? '+' : ''}${money(o.price_add)})` : ''}</option>)}
            </select>
          </label>
        ))}
        <label>Quantity<input type="number" min={1} value={count} onChange={(e) => setCount(e.target.value)} /></label>
      </div>
      {check && (
        <div className={s.tiles} aria-live="polite">
          <div className={`${s.tile} ${check.ok ? s.tileGood : s.tileWarn}`}>
            <span className={s.tileLabel}>{check.ok ? '✓ Ready to quote' : '! Not buildable yet'}</span>
            <span className={s.tileValue}>{money(check.total ?? 0)}</span>
            <span className={s.tileNote}>{money(check.unit_price ?? 0)} each · {check.summary}</span>
          </div>
        </div>
      )}
      {check?.problems?.length > 0 && (
        <section className={`${s.attention} ${s.attnDanger}`} aria-label="What stops this build" role="alert">
          <span className={s.attnHead}><span aria-hidden="true">!</span> Fix {check.problems.length === 1 ? 'this' : `these ${check.problems.length}`} to quote</span>
          <ul className={s.attnList}>{check.problems.map((p: string) => <li key={p}>{p}</li>)}</ul>
        </section>
      )}
      {canEdit && check?.ok && (
        <form onSubmit={make} className={s.toolbar}>
          <select required aria-label="Customer contact" value={contact} onChange={(e) => setContact(e.target.value)}>
            <option value="">Choose who the quote is for</option>
            {contacts.map((c) => <option key={c.id} value={c.id}>{c.name}{c.email ? ` · ${c.email}` : ''}</option>)}
          </select>
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Making…' : 'Make quote and bill of materials'}</button>
          {made && <Link href={`/dashboard/crm/quote/${made.quote_id}`}>Open {made.quote_number}</Link>}
          {made?.bom_id && <Link href="/dashboard/manufacturing/boms">See BOM version {made.bom_version}</Link>}
        </form>
      )}
    </div>
  );
}

type OptionRow = { id?: string; group_name: string; label: string; price_add: string; bom_add: { item_id: string; quantity: string }[]; bom_remove: string[] };

function ProductForm({ product, options, rules, lookups, onClose, onSaved }: { product?: any; options: any[]; rules: any[]; lookups: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ name: text(product?.name), item_id: text(product?.item_id), base_price: text(product?.base_price ?? '0'), required: (product?.required_groups || []).join(', '), active: product ? product.active : true });
  const [rows_, setRows] = useState<OptionRow[]>(options.length ? options.map((o) => ({
    id: o.id, group_name: o.group_name, label: o.label, price_add: text(o.price_add),
    bom_add: (o.bom_add || []).map((a: any) => ({ item_id: a.item_id, quantity: text(a.quantity) })), bom_remove: o.bom_remove || []
  })) : [{ group_name: 'Size', label: '', price_add: '0', bom_add: [], bom_remove: [] }]);
  const name = (id: string) => { const o = options.find((x) => x.id === id); return o ? `${o.group_name}/${o.label}` : ''; };
  const [ruleRows, setRuleRows] = useState(rules.map((r) => ({ kind: r.kind, option: name(r.option_id), other: name(r.other_option_id) })));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const labels = rows_.filter((r) => r.group_name && r.label).map((r) => `${r.group_name}/${r.label}`);
  const edit = (i: number, patch: Partial<OptionRow>) => setRows(rows_.map((r, j) => (j === i ? { ...r, ...patch } : r)));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'save_config_product', {
          p_id: product?.id || null,
          p_data: {
            name: form.name, item_id: form.item_id, base_price: form.base_price, active: form.active,
            required_groups: form.required.split(',').map((x) => x.trim()).filter(Boolean),
            options: rows_.filter((r) => r.label).map((r, i) => ({ ...r, position: i, bom_add: r.bom_add.filter((a) => a.item_id && a.quantity) })),
            rules: ruleRows.filter((r) => r.option && r.other)
          }
        });
        toast.success('Product saved', { detail: form.name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={product ? `Edit ${product.name}` : 'New configurable product'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={120} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="Office desk" /></label>
          <ItemSelect items={lookups.items} value={form.item_id} onChange={(id) => setForm({ ...form, item_id: id })} label="Stock item it makes" required />
          <label>Base price<input inputMode="decimal" value={form.base_price} onChange={(e) => setForm({ ...form, base_price: e.target.value })} /></label>
          <label>Groups that must be chosen<input value={form.required} onChange={(e) => setForm({ ...form, required: e.target.value })} placeholder="Size, Finish" /></label>
        </div>
        <h3>Options</h3>
        {rows_.map((r, i) => (
          <div key={r.id || i} className="card stack" style={{ padding: 10, marginBottom: 8 }}>
            <div className="form-grid">
              <label>Group<input value={r.group_name} onChange={(e) => edit(i, { group_name: e.target.value })} /></label>
              <label>Option<input value={r.label} onChange={(e) => edit(i, { label: e.target.value })} /></label>
              <label>Price add-on<input inputMode="decimal" value={r.price_add} onChange={(e) => edit(i, { price_add: e.target.value })} /></label>
            </div>
            {r.bom_add.map((a, k) => (
              <div key={k} className="form-grid">
                <ItemSelect items={lookups.items} value={a.item_id} onChange={(id) => edit(i, { bom_add: r.bom_add.map((x, m) => (m === k ? { ...x, item_id: id } : x)) })} label="Adds part" />
                <label>Per unit<input inputMode="decimal" value={a.quantity} onChange={(e) => edit(i, { bom_add: r.bom_add.map((x, m) => (m === k ? { ...x, quantity: e.target.value } : x)) })} /></label>
              </div>
            ))}
            {r.bom_remove.length > 0 && <p className="muted" style={{ margin: 0 }}>Removes: {r.bom_remove.map((id) => lookups.itemName(id)).join(', ')} <button type="button" className="link" onClick={() => edit(i, { bom_remove: [] })}>Clear</button></p>}
            <div className={s.toolbar}>
              <button type="button" onClick={() => edit(i, { bom_add: [...r.bom_add, { item_id: '', quantity: '1' }] })}>Add a part</button>
              <ItemSelect hideLabel items={lookups.items} value="" blank="Remove a standard part…" label="Remove a standard part" onChange={(id) => id && edit(i, { bom_remove: Array.from(new Set([...r.bom_remove, id])) })} />
              <button type="button" onClick={() => setRows(rows_.filter((_, j) => j !== i))}>Remove option</button>
            </div>
          </div>
        ))}
        <button type="button" onClick={() => setRows([...rows_, { group_name: rows_[rows_.length - 1]?.group_name || '', label: '', price_add: '0', bom_add: [], bom_remove: [] }])}>Add an option</button>
        <h3>Rules</h3>
        {ruleRows.map((r, i) => (
          <div key={i} className="form-grid">
            <label>Option<select value={r.option} onChange={(e) => setRuleRows(ruleRows.map((x, j) => (j === i ? { ...x, option: e.target.value } : x)))}><option value="">Choose</option>{labels.map((l) => <option key={l}>{l}</option>)}</select></label>
            <label>Rule<select value={r.kind} onChange={(e) => setRuleRows(ruleRows.map((x, j) => (j === i ? { ...x, kind: e.target.value } : x)))}><option value="requires">needs</option><option value="excludes">cannot go with</option></select></label>
            <label>Other option<select value={r.other} onChange={(e) => setRuleRows(ruleRows.map((x, j) => (j === i ? { ...x, other: e.target.value } : x)))}><option value="">Choose</option>{labels.map((l) => <option key={l}>{l}</option>)}</select></label>
          </div>
        ))}
        <button type="button" onClick={() => setRuleRows([...ruleRows, { kind: 'excludes', option: '', other: '' }])}>Add a rule</button>
        <p className="muted">{qty(rows_.length)} options. The bill of materials for each build starts from the product&apos;s active one.</p>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy || undefined}>Save product</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

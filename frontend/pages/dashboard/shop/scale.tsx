import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import ErrorNotice from '@/components/ErrorNotice';
import { Attention } from '@/components/ShopNav';
import ShopNav, { amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { ScaleSettings, parseScaleBarcode, samePlu, weighedLine } from '@/lib/scaleLabels';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function ShopScale() {
  return <AppShell><ScaleApp /></AppShell>;
}

function ScaleApp() {
  const account = useAccount();
  const canManage = !!account?.isManager;
  const [data, setData] = useState<any>(null);
  const [items, setItems] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [search, setSearch] = useState('');
  const [test, setTest] = useState('');

  const load = useCallback(async () => {
    try {
      const [g, reg]: any = await Promise.all([rpc('commerce', 'grocery_data'), rpc('commerce', 'register_data')]);
      setData(g); setItems(reg?.items || []); setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const info = useMemo(() => new Map<string, any>((data?.items || []).map((g: any) => [g.item_id, g])), [data]);
  const cur = data?.currency;

  const head = (
    <div className="page-head">
      <div>
        <h1>Scale and weighed items</h1>
        <p className="muted">Scan the label your scale prints and the register charges exactly the price on it. Set how your scale writes its labels, then give each weighed item its scale code and price per kg.</p>
      </div>
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Scale settings didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={5} columns={4} /></div>;

  const read = parseScaleBarcode(test, data.scale as ScaleSettings);
  const match = read ? items.find((i) => samePlu(info.get(i.id)?.plu, read.plu)) : null;
  const g = match ? info.get(match.id) : null;
  const line = read && match && g?.price_per_kg ? weighedLine(read, Number(g.price_per_kg), Number(g.step_grams), Number(match.price)) : null;
  const rows = items.filter((i) => !search.trim() || `${i.name} ${i.sku || ''} ${i.barcode || ''}`.toLowerCase().includes(search.trim().toLowerCase())).slice(0, 200);

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <Attention clear="Every item sold by weight has a scale code and a price per kg." items={[
        (() => { const n = (data.items || []).filter((g: any) => g.by_weight && (!g.plu || !(Number(g.price_per_kg) > 0))).length; return n > 0 && { label: `${n} weighed ${n === 1 ? 'item is' : 'items are'} missing a scale code or price per kg`, tone: 'danger' as const, cta: 'Fix below' }; })()
      ]} />
      <ScaleForm settings={data.scale} canManage={canManage} onSaved={load} />

      <section className="card">
        <h3 className={s.title}>Try a label <span className="muted small">Scan or type a scale barcode to see how the register reads it</span></h3>
        <input value={test} onChange={(e) => setTest(e.target.value.replace(/\D/g, '').slice(0, 13))} placeholder="13 digits, for example 2101234002508" inputMode="numeric" aria-label="Scale barcode to try" style={{ maxWidth: 320 }} />
        {test.length === 13 && (
          !read ? <p className="error">That is not a scale label under these settings (wrong prefix or check digit).</p>
            : <p>Item code <strong>{read.plu}</strong>, {read.kind === 'price' ? <>price <strong>{amount(read.value, cur)}</strong></> : <>weight <strong>{read.value.toFixed(3)} kg</strong></>}
              {match ? <> → <strong>{match.name}</strong>{line && <>: {line.grams} g, customer pays {amount(line.amount, cur)}</>}</> : <span className="error"> → no item has scale code {read.plu}</span>}</p>
        )}
      </section>

      <section className="card">
        <div className={s.title}>
          <input type="search" value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Find an item" aria-label="Find an item" style={{ maxWidth: 300 }} />
          <span className="muted small">Pack size is used for unit prices on shelf labels.</span>
        </div>
        <div className={`table-wrap ${s.hide3} ${s.hide5} ${s.hide6}`}><table>
          <thead><tr><th>Item</th><th>Sold by weight</th><th>Scale code</th><th className="num">Price per kg</th><th>Stock counted in</th><th>Pack size</th><th /></tr></thead>
          <tbody>{rows.map((i) => {
            const x = info.get(i.id);
            return (
              <tr key={i.id}>
                <td>{i.name}</td><td>{x?.by_weight ? 'Yes' : ''}</td><td>{x?.plu || ''}</td>
                <td className="num">{x?.price_per_kg ? amount(x.price_per_kg, cur) : ''}</td>
                <td>{x?.by_weight ? `${x.step_grams} g steps (${i.quantity} in stock)` : i.unit || ''}</td>
                <td>{x?.content_qty ? `${Number(x.content_qty)} ${x.content_unit}` : ''}</td>
                <td>{canManage && <button type="button" className="small" onClick={() => setEditing({ item: i, info: x })}>Edit</button>}</td>
              </tr>
            );
          })}</tbody>
        </table></div>
      </section>
      {editing && <ItemForm item={editing.item} info={editing.info} currency={cur} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
    </div>
  );
}

function ScaleForm({ settings, canManage, onSaved }: { settings: any; canManage: boolean; onSaved: () => void }) {
  const [form, setForm] = useState({ ...settings });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try { await rpc('commerce', 'save_scale_settings', { p_data: form }); toast.success('Scale settings saved'); setProblem(''); onSaved(); } catch (err: any) { setProblem(err.message); }
    });
  };
  const first = String(form.prefixes || '').split(',')[0]?.trim() || '2';
  const valueDigits = 12 - first.length - Number(form.code_digits) - (form.value_check ? 1 : 0);
  return (
    <form className="card" onSubmit={submit}>
      <h3 className={s.title}>Your scale’s labels {!settings.saved && <span className="muted small">Not saved yet, showing the usual layout</span>}</h3>
      <div className="form-grid">
        <label>Label prefixes<input value={form.prefixes} disabled={!canManage} onChange={(e) => setForm({ ...form, prefixes: e.target.value })} placeholder="20,21,22" /></label>
        <label>Item code digits
          <select value={form.code_digits} disabled={!canManage} onChange={(e) => setForm({ ...form, code_digits: Number(e.target.value) })}>
            {[4, 5, 6].map((n) => <option key={n} value={n}>{n}</option>)}
          </select>
        </label>
        <label>The number inside is
          <select value={form.value_kind} disabled={!canManage} onChange={(e) => setForm({ ...form, value_kind: e.target.value, value_decimals: e.target.value === 'weight' ? 3 : 2 })}>
            <option value="price">The price</option><option value="weight">The weight in kg</option>
          </select>
        </label>
        <label>Decimals in it
          <select value={form.value_decimals} disabled={!canManage} onChange={(e) => setForm({ ...form, value_decimals: Number(e.target.value) })}>
            {[0, 1, 2, 3].map((n) => <option key={n} value={n}>{n}</option>)}
          </select>
        </label>
      </div>
      <label className={s.inlineCheck}><input type="checkbox" checked={!!form.value_check} disabled={!canManage} onChange={(e) => setForm({ ...form, value_check: e.target.checked })} /> The label has an extra check digit before the price</label>
      <p className="muted small">Layout: {first} prefix · {form.code_digits} digit item code{form.value_check ? ' · check digit' : ''} · {valueDigits} digit {form.value_kind} · check digit. Your scale’s manual calls this the EAN-13 label format.</p>
      {problem && <p className="error">{problem}</p>}
      {canManage && <div className="form-actions"><button className="primary" disabled={busy}>Save scale settings</button></div>}
    </form>
  );
}

function ItemForm({ item, info, currency, onClose, onSaved }: { item: any; info: any; currency: string; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ by_weight: !!info?.by_weight, plu: info?.plu || '', price_per_kg: info?.price_per_kg ?? '', step_grams: info?.step_grams ?? 10,
    content_qty: info?.content_qty ?? '', content_unit: info?.content_unit || 'g' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const stepPrice = form.by_weight && Number(form.price_per_kg) > 0 ? Math.ceil(Number(form.price_per_kg) * Number(form.step_grams) / 1000 * 100) / 100 : null;
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (form.by_weight && !info?.by_weight && !(await confirmDialog(`${item.name} will count its stock in ${form.step_grams} g steps and its till price becomes ${amount(stepPrice, currency)} per step. Set its stock in Inventory in ${form.step_grams} g steps too. Go ahead?`))) return undefined;
    return run(async () => {
      try { await rpc('commerce', 'save_grocery_item', { p_item: item.id, p_data: { ...form, content_qty: form.content_qty === '' ? null : form.content_qty } }); toast.success('Saved'); onSaved(); } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={item.name} onClose={onClose}>
      <form onSubmit={submit}>
        <label className={s.inlineCheck}><input type="checkbox" checked={form.by_weight} onChange={(e) => setForm({ ...form, by_weight: e.target.checked })} /> Sold by weight with a scale label</label>
        <div className="form-grid">
          <label>Scale code (PLU)<input inputMode="numeric" maxLength={6} value={form.plu} onChange={(e) => setForm({ ...form, plu: e.target.value.replace(/\D/g, '') })} required={form.by_weight} /></label>
          {form.by_weight && <label>Price per kg ({currency})<input type="number" min="0.01" step="0.01" required value={form.price_per_kg} onChange={(e) => setForm({ ...form, price_per_kg: e.target.value })} /></label>}
          {form.by_weight && (
            <label>Count stock in
              <select value={form.step_grams} onChange={(e) => setForm({ ...form, step_grams: Number(e.target.value) })}>
                {[1, 5, 10, 20, 50, 100].map((n) => <option key={n} value={n}>{n} g steps</option>)}
              </select>
            </label>
          )}
          {!form.by_weight && <label>Pack size<input type="number" min="0" step="any" value={form.content_qty} onChange={(e) => setForm({ ...form, content_qty: e.target.value })} placeholder="500" /></label>}
          {!form.by_weight && (
            <label>Unit
              <select value={form.content_unit} onChange={(e) => setForm({ ...form, content_unit: e.target.value })}>
                {['g', 'kg', 'ml', 'l', 'each'].map((u) => <option key={u} value={u}>{u}</option>)}
              </select>
            </label>
          )}
        </div>
        {form.by_weight && (
          <p className="muted small">
            The register sells this in {form.step_grams} g steps at {amount(stepPrice, currency)} each, then takes off the rounding so the customer pays the label price exactly.
            One label line can be up to {(999 * Number(form.step_grams)) / 1000} kg.
          </p>
        )}
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import ShopNav from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Shop > Geo rules (1550): by the visitor's country (from their internet address), hide products, show a
// message, or send them to another site, such as your shop for their country.

export default function ShopGeo() {
  return <AppShell><GeoApp /></AppShell>;
}

type Rule = { id: string; name: string; countries: string[]; mode: 'only' | 'except'; action: 'hide_items' | 'message' | 'redirect'; item_ids: string[]; message: string | null; redirect_url: string | null; active: boolean };
type Data = { rules: Rule[]; products: { id: string; name: string }[] };
const EMPTY = { id: '', name: '', countries: '', mode: 'only' as Rule['mode'], action: 'message' as Rule['action'], item_ids: [] as string[], message: '', redirect_url: '', active: true };
const ACTION: Record<Rule['action'], string> = { hide_items: 'Hide products', message: 'Show a message', redirect: 'Send to another site' };

let names: Intl.DisplayNames | null = null;
const countryName = (code: string) => {
  try { names = names || new Intl.DisplayNames(['en'], { type: 'region' }); return names.of(code) || code; } catch { return code; }
};

function GeoApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState(EMPTY);
  const [editing, setEditing] = useState(false);
  const { busy, run } = useSubmit();
  const load = useCallback(async () => {
    try { setData(await rpc<Data>('commerce', 'geo_rules_list', {})); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('commerce', 'geo_rule_save', { p_id: form.id || null, p_data: { ...form, countries: form.countries.split(/[\s,;]+/).filter(Boolean) } });
        toast.success('Rule saved'); setForm(EMPTY); setEditing(false); load();
      } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
    });
  };
  const remove = (r: Rule) => run(async () => {
    if (!(await confirmDialog(`Delete the rule “${r.name}”?`))) return;
    try { await rpc('commerce', 'geo_rule_delete', { p_id: r.id }); load(); } catch (err: any) { toast.error('Not deleted', { detail: err.message }); }
  });
  const edit = (r: Rule) => { setForm({ id: r.id, name: r.name, countries: r.countries.join(', '), mode: r.mode, action: r.action, item_ids: r.item_ids, message: r.message || '', redirect_url: r.redirect_url || '', active: r.active }); setEditing(true); };

  const head = (
    <div className="page-head">
      <div>
        <h1>Geo rules</h1>
        <p className="muted">Change what visitors from some countries see on your web shop.</p>
      </div>
      {canEdit && !editing && <button type="button" className="primary" onClick={() => { setForm(EMPTY); setEditing(true); }}>New rule</button>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Geo rules didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={3} columns={4} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <p className="muted small" style={{ margin: 0 }}>The country comes from the visitor’s internet address, so someone on a VPN or travelling may see another country’s rules. Hidden products are hidden from the shop pages; to stop delivery to a country, use Shipping rates.</p>
      {editing && (
        <section className="card stack">
          <h2 style={{ margin: 0, fontSize: 18 }}>{form.id ? 'Change rule' : 'New rule'}</h2>
          <form onSubmit={save} className="form-grid">
            <label>Name<input required maxLength={80} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="UK visitors to the UK shop" /></label>
            <label>Countries, two-letter codes<input required value={form.countries} onChange={(e) => setForm({ ...form, countries: e.target.value.toUpperCase() })} placeholder="GB, IE" />
              <span className="muted small">{form.countries.split(/[\s,;]+/).filter((c) => /^[A-Z]{2}$/.test(c)).map(countryName).join(', ')}</span></label>
            <label>Applies to<select value={form.mode} onChange={(e) => setForm({ ...form, mode: e.target.value as Rule['mode'] })}>
              <option value="only">Visitors from these countries</option><option value="except">Everyone except these countries</option>
            </select></label>
            <label>What happens<select value={form.action} onChange={(e) => setForm({ ...form, action: e.target.value as Rule['action'] })}>
              <option value="message">Show a message at the top</option><option value="hide_items">Hide some products</option><option value="redirect">Send them to another site</option>
            </select></label>
            {form.action === 'message' && <label style={{ gridColumn: '1 / -1' }}>Message<input required maxLength={300} value={form.message} onChange={(e) => setForm({ ...form, message: e.target.value })} placeholder="We ship to the UK in 3 to 5 days. Prices include VAT." /></label>}
            {form.action === 'redirect' && <label style={{ gridColumn: '1 / -1' }}>Site address<input required value={form.redirect_url} onChange={(e) => setForm({ ...form, redirect_url: e.target.value })} placeholder="https://uk.myshop.com" />
              <span className="muted small">Sent once per visit, so they can come back and look around.</span></label>}
            {form.action === 'hide_items' && (
              <fieldset style={{ gridColumn: '1 / -1', border: '1px solid var(--border)', borderRadius: 10, padding: 12, maxHeight: 260, overflowY: 'auto' }}>
                <legend className="small">Products to hide ({form.item_ids.length})</legend>
                {data.products.map((p) => (
                  <label key={p.id} className={s.inlineCheck}><input type="checkbox" checked={form.item_ids.includes(p.id)}
                    onChange={(e) => setForm({ ...form, item_ids: e.target.checked ? [...form.item_ids, p.id] : form.item_ids.filter((x) => x !== p.id) })} /> {p.name}</label>
                ))}
              </fieldset>
            )}
            <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} /> Rule is on</label>
            <div style={{ display: 'flex', gap: 8 }}>
              <button type="submit" className="primary" disabled={busy}>Save rule</button>
              <button type="button" onClick={() => { setEditing(false); setForm(EMPTY); }}>Cancel</button>
            </div>
          </form>
        </section>
      )}
      <section className="card">
        {data.rules.length === 0 ? <EmptyState compact icon="globe" title="No geo rules" line="For example: show UK visitors a delivery message, hide products you can’t ship to the US, or send EU visitors to your EU shop." /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Rule</th><th>Who</th><th>What happens</th><th /></tr></thead>
              <tbody>{data.rules.map((r) => (
                <tr key={r.id}>
                  <td><strong>{r.name}</strong>{!r.active && <span className="badge void" style={{ marginLeft: 6 }}>Off</span>}</td>
                  <td>{r.mode === 'except' ? 'Everyone except ' : ''}{r.countries.map(countryName).join(', ')}</td>
                  <td>{ACTION[r.action]}{r.action === 'hide_items' ? ` (${r.item_ids.length})` : r.action === 'redirect' ? `: ${r.redirect_url}` : `: ${r.message}`}</td>
                  <td>{canEdit && <span style={{ display: 'flex', gap: 6 }}><button type="button" onClick={() => edit(r)}>Change</button><button type="button" onClick={() => remove(r)} disabled={busy}>Delete</button></span>}</td>
                </tr>
              ))}</tbody>
            </table>
          </div>
        )}
      </section>
    </div>
  );
}

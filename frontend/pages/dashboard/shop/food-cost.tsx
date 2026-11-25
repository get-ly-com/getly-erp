import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import shopCss from '@/styles/shop.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import { BarChart } from '@/components/ui/DataViz';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function ShopFoodCost() {
  return <AppShell><FoodCostApp /></AppShell>;
}

function FoodCostApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<any>(null);
  const [tips, setTips] = useState<any>(null);
  const [menu, setMenu] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);

  const load = useCallback(async () => {
    try {
      const [costs, tipData, floor] = await Promise.all([
        rpc('commerce', 'menu_costs'), rpc('commerce', 'tips_summary', { p_days: 30 }), rpc('commerce', 'floor_data')
      ]);
      setData(costs); setTips(tipData); setMenu(floor.menu || []);
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const cur = data?.currency || 'USD';
  const head = (
    <div className="page-head">
      <div>
        <h1>Menu and food cost</h1>
        <p className="muted">Each dish uses its recipe from <Link href="/dashboard/manufacturing/boms">Manufacturing, Bills of materials</Link>. When a dish cooked to order sells, its ingredients come out of stock on their own, once per sale.</p>
      </div>
      {canEdit && data && <button type="button" className="primary" onClick={() => setEditing({})}>Set up a dish</button>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Food cost didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonStats count={3} /><SkeletonTable rows={5} columns={6} /></div>;

  const costed = data.items.filter((i: any) => i.food_cost_pct != null && i.has_recipe);
  const avg = costed.length ? costed.reduce((sum: number, i: any) => sum + Number(i.food_cost_pct), 0) / costed.length : null;

  const high = costed.filter((i: any) => Number(i.food_cost_pct) > 35);
  const noRecipe = data.items.filter((i: any) => !i.has_recipe).length;
  const ranked = [...costed].sort((a: any, b: any) => Number(b.food_cost_pct) - Number(a.food_cost_pct)).slice(0, 12);
  const pct = (n: number) => `${n.toFixed(1)}%`;
  return (
    <div className="stack">
      <ShopNav />
      {head}
      <Attention clear="Every dish with a recipe is at or under 35% food cost." items={[
        high.length > 0 && { label: `${high.length} ${high.length === 1 ? 'dish costs' : 'dishes cost'} over 35% of its price: ${high.slice(0, 3).map((i: any) => i.name).join(', ')}${high.length > 3 ? '…' : ''}`, tone: 'danger', cta: canEdit ? 'Reprice' : undefined, onClick: canEdit ? () => setEditing(high[0]) : undefined },
        noRecipe > 0 && { label: `${noRecipe} ${noRecipe === 1 ? 'dish has' : 'dishes have'} no recipe, so the cost is unknown`, href: '/dashboard/manufacturing', cta: 'Add recipes', tone: 'warn' }
      ]} />
      {ranked.length > 0 && (
        <section className="card" aria-label="Food cost by dish">
          <h2 className={shopCss.title}>Food cost by dish <span className="muted small">Highest first, 35% is the usual ceiling</span></h2>
          <BarChart label="Food cost as a percent of price, by dish" fmt={pct} axisFmt={(n) => `${Math.round(n)}%`}
            rows={ranked.map((i: any) => ({ key: i.id, label: i.name, value: Number(i.food_cost_pct) }))}
            summary={<>Average <b>{avg == null ? '—' : pct(avg)}</b> across {costed.length} {costed.length === 1 ? 'dish' : 'dishes'}</>} />
        </section>
      )}
      <div className="stats">
        <div className="card"><div className="stat-label">Average food cost</div><div className="stat-value">{avg == null ? '—' : `${avg.toFixed(1)}%`}</div><span className="muted">Of the menu price, dishes with a recipe</span></div>
        <div className="card"><div className="stat-label">Tips, last 30 days</div><div className="stat-value">{amount(Number(tips?.cash || 0) + Number(tips?.card || 0), cur)}</div><span className="muted">{amount(tips?.cash, cur)} cash · {amount(tips?.card, cur)} card · not sales</span></div>
        <div className="card"><div className="stat-label">Dishes set up</div><div className="stat-value">{data.items.length}</div><span className="muted">{data.items.filter((i: any) => i.has_recipe).length} with a recipe</span></div>
      </div>

      <section className="card">
        <h3 style={{ marginTop: 0 }}>Dishes</h3>
        {data.items.length === 0
          ? <EmptyState compact title="No dishes set up yet" line="Set up a dish to pick its kitchen station and whether it is cooked to order. Add its recipe in Manufacturing as a bill of materials." action={canEdit ? { label: 'Set up a dish', onClick: () => setEditing({}) } : undefined} />
          : (
            <div className={`table-wrap ${shopCss.hide2} ${shopCss.hide3} ${shopCss.hide5}`}>
              <table>
                <thead><tr><th>Dish</th><th>Station</th><th>Cooked to order</th><th className="num">Price</th><th className="num">Food cost</th><th className="num">Food cost %</th><th className="num">Sold, 30 days</th></tr></thead>
                <tbody>
                  {data.items.map((i: any) => (
                    <tr key={i.id} onClick={() => canEdit && setEditing(i)} style={{ cursor: canEdit ? 'pointer' : undefined }}>
                      <td>{i.name}{!i.has_recipe && <div className="muted small">No recipe yet</div>}</td>
                      <td>{i.station}</td>
                      <td>{i.made_to_order ? 'Yes' : 'No'}</td>
                      <td className="num">{amount(i.price, cur)}</td>
                      <td className="num">{i.food_cost == null ? '—' : amount(i.food_cost, cur)}</td>
                      <td className="num">{i.food_cost_pct == null || !i.has_recipe ? '—' : <span className={`badge ${Number(i.food_cost_pct) > 35 ? 'overdue' : 'paid'}`}>{Number(i.food_cost_pct).toFixed(1)}%</span>}</td>
                      <td className="num">{i.sold_30d}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
      </section>

      <section className="card">
        <h3 style={{ marginTop: 0 }}>Ingredients used by sales</h3>
        {data.usage.length === 0
          ? <EmptyState compact title="No ingredients used yet" line="Each sale of a dish cooked to order shows here with what came out of stock." />
          : (
            <div className={`table-wrap ${shopCss.hide2} ${shopCss.hide4} ${shopCss.hide6}`}>
              <table>
                <thead><tr><th>When</th><th>Sale</th><th>Dish</th><th>Ingredient</th><th className="num">Used</th><th className="num">Taken from stock</th><th className="num">Cost</th></tr></thead>
                <tbody>
                  {data.usage.map((u: any, n: number) => (
                    <tr key={n}>
                      <td>{new Date(u.created_at).toLocaleString()}</td>
                      <td>{u.order_number ? `#${u.order_number}` : '—'}</td>
                      <td>{u.portions} × {u.dish}</td>
                      <td>{u.ingredient}</td>
                      <td className="num">{Number(u.used_exact)} {u.unit || ''}</td>
                      <td className="num">{u.taken}{u.short > 0 && <div className="error small">{u.short} short, taken when restocked</div>}</td>
                      <td className="num">{amount(u.cost, cur)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        <p className="muted small">Stock is counted in whole units, so parts of a unit add up and come out once they reach a whole one.</p>
      </section>

      <section className="card">
        <h3 style={{ marginTop: 0 }}>Tips, last 30 days</h3>
        {!tips?.tips?.length ? <EmptyState compact title="No tips yet" line="Tips added when a bill is paid show here, apart from sales." /> : (
          <div className={`table-wrap ${shopCss.hide3} ${shopCss.hide4}`}>
            <table>
              <thead><tr><th>When</th><th>Bill</th><th>Sale</th><th>Paid by</th><th className="num">Tip</th></tr></thead>
              <tbody>
                {tips.tips.map((t: any) => (
                  <tr key={t.id}><td>{new Date(t.created_at).toLocaleString()}</td><td>{t.label || '—'}</td><td>{t.order_number ? `#${t.order_number}` : '—'}</td><td>{t.method === 'cash' ? 'Cash' : 'Card'}</td><td className="num">{amount(t.amount, cur)}</td></tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      {editing && <DishSetup dish={editing} menu={menu} onClose={() => setEditing(null)} onDone={() => { setEditing(null); load(); }} />}
    </div>
  );
}

function DishSetup({ dish, menu, onClose, onDone }: { dish: any; menu: any[]; onClose: () => void; onDone: () => void }) {
  const [item, setItem] = useState(dish.id || '');
  const [station, setStation] = useState(dish.station || 'Kitchen');
  const [cooked, setCooked] = useState(dish.id ? !!dish.made_to_order : true);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        await rpc('commerce', 'save_menu_setting', { p_item: item, p_station: station, p_made_to_order: cooked });
        toast.success('Dish saved');
        onDone();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={dish.id ? dish.name : 'Set up a dish'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          {!dish.id && (
            <label>Dish<select value={item} onChange={(e) => setItem(e.target.value)} required>
              <option value="">Choose an item with a price</option>
              {menu.map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}
            </select></label>
          )}
          <label>Kitchen station<input value={station} onChange={(e) => setStation(e.target.value)} maxLength={30} placeholder="Kitchen, Grill, Bar" /></label>
          <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}><input type="checkbox" checked={cooked} onChange={(e) => setCooked(e.target.checked)} style={{ width: 16 }} />Cooked to order: take the recipe&apos;s ingredients from stock when it sells</label>
        </div>
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy || !item}>{busy ? 'Saving…' : 'Save'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

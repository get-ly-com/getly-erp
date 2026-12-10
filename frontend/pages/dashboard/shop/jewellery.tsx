import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import shopCss from '@/styles/shop.module.css';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { toast } from '@/components/Toast';
import { LoadState, MethodSelect, Tabs, grams, when } from '@/components/SectorKit';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';
import { SortTh, useSort } from '@/components/AccountingKit';
import { formatDate } from '@/lib/api';

// Rows whose listed fields contain the search text (case-insensitive)
const matching = (list: any[], q: string, keys: string[]) => {
  const text = q.trim().toLowerCase();
  return text ? list.filter((row) => keys.some((k) => String(row[k] ?? '').toLowerCase().includes(text))) : list;
};
const pieceValue = (i: any, key: string) => (key === 'price' ? Number(i.status === 'sold' ? i.sold_price : i.price?.total ?? NaN) : key === 'tag' || key === 'name' ? i[key] : Number(i[key]));

export default function ShopJewellery() {
  return <AppShell><JewelleryApp /></AppShell>;
}

type View = 'sell' | 'stock' | 'rates' | 'oldgold' | 'karigar';
const METALS = ['gold', 'silver', 'platinum'];

function JewelleryApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState<View>('sell');
  const load = useCallback(async () => {
    try { setData(await rpc('commerce', 'jw_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  const noRates = data && data.rates.length === 0;
  return (
    <div className="stack">
      <ShopNav />
      <div className="page-head">
        <div>
          <h1>Jewellery and gold</h1>
          <p className="muted">Enter today&rsquo;s gold and silver rates each morning. Every piece is priced as weight × today&rsquo;s rate + making + stones. Sales, buy-backs and karigar labour post to your books.</p>
        </div>
        <Link href="/dashboard/shop/jewellery-more" className="button">Hallmarking, schemes and orders</Link>
      </div>
      <LoadState error={error} data={data} reload={load} what="Jewellery">
        {data && <>
          {noRates && <div className="card"><EmptyState compact icon="money" title="No rates for today yet" line="Sales and buy-backs need today's rates. Open the Rates tab to enter them." action={{ label: 'Enter rates', onClick: () => setView('rates') }} /></div>}
          <Attention clear="Today’s rates are in and every karigar job is on time." items={[
            noRates && { label: 'No rates entered for today, so nothing can be priced', onClick: () => setView('rates'), cta: 'Enter rates', tone: 'danger' },
            (() => { const n = data.jobs.filter((j: any) => j.status === 'issued' && j.due_date && new Date(j.due_date).getTime() < Date.now()).length; return n > 0 && { label: `${n} karigar ${n === 1 ? 'job is' : 'jobs are'} past the due date`, onClick: () => setView('karigar'), cta: 'Show', tone: 'warn' as const }; })(),
            (() => { const n = data.jobs.filter((j: any) => j.status === 'received' && Number(j.wastage_grams) > Number(j.issued_grams) * Number(j.allowed_wastage_pct) / 100).length; return n > 0 && { label: `${n} returned ${n === 1 ? 'job' : 'jobs'} lost more metal than allowed`, onClick: () => setView('karigar'), cta: 'Check', tone: 'danger' as const }; })()
          ]} />
          <div className="stats">
            {data.rates.slice(0, 4).map((r: any) => (
              <div className="card" key={r.id}><span className="muted small">{r.karat} {r.metal}, per gram</span><strong>{amount(r.sell_rate, data.currency)}</strong><span className="muted small">We buy at {amount(r.buy_rate, data.currency)}</span></div>
            ))}
          </div>
          <Tabs panelId="jewellery-panel" label="Jewellery" value={view} onChange={setView} tabs={[['sell', 'Sell'], ['stock', 'Stock'], ['rates', 'Rates'], ['oldgold', 'Old gold'], ['karigar', 'Karigar']]} />
          <div role="tabpanel" id="jewellery-panel" aria-labelledby={`jewellery-panel-tab-${view}`}>
            {view === 'sell' && <Sell data={data} onDone={load} />}
            {view === 'stock' && <Stock data={data} onDone={load} />}
            {view === 'rates' && <Rates data={data} onDone={load} />}
            {view === 'oldgold' && <OldGold data={data} onDone={load} />}
            {view === 'karigar' && <Karigar data={data} onDone={load} />}
          </div>
        </>}
      </LoadState>
    </div>
  );
}

function Sell({ data, onDone }: { data: any; onDone: () => void }) {
  const cur = data.currency;
  const [tag, setTag] = useState('');
  const [cart, setCart] = useState<string[]>([]);
  const [cust, setCust] = useState({ name: '', phone: '' });
  const [method, setMethod] = useState('cash');
  const [old, setOld] = useState({ on: false, karat: '22K', gross_weight: '', purity_pct: '91.6' });
  const [quote, setQuote] = useState<any>(null);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const inStock = data.items.filter((i: any) => i.status === 'in_stock');
  const pieces = cart.map((id) => inStock.find((i: any) => i.id === id)).filter(Boolean);
  const total = pieces.reduce((n: number, i: any) => n + Number(i.price?.total || 0), 0);
  const missing = pieces.filter((i: any) => !i.price);

  useEffect(() => {
    if (!old.on || !Number(old.gross_weight) || !Number(old.purity_pct)) { setQuote(null); return; }
    const id = setTimeout(() => {
      rpc('commerce', 'jw_buyback_quote', { p_metal: 'gold', p_gross: Number(old.gross_weight), p_purity_pct: Number(old.purity_pct) })
        .then(setQuote).catch((err: any) => setQuote({ error: err.message }));
    }, 300);
    return () => clearTimeout(id);
  }, [old]);

  const add = (e: FormEvent) => {
    e.preventDefault();
    const hit = inStock.find((i: any) => i.tag.toUpperCase() === tag.trim().toUpperCase());
    if (!hit) { setProblem(`No piece in stock with tag ${tag}`); return; }
    if (!cart.includes(hit.id)) setCart([...cart, hit.id]);
    setTag(''); setProblem('');
  };
  const oldValue = quote && !quote.error ? Number(quote.value) : 0;
  const sell = async () => {
    const pay = total - oldValue;
    if (!(await confirmDialog(`Sell ${pieces.length} piece${pieces.length === 1 ? '' : 's'} for ${amount(total, cur)}${oldValue ? `, less old gold ${amount(oldValue, cur)}, collect ${amount(pay, cur)}` : ''} by ${method}?`))) return;
    run(async () => {
      try {
        const r = await rpc('commerce', 'jw_sell', {
          p_items: cart, p_customer_name: cust.name || null, p_phone: cust.phone || null, p_method: method,
          p_old_gold: old.on && oldValue ? { metal: 'gold', karat: old.karat, gross_weight: Number(old.gross_weight), purity_pct: Number(old.purity_pct) } : null, p_confirm: true
        });
        toast.success('Sale recorded', { detail: `${r.invoice_number}, collect ${amount(r.to_collect, cur)}` });
        setCart([]); setOld({ ...old, on: false, gross_weight: '' }); setCust({ name: '', phone: '' }); onDone();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <section className="card stack">
      <form onSubmit={add} className="form-grid">
        <label>Scan or type the tag<input value={tag} onChange={(e) => setTag(e.target.value)} placeholder="J7K2QX" autoFocus /></label>
        <div className="form-actions"><button type="submit">Add piece</button></div>
      </form>
      {pieces.length === 0 ? <EmptyState compact icon="inbox" title="No pieces added" line="Scan a tag, or pick from the Stock tab." /> : (
        <div className={`table-wrap ${shopCss.hide3} ${shopCss.hide4} ${shopCss.hide5}`}><table>
          <thead><tr><th>Piece</th><th className="num">Net weight</th><th className="num">Metal</th><th className="num">Making</th><th className="num">Stones</th><th className="num">Price</th><th /></tr></thead>
          <tbody>{pieces.map((i: any) => (
            <tr key={i.id}><td>{i.name}<div className="muted small">{i.tag} · {i.karat} {i.metal}</div></td><td className="num">{grams(i.net_weight)}</td>
              {i.price ? <><td className="num">{amount(i.price.metal_value, cur)}</td><td className="num">{amount(i.price.making, cur)}</td><td className="num">{amount(i.price.stones, cur)}</td><td className="num"><strong>{amount(i.price.total, cur)}</strong></td></>
                : <td colSpan={4} className="error">No rate today for {i.karat} {i.metal}</td>}
              <td><button type="button" className="small" onClick={() => setCart(cart.filter((c) => c !== i.id))}>Remove</button></td></tr>
          ))}</tbody>
        </table></div>
      )}
      <div className="form-grid">
        <label>Customer name<input value={cust.name} onChange={(e) => setCust({ ...cust, name: e.target.value })} placeholder="Walk-in customer" /></label>
        <label>Phone<input value={cust.phone} onChange={(e) => setCust({ ...cust, phone: e.target.value })} /></label>
        <MethodSelect value={method} onChange={setMethod} />
      </div>
      <label className="check"><input type="checkbox" checked={old.on} onChange={(e) => setOld({ ...old, on: e.target.checked })} /> Customer is exchanging old gold</label>
      {old.on && (
        <div className="form-grid">
          <label>Karat they say<input value={old.karat} onChange={(e) => setOld({ ...old, karat: e.target.value })} /></label>
          <label>Weight (g)<input type="number" inputMode="decimal" step="0.001" min="0" value={old.gross_weight} onChange={(e) => setOld({ ...old, gross_weight: e.target.value })} /></label>
          <label>Tested purity (%)<input type="number" inputMode="decimal" step="0.01" min="0" max="100" value={old.purity_pct} onChange={(e) => setOld({ ...old, purity_pct: e.target.value })} /></label>
          <p className="muted small" style={{ gridColumn: '1 / -1' }}>{quote?.error ? <span className="error">{quote.error}</span> : quote ? `${grams(quote.fine_weight)} fine at ${amount(quote.pure_rate, cur)}/g, less ${quote.deduction_pct}% = ${amount(quote.value, cur)}` : 'Enter the weight and tested purity.'}</p>
        </div>
      )}
      <p><strong>Total {amount(total, cur)}</strong>{oldValue > 0 && <> · old gold −{amount(oldValue, cur)} · <strong>collect {amount(total - oldValue, cur)}</strong></>}</p>
      {problem && <p className="error" role="alert">{problem}</p>}
      <div className="form-actions"><button type="button" className="primary" disabled={busy || pieces.length === 0 || missing.length > 0} onClick={sell}>Complete sale</button></div>
    </section>
  );
}

function Stock({ data, onDone }: { data: any; onDone: () => void }) {
  const [adding, setAdding] = useState(false);
  const [adjust, setAdjust] = useState(false);
  const [show, setShow] = useState<'in_stock' | 'sold'>('in_stock');
  const [find, setFind] = useState('');
  const list = data.items.filter((i: any) => i.status === show);
  const found = matching(list, find, ['tag', 'name', 'karat', 'metal']);
  const { sorted, sort, toggle } = useSort<any>(found, pieceValue);
  return (
    <div className="stack">
      <section className="card">
        <div className="page-head"><h2>Metal stock</h2>{data.can_manage && <button type="button" onClick={() => setAdjust(true)}>Add or correct loose metal</button>}</div>
        {data.metal.length === 0 ? <EmptyState compact icon="inbox" title="No metal recorded" line="Add opening stock of loose gold, or record a buy-back." /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Metal</th><th className="num">Loose</th><th className="num">In finished pieces</th><th className="num">With karigars</th></tr></thead>
            <tbody>{data.metal.map((m: any) => <tr key={m.metal + m.karat}><td>{m.karat} {m.metal}</td><td className="num">{grams(m.loose)}</td><td className="num">{grams(m.in_pieces)}</td><td className="num">{grams(m.with_karigar)}</td></tr>)}</tbody>
          </table></div>
        )}
      </section>
      <section className="card">
        <div className="page-head"><h2>Pieces</h2><button type="button" className="primary" onClick={() => setAdding(true)}>Add a piece</button></div>
        <Tabs panelId="jewellery-pieces-panel" label="Pieces" value={show} onChange={setShow} tabs={[['in_stock', 'In stock'], ['sold', 'Sold']]} />
        <div role="tabpanel" id="jewellery-pieces-panel" aria-labelledby={`jewellery-pieces-panel-tab-${show}`}>
        {list.length === 0 ? <EmptyState compact icon="inbox" title={show === 'sold' ? 'No pieces sold yet' : 'No pieces in stock yet'} line="Pieces you add or receive from karigars show up here." /> : <>
          <label>Find a piece<input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="Tag, name, karat or metal" /></label>
          {sorted.length === 0 ? <EmptyState compact icon="search" title="No piece matches" line={`Nothing matches "${find}".`} action={{ label: 'Clear search', onClick: () => setFind('') }} /> : (
          <div className={`table-wrap ${shopCss.hide3} ${shopCss.hide5} ${shopCss.hide6}`}><table>
            <thead><tr><SortTh sortKey="tag" sort={sort} onSort={toggle}>Tag</SortTh><SortTh sortKey="name" sort={sort} onSort={toggle}>Piece</SortTh><SortTh sortKey="gross_weight" sort={sort} onSort={toggle} numeric>Gross</SortTh><SortTh sortKey="net_weight" sort={sort} onSort={toggle} numeric>Net</SortTh><th>Making</th><SortTh sortKey="stone_value" sort={sort} onSort={toggle} numeric>Stones</SortTh><SortTh sortKey="price" sort={sort} onSort={toggle} numeric>{show === 'sold' ? 'Sold for' : 'Price today'}</SortTh></tr></thead>
            <tbody>{sorted.map((i: any) => (
              <tr key={i.id}><td>{i.tag}</td><td>{i.name}<div className="muted small">{i.karat} {i.metal}</div></td><td className="num">{grams(i.gross_weight)}</td><td className="num">{grams(i.net_weight)}</td>
                <td>{i.making_kind === 'per_gram' ? `${amount(i.making_value, data.currency)}/g` : i.making_kind === 'percent' ? `${i.making_value}% of metal` : amount(i.making_value, data.currency)}</td>
                <td className="num">{amount(i.stone_value, data.currency)}</td>
                <td className="num">{show === 'sold' ? amount(i.sold_price, data.currency) : i.price ? amount(i.price.total, data.currency) : <span className="muted">No rate</span>}</td></tr>
            ))}</tbody>
          </table></div>
          )}
        </>}
        </div>
      </section>
      {adding && <PieceForm currency={data.currency} onClose={() => setAdding(false)} onSaved={() => { setAdding(false); onDone(); }} />}
      {adjust && <MetalAdjust onClose={() => setAdjust(false)} onSaved={() => { setAdjust(false); onDone(); }} />}
    </div>
  );
}

function PieceForm({ currency, onClose, onSaved }: { currency: string; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState<any>({ name: '', tag: '', metal: 'gold', karat: '22K', gross_weight: '', net_weight: '', making_kind: 'per_gram', making_value: '', stone_value: '', cost_value: '' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('commerce', 'jw_item_save', { p_id: null, p_data: f }); toast.success('Piece added'); onSaved(); } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title="Add a piece" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required value={f.name} onChange={set('name')} placeholder="Bridal necklace" /></label>
          <label>Tag (blank to make one)<input value={f.tag} onChange={set('tag')} /></label>
          <label>Metal<select value={f.metal} onChange={set('metal')}>{METALS.map((m) => <option key={m} value={m}>{m}</option>)}</select></label>
          <label>Karat or fineness<input required value={f.karat} onChange={set('karat')} /></label>
          <label>Gross weight (g)<input required type="number" inputMode="decimal" step="0.001" min="0.001" value={f.gross_weight} onChange={set('gross_weight')} /></label>
          <label>Net metal weight (g)<input type="number" inputMode="decimal" step="0.001" min="0.001" value={f.net_weight} onChange={set('net_weight')} placeholder="Same as gross" /></label>
          <label>Making charge<select value={f.making_kind} onChange={set('making_kind')}><option value="per_gram">Per gram</option><option value="fixed">Fixed amount</option><option value="percent">Percent of metal value</option></select></label>
          <label>Making ({f.making_kind === 'percent' ? '%' : currency})<input type="number" inputMode="decimal" step="0.01" min="0" value={f.making_value} onChange={set('making_value')} /></label>
          <label>Stone value ({currency})<input type="number" inputMode="decimal" step="0.01" min="0" value={f.stone_value} onChange={set('stone_value')} /></label>
          <label>Cost to you ({currency})<input type="number" inputMode="decimal" step="0.01" min="0" value={f.cost_value} onChange={set('cost_value')} /></label>
        </div>
        <p className="muted small">The cost moves to cost of sales when the piece sells. Record the purchase itself as a bill in Accounting.</p>
        {problem && <p className="error" role="alert">{problem}</p>}
        <div className="form-actions"><button className="primary" disabled={busy}>Add piece</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function MetalAdjust({ onClose, onSaved }: { onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ metal: 'gold', karat: '24K', grams: '', kind: 'opening', note: '' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('commerce', 'jw_metal_adjust', { p_metal: f.metal, p_karat: f.karat, p_grams: Number(f.grams), p_kind: f.kind, p_note: f.note }); toast.success('Metal stock updated'); onSaved(); } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title="Loose metal" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Type<select value={f.kind} onChange={(e) => setF({ ...f, kind: e.target.value })}><option value="opening">Opening stock</option><option value="purchase">Bought bars or grain</option><option value="adjust">Correction (use minus to take out)</option></select></label>
          <label>Metal<select value={f.metal} onChange={(e) => setF({ ...f, metal: e.target.value })}>{METALS.map((m) => <option key={m} value={m}>{m}</option>)}</select></label>
          <label>Karat<input required value={f.karat} onChange={(e) => setF({ ...f, karat: e.target.value })} /></label>
          <label>Grams<input required type="number" inputMode="decimal" step="0.001" value={f.grams} onChange={(e) => setF({ ...f, grams: e.target.value })} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Note<input value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} /></label>
        </div>
        <p className="muted small">This changes grams only. Book the money side (a supplier bill for bars) in Accounting.</p>
        {problem && <p className="error" role="alert">{problem}</p>}
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function Rates({ data, onDone }: { data: any; onDone: () => void }) {
  const start = (data.rates.length ? data.rates : data.last_rates.length ? data.last_rates : [
    { metal: 'gold', karat: '24K', purity: 0.999 }, { metal: 'gold', karat: '22K', purity: 0.916 }, { metal: 'gold', karat: '18K', purity: 0.75 }, { metal: 'silver', karat: '999', purity: 0.999 }
  ]).map((r: any) => ({ metal: r.metal, karat: r.karat, purity: String(Math.round(Number(r.purity) * 1000) / 10), sell_rate: r.sell_rate ? String(r.sell_rate) : '', buy_rate: r.buy_rate ? String(r.buy_rate) : '' }));
  const [rows, setRows] = useState<any[]>(start);
  const [settings, setSettings] = useState({ d: String(data.settings.buyback_deduction_pct), w: String(data.settings.karigar_wastage_pct) });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const setRow = (i: number, k: string, v: string) => setRows(rows.map((r, j) => (j === i ? { ...r, [k]: v } : r)));
  if (!data.can_manage) return <section className="card"><EmptyState compact icon="lock" title="Only an owner or admin sets the rates" line="Today's rates are shown at the top of the page." /></section>;
  const save = () => run(async () => {
    try {
      const n = await rpc('commerce', 'jw_rates_save', { p_rates: rows.filter((r) => r.sell_rate && r.buy_rate).map((r) => ({ ...r, purity: Number(r.purity), sell_rate: Number(r.sell_rate), buy_rate: Number(r.buy_rate) })) });
      await rpc('commerce', 'jw_settings_save', { p_buyback_deduction_pct: Number(settings.d || 0), p_karigar_wastage_pct: Number(settings.w || 0) });
      toast.success(`${n} rate${n === 1 ? '' : 's'} saved for today`); setProblem(''); onDone();
    } catch (err: any) { setProblem(err.message); }
  });
  return (
    <section className="card stack">
      <p className="muted">Rates are per gram, in {data.currency}, for {data.today}. {data.rates.length === 0 && data.last_rates.length > 0 ? 'Filled in from the last day you entered; check and save.' : ''}</p>
      <div className="table-wrap"><table>
        <thead><tr><th>Metal</th><th>Karat</th><th>Purity %</th><th>We sell at</th><th>We buy at</th></tr></thead>
        <tbody>{rows.map((r, i) => (
          <tr key={i}>
            <td><select value={r.metal} onChange={(e) => setRow(i, 'metal', e.target.value)}>{METALS.map((m) => <option key={m} value={m}>{m}</option>)}</select></td>
            <td><input value={r.karat} onChange={(e) => setRow(i, 'karat', e.target.value)} size={6} /></td>
            <td><input type="number" inputMode="decimal" step="0.1" value={r.purity} onChange={(e) => setRow(i, 'purity', e.target.value)} /></td>
            <td><input type="number" inputMode="decimal" step="0.01" min="0" value={r.sell_rate} onChange={(e) => setRow(i, 'sell_rate', e.target.value)} /></td>
            <td><input type="number" inputMode="decimal" step="0.01" min="0" value={r.buy_rate} onChange={(e) => setRow(i, 'buy_rate', e.target.value)} /></td>
          </tr>
        ))}</tbody>
      </table></div>
      <div><button type="button" className="small" onClick={() => setRows([...rows, { metal: 'gold', karat: '', purity: '', sell_rate: '', buy_rate: '' }])}>Add a karat</button></div>
      <div className="form-grid">
        <label>Buy-back deduction (%)<input type="number" inputMode="decimal" step="0.01" min="0" max="100" value={settings.d} onChange={(e) => setSettings({ ...settings, d: e.target.value })} /></label>
        <label>Allowed karigar wastage (%)<input type="number" inputMode="decimal" step="0.01" min="0" max="100" value={settings.w} onChange={(e) => setSettings({ ...settings, w: e.target.value })} /></label>
      </div>
      <p className="muted small">These are your shop&rsquo;s own rules. ErpJoy doesn&rsquo;t set rates, hallmarking or tax rules for precious metals.</p>
      {problem && <p className="error" role="alert">{problem}</p>}
      <div className="form-actions"><button type="button" className="primary" disabled={busy} onClick={save}>Save today&rsquo;s rates</button></div>
    </section>
  );
}

function OldGold({ data, onDone }: { data: any; onDone: () => void }) {
  const cur = data.currency;
  const [f, setF] = useState({ name: '', phone: '', metal: 'gold', karat: '22K', gross: '', purity: '91.6', method: 'cash' });
  const [quote, setQuote] = useState<any>(null);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => {
    if (!Number(f.gross) || !Number(f.purity)) { setQuote(null); return; }
    const id = setTimeout(() => rpc('commerce', 'jw_buyback_quote', { p_metal: f.metal, p_gross: Number(f.gross), p_purity_pct: Number(f.purity) }).then(setQuote).catch((e: any) => setQuote({ error: e.message })), 300);
    return () => clearTimeout(id);
  }, [f.gross, f.purity, f.metal]);
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (!quote || quote.error) return;
    if (!(await confirmDialog(`Pay ${f.name} ${amount(quote.value, cur)} by ${f.method} for ${f.gross} g of ${f.metal} at ${f.purity}%?`))) return;
    run(async () => {
      try {
        const r = await rpc('commerce', 'jw_buyback', { p_customer_name: f.name, p_phone: f.phone || null, p_metal: f.metal, p_karat: f.karat, p_gross: Number(f.gross), p_purity_pct: Number(f.purity), p_method: f.method, p_confirm: true });
        toast.success(`Buy-back #${r.number} recorded`, { detail: amount(r.value, cur) }); setF({ ...f, name: '', phone: '', gross: '' }); onDone();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <div className="stack">
      <section className="card">
        <h2>Buy old gold</h2>
        <form onSubmit={submit}>
          <div className="form-grid">
            <label>Seller&rsquo;s name<input required value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} /></label>
            <label>Phone<input value={f.phone} onChange={(e) => setF({ ...f, phone: e.target.value })} /></label>
            <label>Metal<select value={f.metal} onChange={(e) => setF({ ...f, metal: e.target.value })}>{METALS.map((m) => <option key={m} value={m}>{m}</option>)}</select></label>
            <label>Karat<input required value={f.karat} onChange={(e) => setF({ ...f, karat: e.target.value })} /></label>
            <label>Weight (g)<input required type="number" inputMode="decimal" step="0.001" min="0.001" value={f.gross} onChange={(e) => setF({ ...f, gross: e.target.value })} /></label>
            <label>Tested purity (%)<input required type="number" inputMode="decimal" step="0.01" min="0.01" max="100" value={f.purity} onChange={(e) => setF({ ...f, purity: e.target.value })} /></label>
            <MethodSelect label="Paid out by" value={f.method} onChange={(v) => setF({ ...f, method: v })} />
          </div>
          <p>{quote?.error ? <span className="error">{quote.error}</span> : quote ? <>{grams(quote.fine_weight)} fine × {amount(quote.pure_rate, cur)}/g (from {quote.based_on}), less {quote.deduction_pct}% = <strong>{amount(quote.value, cur)}</strong></> : <span className="muted">Value shows once you enter the weight and purity.</span>}</p>
          {problem && <p className="error" role="alert">{problem}</p>}
          <div className="form-actions"><button className="primary" disabled={busy || !quote || !!quote.error}>Buy and pay out</button></div>
        </form>
      </section>
      <section className="card">
        <h2>Recent buy-backs</h2>
        {data.buybacks.length === 0 ? <EmptyState compact icon="inbox" title="No buy-backs yet" /> : (
          <div className={`table-wrap ${shopCss.hide3} ${shopCss.hide6} ${shopCss.hide8}`}><table>
            <thead><tr><th>#</th><th>When</th><th>From</th><th>Metal</th><th className="num">Weight</th><th className="num">Purity</th><th className="num">Paid</th><th>Type</th></tr></thead>
            <tbody>{data.buybacks.map((b: any) => <tr key={b.id}><td>{b.number}</td><td>{when(b.created_at)}</td><td>{b.customer}</td><td>{b.karat} {b.metal}</td><td className="num">{grams(b.gross_weight)}</td><td className="num">{b.purity_pct}%</td><td className="num">{amount(b.value, cur)}</td><td>{b.mode === 'exchange' ? 'Exchange' : 'Cash'}</td></tr>)}</tbody>
          </table></div>
        )}
      </section>
    </div>
  );
}

function Karigar({ data, onDone }: { data: any; onDone: () => void }) {
  const [issuing, setIssuing] = useState(false);
  const [receiving, setReceiving] = useState<any>(null);
  return (
    <section className="card">
      <div className="page-head"><h2>Karigar job work</h2><button type="button" className="primary" onClick={() => setIssuing(true)} disabled={data.karigars.length === 0}>Issue metal</button></div>
      {data.karigars.length === 0 && <p className="muted">Add your karigars as suppliers in Accounting first, so their labour bills land in payables.</p>}
      {data.jobs.length === 0 ? <EmptyState compact icon="inbox" title="No jobs yet" line="Issue loose metal to a karigar, then receive the finished pieces back." /> : (
        <div className={`table-wrap ${shopCss.hide3} ${shopCss.hide4} ${shopCss.hide7}`}><table>
          <thead><tr><th>Job</th><th>Karigar</th><th>Work</th><th className="num">Issued</th><th className="num">Pieces</th><th className="num">Returned</th><th className="num">Wastage</th><th /></tr></thead>
          <tbody>{data.jobs.map((j: any) => (
            <tr key={j.id}><td>K-{j.number}<div className="muted small">{j.karat} {j.metal}</div></td><td>{j.karigar}</td><td>{j.work || ''}{j.due_date ? <div className="muted small">Due {formatDate(j.due_date)}</div> : null}</td>
              <td className="num">{grams(j.issued_grams)}</td><td className="num">{j.status === 'received' ? grams(j.pieces_grams) : ''}</td><td className="num">{j.status === 'received' ? grams(j.returned_grams) : ''}</td>
              <td className="num">{j.status === 'received' ? <span className={Number(j.wastage_grams) > Number(j.issued_grams) * Number(j.allowed_wastage_pct) / 100 ? 'error' : ''}>{grams(j.wastage_grams)}</span> : <span className="muted small">allowed {j.allowed_wastage_pct}%</span>}</td>
              <td>{j.status === 'issued' ? <button type="button" className="small" onClick={() => setReceiving(j)}>Receive</button> : <span className="badge paid">Received</span>}</td></tr>
          ))}</tbody>
        </table></div>
      )}
      {issuing && <IssueForm data={data} onClose={() => setIssuing(false)} onSaved={() => { setIssuing(false); onDone(); }} />}
      {receiving && <ReceiveForm job={receiving} currency={data.currency} onClose={() => setReceiving(null)} onSaved={() => { setReceiving(null); onDone(); }} />}
    </section>
  );
}

function IssueForm({ data, onClose, onSaved }: { data: any; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ vendor: data.karigars[0]?.id || '', metal: 'gold', karat: '22K', grams: '', work: '', due: '' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const held = useMemo(() => data.metal.find((m: any) => m.metal === f.metal && m.karat === f.karat.toUpperCase())?.loose || 0, [data, f.metal, f.karat]);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { const j = await rpc('commerce', 'jw_karigar_issue', { p_vendor: f.vendor, p_metal: f.metal, p_karat: f.karat, p_grams: Number(f.grams), p_work: f.work, p_due: f.due || null }); toast.success(`Job K-${j.number} issued`); onSaved(); } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title="Issue metal to a karigar" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Karigar<select value={f.vendor} onChange={(e) => setF({ ...f, vendor: e.target.value })}>{data.karigars.map((k: any) => <option key={k.id} value={k.id}>{k.name}</option>)}</select></label>
          <label>Metal<select value={f.metal} onChange={(e) => setF({ ...f, metal: e.target.value })}>{METALS.map((m) => <option key={m} value={m}>{m}</option>)}</select></label>
          <label>Karat<input required value={f.karat} onChange={(e) => setF({ ...f, karat: e.target.value })} /></label>
          <label>Grams (you hold {grams(held)})<input required type="number" inputMode="decimal" step="0.001" min="0.001" value={f.grams} onChange={(e) => setF({ ...f, grams: e.target.value })} /></label>
          <label>Work<input value={f.work} onChange={(e) => setF({ ...f, work: e.target.value })} placeholder="6 bangles" /></label>
          <label>Due back<input type="date" value={f.due} onChange={(e) => setF({ ...f, due: e.target.value })} /></label>
        </div>
        {problem && <p className="error" role="alert">{problem}</p>}
        <div className="form-actions"><button className="primary" disabled={busy}>Issue</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function ReceiveForm({ job, currency, onClose, onSaved }: { job: any; currency: string; onClose: () => void; onSaved: () => void }) {
  const [pieces, setPieces] = useState<any[]>([{ name: '', gross_weight: '', net_weight: '', making_kind: 'per_gram', making_value: '', stone_value: '' }]);
  const [ret, setRet] = useState('');
  const [labour, setLabour] = useState('');
  const [accept, setAccept] = useState(false);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const pg = pieces.reduce((n, p) => n + Number(p.net_weight || p.gross_weight || 0), 0);
  const waste = Math.round((Number(job.issued_grams) - pg - Number(ret || 0)) * 1000) / 1000;
  const allowed = Math.round(Number(job.issued_grams) * Number(job.allowed_wastage_pct) * 10) / 1000;
  const setP = (i: number, k: string, v: string) => setPieces(pieces.map((p, j) => (j === i ? { ...p, [k]: v } : p)));
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (!(await confirmDialog(`Receive ${pieces.length} piece(s), ${grams(ret || 0)} loose back, wastage ${grams(waste)}${Number(labour) ? `, labour bill ${amount(labour, currency)}` : ''}?`))) return;
    run(async () => {
      try {
        await rpc('commerce', 'jw_karigar_receive', { p_job: job.id, p_pieces: pieces.filter((p) => p.name && p.gross_weight), p_returned_grams: Number(ret || 0), p_labour: Number(labour || 0), p_accept_excess: accept, p_confirm: true });
        toast.success(`Job K-${job.number} received`); onSaved();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={`Receive job K-${job.number} from ${job.karigar}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">{grams(job.issued_grams)} of {job.karat} {job.metal} was issued. Allowed wastage {grams(allowed)}.</p>
        {pieces.map((p, i) => (
          <div className="form-grid" key={i}>
            <label>Piece name<input value={p.name} onChange={(e) => setP(i, 'name', e.target.value)} /></label>
            <label>Gross (g)<input type="number" inputMode="decimal" step="0.001" min="0" value={p.gross_weight} onChange={(e) => setP(i, 'gross_weight', e.target.value)} /></label>
            <label>Net metal (g)<input type="number" inputMode="decimal" step="0.001" min="0" value={p.net_weight} onChange={(e) => setP(i, 'net_weight', e.target.value)} placeholder="Same" /></label>
            <label>Making per gram ({currency})<input type="number" inputMode="decimal" step="0.01" min="0" value={p.making_value} onChange={(e) => setP(i, 'making_value', e.target.value)} /></label>
          </div>
        ))}
        <button type="button" className="small" onClick={() => setPieces([...pieces, { name: '', gross_weight: '', net_weight: '', making_kind: 'per_gram', making_value: '', stone_value: '' }])}>Add another piece</button>
        <div className="form-grid">
          <label>Loose metal returned (g)<input type="number" inputMode="decimal" step="0.001" min="0" value={ret} onChange={(e) => setRet(e.target.value)} /></label>
          <label>Labour charge ({currency})<input type="number" inputMode="decimal" step="0.01" min="0" value={labour} onChange={(e) => setLabour(e.target.value)} /></label>
        </div>
        <p>Wastage: <strong className={waste > allowed ? 'error' : ''}>{grams(waste)}</strong>{waste > allowed && ' (over the allowed amount)'}</p>
        {waste > allowed && <label className="check"><input type="checkbox" checked={accept} onChange={(e) => setAccept(e.target.checked)} /> Accept the extra wastage</label>}
        <p className="muted small">Labour becomes a bill from the karigar and is added to the pieces&rsquo; cost. Wastage is written off at the rate the metal was issued.</p>
        {problem && <p className="error" role="alert">{problem}</p>}
        <div className="form-actions"><button className="primary" disabled={busy || waste < 0}>Receive</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

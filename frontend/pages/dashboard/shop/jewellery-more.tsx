import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { CsvPicker, FeedLinks } from '@/components/IndFeeds';
import Modal from '@/components/Modal';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { LoadState, MethodSelect, QrCode, Tabs, grams, when } from '@/components/SectorKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { count } from '@/lib/format';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Jewellery, the rest: hallmarking with HUID and tag printing, tax on making charges, gold savings
// schemes, repair and custom orders, live rate feed and purity tester results.
export default function JewelleryMore() {
  return <AppShell><JewelleryMoreApp /></AppShell>;
}

type View = 'hallmark' | 'schemes' | 'orders' | 'tax' | 'rates' | 'purity';
const num = (v: any) => Number(v || 0);
// Rows whose listed fields contain the search text (case-insensitive)
const matching = (list: any[], q: string, keys: string[]) => {
  const text = q.trim().toLowerCase();
  return text ? list.filter((row) => keys.some((k) => String(row[k] ?? '').toLowerCase().includes(text))) : list;
};

function JewelleryMoreApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState<View>('hallmark');
  const load = useCallback(async () => {
    try { setData(await rpc('commerce', 'jw_more')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  return (
    <div className="stack">
      <ShopNav />
      <div className="page-head">
        <div>
          <h1>Hallmarking, schemes and orders</h1>
          <p className="muted">Hallmark pieces and print their tags, run gold savings schemes, take repairs and custom orders, set the tax on making charges and bring in rates and purity tests automatically.</p>
        </div>
        <Link href="/dashboard/shop/jewellery" className="button">Sell and stock</Link>
      </div>
      <LoadState error={error} data={data} reload={load} what="Jewellery">
        {data && <>
          <Attention clear="No piece is waiting on hallmarking and no order is late." items={[
            (() => { const n = data.items.filter((i: any) => i.hallmark_status === 'rejected').length; return n > 0 && { label: `${n} ${n === 1 ? 'piece was' : 'pieces were'} rejected at the hallmark centre`, onClick: () => setView('hallmark'), cta: 'Show', tone: 'danger' as const }; })(),
            (() => { const n = data.items.filter((i: any) => i.hallmark_status === 'sent').length; return n > 0 && { label: `${n} ${n === 1 ? 'piece is' : 'pieces are'} still at the hallmark centre`, onClick: () => setView('hallmark'), cta: 'Receive', tone: 'warn' as const }; })(),
            (() => { const n = data.orders.filter((o: any) => !['delivered', 'cancelled'].includes(o.status) && o.due_date && new Date(o.due_date).getTime() < Date.now()).length; return n > 0 && { label: `${n} repair or custom ${n === 1 ? 'order is' : 'orders are'} past the promised date`, onClick: () => setView('orders'), cta: 'Show', tone: 'danger' as const }; })(),
            (() => { const n = data.orders.filter((o: any) => o.status === 'ready').length; return n > 0 && { label: `${n} ${n === 1 ? 'order is' : 'orders are'} ready for the customer to collect`, onClick: () => setView('orders'), cta: 'Show', tone: 'warn' as const }; })()
          ]} />
          <Tabs panelId="jewellery-more-panel" label="Jewellery tools" value={view} onChange={setView} tabs={[['hallmark', 'Hallmark and tags'], ['schemes', 'Gold schemes'], ['orders', 'Repairs and orders'], ['tax', 'Tax'], ['rates', 'Rate feed'], ['purity', 'Purity tests']]} />
          <div role="tabpanel" id="jewellery-more-panel" aria-labelledby={`jewellery-more-panel-tab-${view}`}>
            {view === 'hallmark' && <Hallmark data={data} onDone={load} />}
            {view === 'schemes' && <Schemes data={data} onDone={load} />}
            {view === 'orders' && <Orders data={data} onDone={load} />}
            {view === 'tax' && <Tax data={data} onDone={load} />}
            {view === 'rates' && <RateFeed data={data} onDone={load} />}
            {view === 'purity' && <Purity data={data} onDone={load} />}
          </div>
        </>}
      </LoadState>
    </div>
  );
}

const HM: Record<string, [string, string]> = { none: ['', 'Not hallmarked'], sent: ['sent', 'At the centre'], hallmarked: ['paid', 'Hallmarked'], rejected: ['rejected', 'Rejected'] };

// ---------- Hallmarking and tags ----------
function Hallmark({ data, onDone }: { data: any; onDone: () => void }) {
  const [picked, setPicked] = useState<string[]>([]);
  const [centre, setCentre] = useState('');
  const [receive, setReceive] = useState<any>(null);
  const [huid, setHuid] = useState<any>(null);
  const [tags, setTags] = useState<any[] | null>(null);
  const { busy, run } = useSubmit();
  const [find, setFind] = useState('');
  const shown = useMemo(() => matching(data.items, find, ['tag', 'name', 'karat', 'metal', 'huid']), [data.items, find]);
  const toggle = (id: string) => setPicked(picked.includes(id) ? picked.filter((x) => x !== id) : [...picked, id]);
  const printTags = async () => { try { setTags(await rpc('commerce', 'jw_tags', { p_items: picked })); } catch (err: any) { toast.error(err.message); } };
  if (data.items.length === 0) return <div className="card"><EmptyState compact icon="money" title="No pieces in stock" line="Add pieces on the Sell and stock page first." /></div>;
  const sendable = picked.filter((id) => ['none', 'rejected'].includes(data.items.find((i: any) => i.id === id)?.hallmark_status));
  return (
    <div className="stack">
      <div className="card" style={{ display: 'flex', gap: 8, alignItems: 'flex-end', flexWrap: 'wrap' }}>
        <label className="field" style={{ flex: 1, minWidth: 200 }}><span>Hallmarking centre</span><input value={centre} onChange={(e) => setCentre(e.target.value)} placeholder="Name of the assaying and hallmarking centre" /></label>
        <button disabled={busy || sendable.length === 0 || !centre} onClick={() => run(async () => {
          try { const r: any = await rpc('commerce', 'jw_hallmark_send', { p_items: sendable, p_centre: centre }); toast.success(`Batch ${r.number}: ${count(r.pieces)} pieces sent`); setPicked([]); onDone(); } catch (err: any) { toast.error(err.message); }
        })}>Send {sendable.length || ''} to the centre</button>
        <button className="primary" disabled={picked.length === 0} onClick={printTags}>Print {picked.length || ''} tags</button>
      </div>
      <label>Find a piece<input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="Tag, name, karat or HUID" /></label>
      {shown.length === 0 ? <div className="card"><EmptyState compact icon="search" title="No piece matches" line={`Nothing matches "${find}".`} action={{ label: 'Clear search', onClick: () => setFind('') }} /></div> : (
      <div className="card table-wrap"><table><thead><tr><th><input type="checkbox" aria-label="Pick all shown pieces" checked={shown.every((i: any) => picked.includes(i.id))} onChange={(e) => setPicked(e.target.checked ? Array.from(new Set([...picked, ...shown.map((i: any) => i.id)])) : picked.filter((id) => !shown.some((i: any) => i.id === id)))} /></th><th>Tag</th><th>Piece</th><th>Karat</th><th className="num">Net</th><th>HUID</th><th>Hallmark</th><th /></tr></thead>
        <tbody>{shown.map((i: any) => (
          <tr key={i.id}><td><input type="checkbox" aria-label={`Pick ${i.tag}`} checked={picked.includes(i.id)} onChange={() => toggle(i.id)} /></td><td>{i.tag}</td><td>{i.name}</td><td>{i.karat} {i.metal}</td><td className="num">{grams(i.net_weight)}</td>
            <td>{i.huid || '—'}</td><td><span className={`badge ${HM[i.hallmark_status][0]}`}>{HM[i.hallmark_status][1]}</span></td>
            <td className="num">{i.hallmark_status !== 'sent' && <button className="link" onClick={() => setHuid(i)}>{i.huid ? 'Change HUID' : 'Enter HUID'}</button>}</td></tr>
        ))}</tbody></table></div>
      )}
      {data.batches.length > 0 && (
        <div className="card table-wrap"><table><thead><tr><th>Batch</th><th>Centre</th><th>Sent</th><th className="num">Pieces</th><th>Status</th><th className="num">Charges</th><th /></tr></thead>
          <tbody>{data.batches.map((b: any) => (
            <tr key={b.id}><td>{b.number}</td><td>{b.centre}</td><td>{formatDate(b.sent_on)}</td><td className="num">{count(b.pieces)}</td><td>{b.status === 'sent' ? 'At the centre' : `Back ${formatDate(b.received_on)}`}</td>
              <td className="num">{b.charges != null ? amount(b.charges, data.currency) : '—'}</td>
              <td className="num">{b.status === 'sent' && <button className="link" onClick={() => setReceive(b)}>Record results</button>}</td></tr>
          ))}</tbody></table></div>
      )}
      {receive && <ReceiveBatch batch={receive} items={data.items.filter((i: any) => i.hallmark_batch_id === receive.id && i.hallmark_status === 'sent')} onClose={() => setReceive(null)} onSaved={onDone} />}
      {huid && <HuidForm item={huid} onClose={() => setHuid(null)} onSaved={onDone} />}
      {tags && <TagSheet tags={tags} currency={data.currency} onClose={() => setTags(null)} />}
    </div>
  );
}

function ReceiveBatch({ batch, items, onClose, onSaved }: { batch: any; items: any[]; onClose: () => void; onSaved: () => void }) {
  const [res, setRes] = useState<Record<string, { huid: string; passed: boolean }>>(Object.fromEntries(items.map((i) => [i.id, { huid: '', passed: true }])));
  const [charges, setCharges] = useState('');
  const { busy, run } = useSubmit();
  return (
    <Modal title={`Hallmarking batch ${batch.number}`} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
        const results = items.filter((i) => !res[i.id].passed || res[i.id].huid).map((i) => ({ item_id: i.id, huid: res[i.id].huid, passed: res[i.id].passed }));
        try { const r: any = await rpc('commerce', 'jw_hallmark_receive', { p_batch: batch.id, p_results: results, p_charges: charges ? Number(charges) : null }); toast.success(`${r.hallmarked} hallmarked, ${r.rejected} rejected`); onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
      }); }}>
        <p className="muted small">Enter the 6-character HUID the centre gave each piece. Leave a piece empty if it is still at the centre.</p>
        {items.map((i) => (
          <div key={i.id} className="grid two" style={{ alignItems: 'end' }}>
            <label className="field"><span>{i.tag}, {i.name}</span><input maxLength={6} value={res[i.id].huid} disabled={!res[i.id].passed} onChange={(e) => setRes({ ...res, [i.id]: { ...res[i.id], huid: e.target.value.toUpperCase() } })} placeholder="HUID" /></label>
            <label style={{ display: 'flex', gap: 6 }}><input type="checkbox" checked={!res[i.id].passed} onChange={(e) => setRes({ ...res, [i.id]: { ...res[i.id], passed: !e.target.checked } })} />Rejected by the centre</label>
          </div>
        ))}
        <label className="field"><span>Centre&rsquo;s charges (optional, enter the bill itself in Accounting)</span><input type="number" inputMode="decimal" min="0" step="any" value={charges} onChange={(e) => setCharges(e.target.value)} /></label>
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save results</button></div>
      </form>
    </Modal>
  );
}

function HuidForm({ item, onClose, onSaved }: { item: any; onClose: () => void; onSaved: () => void }) {
  const [v, setV] = useState(item.huid || '');
  const { busy, run } = useSubmit();
  return (
    <Modal title={`HUID for ${item.tag}`} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
        try { await rpc('commerce', 'jw_huid_set', { p_item: item.id, p_huid: v }); toast.success('HUID saved'); onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
      }); }}>
        <label className="field"><span>HUID (6 letters or numbers)</span><input required maxLength={6} value={v} onChange={(e) => setV(e.target.value.toUpperCase())} /></label>
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
      </form>
    </Modal>
  );
}

function TagSheet({ tags, currency, onClose }: { tags: any[]; currency: string; onClose: () => void }) {
  return (
    <Modal title={`${tags.length} tags`} onClose={onClose}>
      <div className="print-area" style={{ display: 'flex', flexWrap: 'wrap', gap: 8 }}>
        {/* Printed swing tags stay black on white whatever the screen theme is */}
        {tags.map((t) => (
          <div key={t.id} style={{ border: '1px dashed gray', padding: 6, width: 220, display: 'flex', gap: 6, alignItems: 'center', background: 'white', color: 'black', fontSize: 11 }}>
            <QrCode value={t.huid ? `${t.tag}|${t.huid}` : t.tag} size={64} />
            <div>
              <strong>{t.tag}</strong><div>{t.name}</div><div>{t.karat} {t.metal}</div>
              <div>Gross {grams(t.gross_weight)} · Net {grams(t.net_weight)}</div>
              {t.huid && <div>HUID {t.huid}</div>}
              {t.price && <div>Today {amount(t.price.total, currency)}</div>}
            </div>
          </div>
        ))}
      </div>
      <div className="form-actions"><button type="button" onClick={() => window.print()}>Print</button><button className="primary" onClick={onClose}>Done</button></div>
    </Modal>
  );
}

// ---------- Gold savings schemes ----------
function Schemes({ data, onDone }: { data: any; onDone: () => void }) {
  const [scheme, setScheme] = useState<any>(null);
  const [join, setJoin] = useState(false);
  const [pay, setPay] = useState<any>(null);
  const { busy, run } = useSubmit();
  const close = (a: any) => run(async () => {
    if (!(await confirmDialog(`Close scheme S-${a.number} and pay back ${amount(a.paid, data.currency)} in cash?`))) return;
    try { await rpc('commerce', 'jw_scheme_close', { p_account: a.id, p_method: 'cash' }); toast.success('Scheme closed and refunded'); onDone(); } catch (err: any) { toast.error(err.message); }
  });
  return (
    <div className="stack">
      <div className="form-actions">
        {data.can_manage && <button onClick={() => setScheme({ mode: 'weight', karat: '22K', months: 11, bonus_instalments: 1 })}>New scheme</button>}
        <button className="primary" disabled={!data.schemes.some((s: any) => s.active)} onClick={() => setJoin(true)}>Enrol a customer</button>
      </div>
      {data.schemes.length === 0 ? <div className="card"><EmptyState compact icon="money" title="No schemes yet" line="Customers pay a fixed amount each month. By weight, each payment buys gold at that day's rate; by value, the shop adds a bonus instalment at the end. They redeem it against a purchase." /></div> : (
        <div className="card table-wrap"><table><thead><tr><th>Scheme</th><th>Type</th><th className="num">Months</th><th className="num">Bonus</th><th /></tr></thead>
          <tbody>{data.schemes.map((s: any) => <tr key={s.id}><td><strong>{s.name}</strong>{!s.active && <span className="muted"> (closed to new members)</span>}</td><td>{s.mode === 'weight' ? `By weight, ${s.karat} ${s.metal}` : 'By value'}</td><td className="num">{count(s.months)}</td><td className="num">{num(s.bonus_instalments)} instalment(s)</td><td className="num">{data.can_manage && <button className="link" onClick={() => setScheme(s)}>Edit</button>}</td></tr>)}</tbody></table></div>
      )}
      {data.scheme_accounts.length > 0 && (
        <div className="card table-wrap"><table><thead><tr><th>Account</th><th>Customer</th><th>Scheme</th><th className="num">Paid</th><th className="num">Gold saved</th><th className="num">Worth today</th><th>Status</th><th /></tr></thead>
          <tbody>{data.scheme_accounts.map((a: any) => (
            <tr key={a.id}><td>S-{a.number}</td><td>{a.customer}<div className="muted small">{a.phone}</div></td><td>{a.scheme}</td>
              <td className="num">{amount(a.paid, data.currency)}<div className="muted small">{count(a.instalments)} of {count(a.months)}</div></td>
              <td className="num">{a.mode === 'weight' ? grams(a.grams) : '—'}</td>
              <td className="num">{a.value_today != null ? amount(a.value_today, data.currency) : <span className="muted">Enter today&rsquo;s rate</span>}</td>
              <td>{a.status === 'open' ? (a.complete ? <span className="badge paid">Ready to redeem</span> : 'Paying') : a.status === 'redeemed' ? `Redeemed ${amount(a.redeemed_value, data.currency)}` : 'Closed'}</td>
              <td className="num" style={{ whiteSpace: 'nowrap' }}>{a.status === 'open' && <><button className="link" onClick={() => setPay(a)}>Take payment</button>{data.can_manage && <>{' '}<button className="link" disabled={busy} onClick={() => close(a)}>Close and refund</button></>}</>}</td></tr>
          ))}</tbody></table></div>
      )}
      <p className="muted small">When a customer is ready to buy, use &ldquo;Sell with a scheme&rdquo; below: the scheme&rsquo;s value comes off the sale and they pay the rest.</p>
      <RedeemSale data={data} onDone={onDone} />
      {scheme && <SchemeForm row={scheme} onClose={() => setScheme(null)} onSaved={onDone} />}
      {join && <JoinForm schemes={data.schemes.filter((s: any) => s.active)} onClose={() => setJoin(false)} onSaved={onDone} />}
      {pay && <PayForm account={pay} currency={data.currency} onClose={() => setPay(null)} onSaved={onDone} />}
    </div>
  );
}

function RedeemSale({ data, onDone }: { data: any; onDone: () => void }) {
  const open = data.scheme_accounts.filter((a: any) => a.status === 'open' && num(a.paid) > 0);
  const [acct, setAcct] = useState('');
  const [picked, setPicked] = useState<string[]>([]);
  const [method, setMethod] = useState('cash');
  const { busy, run } = useSubmit();
  if (open.length === 0) return null;
  const a = open.find((x: any) => x.id === acct);
  return (
    <div className="card stack">
      <strong>Sell with a scheme</strong>
      <div className="grid two">
        <label className="field"><span>Scheme account</span><select value={acct} onChange={(e) => setAcct(e.target.value)}><option value="">Choose…</option>{open.map((x: any) => <option key={x.id} value={x.id}>S-{x.number}, {x.customer} ({x.value_today != null ? amount(x.value_today, data.currency) : 'no rate today'})</option>)}</select></label>
        <MethodSelect value={method} onChange={setMethod} label="The rest paid by" />
      </div>
      {a && <div className="field"><span>Pieces</span>{data.items.map((i: any) => <label key={i.id} style={{ display: 'flex', gap: 6 }}><input type="checkbox" checked={picked.includes(i.id)} onChange={() => setPicked(picked.includes(i.id) ? picked.filter((x) => x !== i.id) : [...picked, i.id])} />{i.tag}, {i.name}, {grams(i.net_weight)}</label>)}</div>}
      <div className="form-actions"><button className="primary" disabled={busy || !a || picked.length === 0} onClick={() => run(async () => {
        if (!(await confirmDialog(`Sell ${picked.length} piece(s) to ${a.customer}, using scheme S-${a.number}?`))) return;
        try {
          const r: any = await rpc('commerce', 'jw_sell_full', { p_items: picked, p_customer_name: a.customer, p_phone: a.phone, p_method: method, p_old_gold: null, p_confirm: true, p_scheme_account: a.id, p_order: null, p_extra_lines: null });
          toast.success(`${r.invoice_number}: ${amount(r.amount, data.currency)}, scheme paid ${amount(r.scheme_value, data.currency)}, collect ${amount(r.to_collect, data.currency)}`); setPicked([]); setAcct(''); onDone();
        } catch (err: any) { toast.error(err.message); }
      })}>Sell and redeem</button></div>
    </div>
  );
}

function SchemeForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ name: row.name || '', mode: row.mode || 'weight', metal: row.metal || 'gold', karat: row.karat || '22K', months: String(row.months ?? 11), bonus_instalments: String(row.bonus_instalments ?? 0), active: row.active !== false });
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.type === 'checkbox' ? e.target.checked : e.target.value });
  return (
    <Modal title={row.id ? 'Edit scheme' : 'New gold scheme'} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
        try { await rpc('commerce', 'jw_scheme_save', { p_data: f, p_id: row.id || null }); toast.success('Saved'); onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
      }); }}>
        <label className="field"><span>Name</span><input required value={f.name} onChange={set('name')} placeholder="e.g. 11 + 1 Gold Plan" /></label>
        <label className="field"><span>How it works</span><select value={f.mode} onChange={set('mode')}><option value="weight">By weight: each payment buys gold at that day&rsquo;s rate</option><option value="value">By value: money saved plus a bonus</option></select></label>
        {f.mode === 'weight' && <div className="grid two"><label className="field"><span>Metal</span><select value={f.metal} onChange={set('metal')}><option value="gold">Gold</option><option value="silver">Silver</option><option value="platinum">Platinum</option></select></label><label className="field"><span>Karat</span><input value={f.karat} onChange={set('karat')} /></label></div>}
        <div className="grid two">
          <label className="field"><span>Monthly instalments</span><input type="number" inputMode="numeric" min="1" max="60" required value={f.months} onChange={set('months')} /></label>
          <label className="field"><span>Bonus (instalments the shop adds at the end)</span><input type="number" inputMode="decimal" min="0" step="any" value={f.bonus_instalments} onChange={set('bonus_instalments')} /></label>
        </div>
        <label style={{ display: 'flex', gap: 8 }}><input type="checkbox" checked={f.active} onChange={set('active')} />Open to new members</label>
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
      </form>
    </Modal>
  );
}

function JoinForm({ schemes, onClose, onSaved }: { schemes: any[]; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ scheme: schemes[0]?.id || '', name: '', phone: '', monthly: '' });
  const { busy, run } = useSubmit();
  return (
    <Modal title="Enrol a customer" onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
        try { const r: any = await rpc('commerce', 'jw_scheme_join', { p_scheme: f.scheme, p_customer_name: f.name, p_phone: f.phone, p_monthly: Number(f.monthly) }); toast.success(`Scheme account S-${r.number} opened`); onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
      }); }}>
        <label className="field"><span>Scheme</span><select value={f.scheme} onChange={(e) => setF({ ...f, scheme: e.target.value })}>{schemes.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
        <div className="grid two"><label className="field"><span>Customer name</span><input required value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} /></label><label className="field"><span>Phone</span><input value={f.phone} onChange={(e) => setF({ ...f, phone: e.target.value })} /></label></div>
        <label className="field"><span>Monthly amount</span><input type="number" inputMode="decimal" min="1" step="any" required value={f.monthly} onChange={(e) => setF({ ...f, monthly: e.target.value })} /></label>
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Enrol</button></div>
      </form>
    </Modal>
  );
}

function PayForm({ account, currency, onClose, onSaved }: { account: any; currency: string; onClose: () => void; onSaved: () => void }) {
  const [amt, setAmt] = useState(String(account.monthly_amount));
  const [method, setMethod] = useState('cash');
  const { busy, run } = useSubmit();
  return (
    <Modal title={`Payment for S-${account.number}, ${account.customer}`} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
        try { const r: any = await rpc('commerce', 'jw_scheme_pay', { p_account: account.id, p_amount: Number(amt), p_method: method }); toast.success(r.grams ? `${amount(Number(amt), currency)} taken, ${grams(r.grams)} added` : `${amount(Number(amt), currency)} taken`); onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
      }); }}>
        <label className="field"><span>Amount</span><input type="number" inputMode="decimal" min="1" step="any" required value={amt} onChange={(e) => setAmt(e.target.value)} /></label>
        <MethodSelect value={method} onChange={setMethod} />
        <p className="muted small">The money is held as a customer deposit until the scheme is redeemed.</p>
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Take payment</button></div>
      </form>
    </Modal>
  );
}

// ---------- Repairs and custom orders ----------
const ORDER_STATUS: Record<string, [string, string]> = { received: ['new', 'Taken in'], in_work: ['in_progress', 'Being made'], ready: ['done', 'Ready to collect'], delivered: ['delivered', 'Delivered'], cancelled: ['cancelled', 'Cancelled'] };

function Orders({ data, onDone }: { data: any; onDone: () => void }) {
  const [add, setAdd] = useState<string | null>(null);
  const [adv, setAdv] = useState<any>(null);
  const [deliver, setDeliver] = useState<any>(null);
  const { busy, run } = useSubmit();
  const move = (o: any, status: string, job?: string) => run(async () => {
    if (status === 'cancelled' && !(await confirmDialog(`Cancel order J-${o.number}${num(o.advance_paid) ? ` and refund the advance of ${amount(o.advance_paid, data.currency)}` : ''}?`))) return;
    try { await rpc('commerce', 'jw_order_status', { p_order: o.id, p_status: status, p_karigar_job: job || null }); toast.success(`Order J-${o.number}: ${ORDER_STATUS[status]?.[1] || status}`); onDone(); } catch (err: any) { toast.error(err.message); }
  });
  const [find, setFind] = useState('');
  const shown = useMemo(() => matching(data.orders, find, ['number', 'customer', 'phone', 'description']), [data.orders, find]);
  return (
    <div className="stack">
      <div className="form-actions"><button onClick={() => setAdd('repair')}>Take in a repair</button><button className="primary" onClick={() => setAdd('custom')}>New custom order</button></div>
      {data.orders.length === 0 ? <div className="card"><EmptyState compact icon="money" title="No repairs or orders" line="Take in a repair or a made-to-order piece, collect an advance, follow it through the karigar and bill it on delivery." /></div> : (
        <>
        <label>Find an order<input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="Number, customer, phone or work" /></label>
        {shown.length === 0 ? <div className="card"><EmptyState compact icon="search" title="No order matches" line={`Nothing matches "${find}".`} action={{ label: 'Clear search', onClick: () => setFind('') }} /></div> : (
        <div className="card table-wrap"><table><thead><tr><th>No.</th><th>Customer</th><th>Work</th><th>Due</th><th className="num">Estimate</th><th className="num">Advance</th><th>Status</th><th /></tr></thead>
          <tbody>{shown.map((o: any) => (
            <tr key={o.id}><td>J-{o.number}<div className="muted small">{o.kind === 'repair' ? 'Repair' : 'Custom'}</div></td><td>{o.customer}<div className="muted small">{o.phone}</div></td>
              <td>{o.description}{o.received_grams && <div className="muted small">Customer&rsquo;s metal: {grams(o.received_grams)} {o.karat}</div>}{o.karigar_job_number && <div className="muted small">Karigar job K-{o.karigar_job_number}</div>}</td>
              <td>{o.due_date ? formatDate(o.due_date) : '—'}</td><td className="num">{o.estimate != null ? amount(o.estimate, data.currency) : '—'}</td>
              <td className="num">{amount(o.advance_paid, data.currency)}</td>
              <td><span className={`badge ${ORDER_STATUS[o.status][0]}`}>{ORDER_STATUS[o.status][1]}</span>{o.status === 'delivered' && o.charge != null && <div className="muted small">Billed {amount(o.charge, data.currency)}</div>}</td>
              <td className="num" style={{ whiteSpace: 'nowrap' }}>{!['delivered', 'cancelled'].includes(o.status) && <>
                <button className="link" onClick={() => setAdv(o)}>Advance</button>{' '}
                {o.status === 'received' && <><select aria-label="Send to karigar" value="" disabled={busy} onChange={(e) => move(o, 'in_work', e.target.value || undefined)} style={{ width: 'auto' }}><option value="">Start work…</option><option value="">No karigar job</option>{data.jobs.filter((j: any) => j.status === 'issued').map((j: any) => <option key={j.id} value={j.id}>Karigar job K-{j.number}</option>)}</select>{' '}</>}
                {o.status === 'in_work' && <><button className="link" disabled={busy} onClick={() => move(o, 'ready')}>Mark ready</button>{' '}</>}
                <button className="link" onClick={() => setDeliver(o)}>Deliver</button>{' '}
                <button className="link" disabled={busy} onClick={() => move(o, 'cancelled')}>Cancel</button></>}</td></tr>
          ))}</tbody></table></div>
        )}
        </>
      )}
      {add && <OrderForm kind={add} onClose={() => setAdd(null)} onSaved={onDone} />}
      {adv && <AdvanceForm order={adv} currency={data.currency} onClose={() => setAdv(null)} onSaved={onDone} />}
      {deliver && <DeliverForm order={deliver} data={data} onClose={() => setDeliver(null)} onSaved={onDone} />}
    </div>
  );
}

function OrderForm({ kind, onClose, onSaved }: { kind: string; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ kind, customer_name: '', phone: '', description: '', metal: 'gold', karat: '22K', received_grams: '', estimate: '', due_date: '', notes: '' });
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.value });
  return (
    <Modal title={kind === 'repair' ? 'Take in a repair' : 'New custom order'} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
        try { const r: any = await rpc('commerce', 'jw_order_save', { p_data: f }); toast.success(`Order J-${r.number} taken in`); onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
      }); }}>
        <div className="grid two"><label className="field"><span>Customer name</span><input required value={f.customer_name} onChange={set('customer_name')} /></label><label className="field"><span>Phone</span><input value={f.phone} onChange={set('phone')} /></label></div>
        <label className="field"><span>{kind === 'repair' ? 'What needs doing' : 'What to make'}</span><textarea required value={f.description} onChange={set('description')} /></label>
        <div className="grid two">
          <label className="field"><span>Metal</span><select value={f.metal} onChange={set('metal')}><option value="gold">Gold</option><option value="silver">Silver</option><option value="platinum">Platinum</option></select></label>
          <label className="field"><span>Karat</span><input value={f.karat} onChange={set('karat')} /></label>
          {kind === 'repair' && <label className="field"><span>Weight of the customer&rsquo;s piece (g)</span><input type="number" inputMode="decimal" min="0" step="any" value={f.received_grams} onChange={set('received_grams')} /></label>}
          <label className="field"><span>Estimate</span><input type="number" inputMode="decimal" min="0" step="any" value={f.estimate} onChange={set('estimate')} /></label>
          <label className="field"><span>Promised by</span><input type="date" value={f.due_date} onChange={set('due_date')} /></label>
        </div>
        <label className="field"><span>Notes</span><textarea value={f.notes} onChange={set('notes')} /></label>
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
      </form>
    </Modal>
  );
}

function AdvanceForm({ order, currency, onClose, onSaved }: { order: any; currency: string; onClose: () => void; onSaved: () => void }) {
  const [amt, setAmt] = useState('');
  const [method, setMethod] = useState(order.advance_method || 'cash');
  const { busy, run } = useSubmit();
  return (
    <Modal title={`Advance on J-${order.number}`} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
        try { await rpc('commerce', 'jw_order_advance', { p_order: order.id, p_amount: Number(amt), p_method: method }); toast.success(`${amount(Number(amt), currency)} advance taken`); onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
      }); }}>
        <label className="field"><span>Amount</span><input type="number" inputMode="decimal" min="1" step="any" required value={amt} onChange={(e) => setAmt(e.target.value)} /></label>
        <MethodSelect value={method} onChange={setMethod} />
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Take advance</button></div>
      </form>
    </Modal>
  );
}

function DeliverForm({ order, data, onClose, onSaved }: { order: any; data: any; onClose: () => void; onSaved: () => void }) {
  const [charge, setCharge] = useState(order.kind === 'repair' && order.estimate != null ? String(order.estimate) : '');
  const [picked, setPicked] = useState<string[]>([]);
  const [method, setMethod] = useState('cash');
  const { busy, run } = useSubmit();
  return (
    <Modal title={`Deliver J-${order.number}`} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
        try {
          const r: any = await rpc('commerce', 'jw_order_deliver', { p_order: order.id, p_charge: charge ? Number(charge) : null, p_items: picked, p_method: method, p_confirm: true });
          toast.success(`${r.invoice_number}: ${amount(r.amount, data.currency)}, advance used ${amount(r.advance_used, data.currency)}, collect ${amount(r.to_collect, data.currency)}`); onSaved(); onClose();
        } catch (err: any) { toast.error(err.message); }
      }); }}>
        <label className="field"><span>{order.kind === 'repair' ? 'Repair charge' : 'Labour or design charge (optional)'}</span><input type="number" inputMode="decimal" min="0" step="any" value={charge} onChange={(e) => setCharge(e.target.value)} /></label>
        {order.kind === 'custom' && <div className="field"><span>Finished piece from stock (sold at today&rsquo;s rate)</span>{data.items.map((i: any) => <label key={i.id} style={{ display: 'flex', gap: 6 }}><input type="checkbox" checked={picked.includes(i.id)} onChange={() => setPicked(picked.includes(i.id) ? picked.filter((x) => x !== i.id) : [...picked, i.id])} />{i.tag}, {i.name}, {grams(i.net_weight)}</label>)}</div>}
        <MethodSelect value={method} onChange={setMethod} label="Balance paid by" />
        <p className="muted small">The advance of {amount(order.advance_paid, data.currency)} comes off the bill. Tax uses the codes on the Tax tab.</p>
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || (!charge && picked.length === 0)}>Deliver and bill</button></div>
      </form>
    </Modal>
  );
}

// ---------- Tax ----------
function Tax({ data, onDone }: { data: any; onDone: () => void }) {
  const [f, setF] = useState({ ...data.settings });
  const { busy, run } = useSubmit();
  if (!data.can_manage) return <div className="card"><EmptyState compact icon="money" title="Owners and admins only" line="Ask an owner to set the tax codes." /></div>;
  const pick = (k: string, label: string, hint: string) => (
    <label className="field"><span>{label}</span><select value={f[k] || ''} onChange={(e) => setF({ ...f, [k]: e.target.value })}><option value="">No tax</option>{data.tax_rates.map((t: any) => <option key={t.id} value={t.id}>{t.name} ({num(t.rate)}%)</option>)}</select><span className="muted small">{hint}</span></label>
  );
  return (
    <div className="card stack">
      <p className="muted">Many countries tax the metal and the making charges at different rates. Pick the tax code for each part of a sale; every sale, repair and order after this uses them. {data.tax_rates.length === 0 && <><Link href="/dashboard/accounting/taxes">Add your tax rates in Accounting</Link> first.</>}</p>
      <div className="grid two">
        {pick('metal_tax_rate_id', 'Metal value', 'Weight × today’s rate')}
        {pick('making_tax_rate_id', 'Making charges', 'Also used for custom-order labour')}
        {pick('stone_tax_rate_id', 'Stones', 'Stone and diamond value on a piece')}
        {pick('repair_tax_rate_id', 'Repairs', 'Repair charges')}
      </div>
      <div className="form-actions"><button className="primary" disabled={busy} onClick={() => run(async () => {
        try { await rpc('commerce', 'jw_tax_save', { p_data: f }); toast.success('Tax codes saved'); onDone(); } catch (err: any) { toast.error(err.message); }
      })}>Save</button></div>
    </div>
  );
}

// ---------- Rate feed ----------
function RateFeed({ data, onDone }: { data: any; onDone: () => void }) {
  const [f, setF] = useState({ feed_sell_markup_pct: String(data.settings.feed_sell_markup_pct), feed_buy_discount_pct: String(data.settings.feed_buy_discount_pct) });
  const { busy, run } = useSubmit();
  const upload = (rows: any[]) => run(async () => {
    try { const n = await rpc('commerce', 'jw_rates_import', { p_rows: rows }); toast.success(`${n} rates set for today`); onDone(); } catch (err: any) { toast.error(err.message); }
  });
  return (
    <div className="stack">
      <div className="card table-wrap"><table><thead><tr><th>Today</th><th className="num">Purity</th><th className="num">We sell at</th><th className="num">We buy at</th><th>From</th><th>Set</th></tr></thead>
        <tbody>{data.rates.length === 0 ? <tr><td colSpan={6}><EmptyState compact icon="money" title="No rates for today yet" line="Upload a rates file, connect a feed, or enter them on the Sell and stock page." /></td></tr> : data.rates.map((r: any) => <tr key={r.id}><td>{r.karat} {r.metal}</td><td className="num">{(num(r.purity) * 100).toFixed(1)}%</td><td className="num">{amount(r.sell_rate, data.currency)}</td><td className="num">{amount(r.buy_rate, data.currency)}</td><td>{({ manual: 'By hand', csv: 'File', feed: 'Rate feed' } as any)[r.source] || r.source}</td><td>{when(r.created_at)}</td></tr>)}</tbody></table></div>
      {data.can_manage && (
        <div className="card stack">
          <p className="muted">When a feed or file gives the spot price of pure metal, your selling and buying rates are worked out from it with these margins.</p>
          <div className="grid two">
            <label className="field"><span>Add to spot when selling (%)</span><input type="number" inputMode="decimal" step="any" value={f.feed_sell_markup_pct} onChange={(e) => setF({ ...f, feed_sell_markup_pct: e.target.value })} /></label>
            <label className="field"><span>Take off spot when buying (%)</span><input type="number" inputMode="decimal" step="any" value={f.feed_buy_discount_pct} onChange={(e) => setF({ ...f, feed_buy_discount_pct: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button disabled={busy} onClick={() => run(async () => {
            try { await rpc('commerce', 'jw_tax_save', { p_data: { ...data.settings, ...f } }); toast.success('Margins saved'); onDone(); } catch (err: any) { toast.error(err.message); }
          })}>Save margins</button></div>
          <CsvPicker label="Upload today's rates (CSV)" columns="metal, karat, purity, and either rate (spot per gram of pure metal) or sell_rate and buy_rate" onRows={(r) => r.length && upload(r)} />
        </div>
      )}
      <FeedLinks feed="bullion" canManage={data.can_manage} />
    </div>
  );
}

// ---------- Purity tests ----------
function Purity({ data, onDone }: { data: any; onDone: () => void }) {
  const [f, setF] = useState({ sample_ref: '', device: '', gold_pct: '', silver_pct: '', copper_pct: '' });
  const [buy, setBuy] = useState<any>(null);
  const { busy, run } = useSubmit();
  const add = (rows: any[]) => run(async () => {
    try { const n = await rpc('commerce', 'jw_purity_import', { p_rows: rows }); toast.success(`${n} results added`); setF({ sample_ref: '', device: '', gold_pct: '', silver_pct: '', copper_pct: '' }); onDone(); } catch (err: any) { toast.error(err.message); }
  });
  return (
    <div className="stack">
      <div className="card stack">
        <strong>Add a test result by hand</strong>
        <form className="grid two" onSubmit={(e) => { e.preventDefault(); add([f]); }}>
          <label className="field"><span>Sample or customer reference</span><input value={f.sample_ref} onChange={(e) => setF({ ...f, sample_ref: e.target.value })} /></label>
          <label className="field"><span>Tester</span><input value={f.device} onChange={(e) => setF({ ...f, device: e.target.value })} placeholder="e.g. XRF machine" /></label>
          <label className="field"><span>Gold %</span><input type="number" inputMode="decimal" min="0" max="100" step="any" value={f.gold_pct} onChange={(e) => setF({ ...f, gold_pct: e.target.value })} /></label>
          <label className="field"><span>Silver %</span><input type="number" inputMode="decimal" min="0" max="100" step="any" value={f.silver_pct} onChange={(e) => setF({ ...f, silver_pct: e.target.value })} /></label>
          <label className="field"><span>Copper %</span><input type="number" inputMode="decimal" min="0" max="100" step="any" value={f.copper_pct} onChange={(e) => setF({ ...f, copper_pct: e.target.value })} /></label>
          <div className="form-actions"><button className="primary" disabled={busy}>Add</button></div>
        </form>
        <CsvPicker label="Or upload the tester's export (CSV)" columns="sample_ref, device, gold_pct, silver_pct, copper_pct, tested_at (other columns are kept)" onRows={(r) => r.length && add(r)} />
      </div>
      {data.tests.length > 0 && (
        <div className="card table-wrap"><table><thead><tr><th>Tested</th><th>Reference</th><th>Tester</th><th className="num">Gold</th><th className="num">Silver</th><th className="num">Copper</th><th>From</th><th /></tr></thead>
          <tbody>{data.tests.map((t: any) => (
            <tr key={t.id}><td>{when(t.tested_at)}</td><td>{t.sample_ref || '—'}</td><td>{t.device || '—'}</td><td className="num">{t.gold_pct != null ? `${t.gold_pct}%` : '—'}</td><td className="num">{t.silver_pct != null ? `${t.silver_pct}%` : '—'}</td><td className="num">{t.copper_pct != null ? `${t.copper_pct}%` : '—'}</td>
              <td>{({ manual: 'By hand', csv: 'File', feed: 'Tester' } as any)[t.source]}</td>
              <td className="num">{t.buyback_id ? <span className="muted">Used on a buy-back</span> : num(t.gold_pct) > 0 && <button className="link" onClick={() => setBuy(t)}>Buy this gold</button>}</td></tr>
          ))}</tbody></table></div>
      )}
      <FeedLinks feed="purity" canManage={data.can_manage} />
      {buy && <BuyTested test={buy} currency={data.currency} onClose={() => setBuy(null)} onSaved={onDone} />}
    </div>
  );
}

function BuyTested({ test, currency, onClose, onSaved }: { test: any; currency: string; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ name: '', phone: '', karat: '22K', gross: '' });
  const [method, setMethod] = useState('cash');
  const [quote, setQuote] = useState<any>(null);
  const { busy, run } = useSubmit();
  useEffect(() => {
    if (!num(f.gross)) { setQuote(null); return; }
    rpc('commerce', 'jw_buyback_quote', { p_metal: 'gold', p_gross: Number(f.gross), p_purity_pct: Number(test.gold_pct) }).then(setQuote).catch((err: any) => setQuote({ error: err.message }));
  }, [f.gross, test.gold_pct]);
  return (
    <Modal title={`Buy old gold tested at ${test.gold_pct}%`} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
        try { const r: any = await rpc('commerce', 'jw_buyback_tested', { p_test: test.id, p_customer_name: f.name, p_phone: f.phone, p_karat: f.karat, p_gross: Number(f.gross), p_method: method, p_confirm: true }); toast.success(`Bought for ${amount(r.value, currency)}`); onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
      }); }}>
        <div className="grid two"><label className="field"><span>Seller&rsquo;s name</span><input required value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} /></label><label className="field"><span>Phone</span><input value={f.phone} onChange={(e) => setF({ ...f, phone: e.target.value })} /></label>
          <label className="field"><span>Weight (g)</span><input type="number" inputMode="decimal" min="0" step="any" required value={f.gross} onChange={(e) => setF({ ...f, gross: e.target.value })} /></label><label className="field"><span>Keep in stock as</span><input value={f.karat} onChange={(e) => setF({ ...f, karat: e.target.value })} /></label></div>
        <MethodSelect value={method} onChange={setMethod} label="Paid out by" />
        {quote && (quote.error ? <p className="muted">{quote.error}</p> : <p>Pure gold {grams(quote.fine_weight)} × {amount(quote.pure_rate, currency)}{num(quote.deduction_pct) ? ` less ${quote.deduction_pct}%` : ''} = <strong>{amount(quote.value, currency)}</strong></p>)}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || !quote || quote.error}>Buy</button></div>
      </form>
    </Modal>
  );
}

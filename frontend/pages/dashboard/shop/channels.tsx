import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import shopCss from '@/styles/shop.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { downloadCsv, parseCsv } from '@/lib/csv';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function ShopChannels() {
  return <AppShell><ChannelsApp /></AppShell>;
}

const PLATFORM: Record<string, string> = { amazon: 'Amazon', daraz: 'Daraz', noon: 'Noon', foodpanda: 'Foodpanda', ubereats: 'Uber Eats', talabat: 'Talabat', other: 'Other' };

// What each platform asks for before orders and stock can flow on their own
const KEYS: Record<string, string[]> = {
  amazon: ['Selling Partner API app (LWA client ID and client secret)', 'Refresh token from authorising your seller account', 'Seller ID and marketplace ID'],
  daraz: ['Daraz Open Platform app key and app secret', 'Seller access token from authorising your shop'],
  noon: ['Noon partner API key', 'Partner (project) code for your store'],
  foodpanda: ['Delivery Hero integration access for your vendor', 'Vendor ID (and chain ID if you have branches)'],
  ubereats: ['Uber Eats Marketplace API client ID and client secret', 'Store ID for each location'],
  talabat: ['Delivery Hero integration access for your vendor', 'Vendor ID for each branch'],
  other: ['Whatever the platform gives you to send orders by webhook']
};

type Channel = { id: string; platform: string; kind: string; name: string; commission_pct: number; fee_per_order: number; is_active: boolean;
  last_order_at: string | null; token: string | null; orders: number; failed: number; listings: number; pending_push: number; owed: number };

function ChannelsApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<{ kind: 'add' | 'connect' | 'import' | 'stock' | 'payout' | 'edit'; channel?: Channel } | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc('commerce', 'channels_data')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const retry = (id: string) => run(async () => {
    try {
      const r = await rpc('commerce', 'retry_channel_order', { p_id: id });
      if (Number(r.created) > 0) toast.success('Order created'); else toast.error('Still not created', { detail: r.results?.[0]?.error });
      load();
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Sales channels</h1>
        <p className="muted">Orders from Amazon, Daraz, Noon, Foodpanda, Uber Eats and Talabat become real orders and invoices here, with the platform’s commission booked. Each platform order number is only ever brought in once.</p>
      </div>
      {data?.is_admin && <button type="button" className="primary" onClick={() => setOpen({ kind: 'add' })}>Add a channel</button>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Channels didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={4} columns={6} /></div>;
  const channels: Channel[] = data.channels;
  const byId = Object.fromEntries(channels.map((c) => [c.id, c]));
  const cur = data.currency;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <Attention clear="Every channel order came in and stock is up to date everywhere." items={[
        ...channels.filter((c) => c.failed > 0).map((c) => ({ label: `${c.failed} ${c.name} ${c.failed === 1 ? 'order' : 'orders'} failed to come in`, tone: 'danger' as const, cta: 'Retry below' })),
        ...channels.filter((c) => c.pending_push > 0).map((c) => ({ label: `${c.pending_push} stock ${c.pending_push === 1 ? 'change' : 'changes'} not pushed to ${c.name} yet`, tone: 'warn' as const })),
        ...channels.filter((c) => Number(c.owed) > 0).map((c) => ({ label: `${c.name} owes you ${amount(c.owed, cur)}`, tone: 'warn' as const }))
      ]} />
      <section className="card">
        {channels.length === 0
          ? <EmptyState compact title="No channels yet" line={data.is_admin ? 'Add the marketplaces and delivery apps you sell on.' : 'Ask an owner or admin to add the platforms you sell on.'}
              action={data.is_admin ? { label: 'Add a channel', onClick: () => setOpen({ kind: 'add' }) } : undefined} />
          : (
            <div className={`table-wrap ${shopCss.hide2} ${shopCss.hide3} ${shopCss.hide6}`}>
              <table>
                <thead><tr><th>Channel</th><th>Connection</th><th className="num">Commission</th><th className="num">Orders</th><th className="num">They owe you</th><th>Stock push</th><th /></tr></thead>
                <tbody>
                  {channels.map((c) => (
                    <tr key={c.id}>
                      <td><strong>{c.name}</strong><div className="muted small">{PLATFORM[c.platform]} · {c.kind === 'food' ? 'Food delivery' : 'Marketplace'}{!c.is_active && ' · Paused'}</div></td>
                      <td><span className="badge pending">File and webhook</span><div className="muted small">{c.last_order_at ? `Last order ${new Date(c.last_order_at).toLocaleString()}` : 'No orders yet'}</div></td>
                      <td className="num">{Number(c.commission_pct)}%{Number(c.fee_per_order) > 0 && ` + ${amount(c.fee_per_order, cur)}`}</td>
                      <td className="num">{c.orders}{c.failed > 0 && <div className="small" style={{ color: 'var(--danger, #b42318)' }}>{c.failed} need a look</div>}</td>
                      <td className="num">{amount(c.owed, cur)}</td>
                      <td>{c.listings} linked{c.pending_push > 0 && <div className="muted small">{c.pending_push} waiting</div>}</td>
                      <td style={{ whiteSpace: 'nowrap' }}>
                        <button type="button" className="small" onClick={() => setOpen({ kind: 'connect', channel: c })}>Connect</button>
                        {canEdit && <button type="button" className="small" onClick={() => setOpen({ kind: 'import', channel: c })}>Import orders</button>}
                        <button type="button" className="small" onClick={() => setOpen({ kind: 'stock', channel: c })}>Stock</button>
                        {data.is_admin && <button type="button" className="small" onClick={() => setOpen({ kind: 'payout', channel: c })}>Payout</button>}
                        {data.is_admin && <button type="button" className="small" onClick={() => setOpen({ kind: 'edit', channel: c })}>Edit</button>}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        <p className="muted small">The platform collects from the buyer, so each order is paid into Marketplace Clearing and its commission is booked to Marketplace Commission. When the platform pays you, record the payout to move the money to your bank.</p>
      </section>

      <section className="card">
        <h2>Recent channel orders</h2>
        {data.orders.length === 0
          ? <EmptyState compact title="No channel orders yet" line="Import a file or send orders to the channel’s webhook." />
          : (
            <div className={`table-wrap ${shopCss.hide3} ${shopCss.hide4} ${shopCss.hide6}`}>
              <table>
                <thead><tr><th>Received</th><th>Channel</th><th>Platform order</th><th>Came in by</th><th className="num">Total</th><th className="num">Commission</th><th>Result</th><th /></tr></thead>
                <tbody>
                  {data.orders.map((o: any) => (
                    <tr key={o.id}>
                      <td>{new Date(o.received_at).toLocaleString()}</td>
                      <td>{byId[o.channel_id]?.name || ''}</td>
                      <td>#{o.external_ref}</td>
                      <td>{o.source === 'webhook' ? 'Webhook' : o.source === 'csv' ? 'File' : 'By hand'}</td>
                      <td className="num">{o.status === 'created' ? amount(o.gross, cur) : ''}</td>
                      <td className="num">{o.status === 'created' ? amount(o.commission, cur) : ''}</td>
                      <td>{o.status === 'created' ? <span className="badge paid">Order #{o.number}</span> : <><span className="badge cancelled">Not created</span><div className="muted small">{o.error}</div></>}</td>
                      <td>{canEdit && o.status === 'failed' && <button type="button" className="small" disabled={busy} onClick={() => retry(o.id)}>Try again</button>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
      </section>

      {open?.kind === 'add' && <ChannelForm onClose={() => setOpen(null)} onDone={() => { setOpen(null); load(); }} />}
      {open?.kind === 'edit' && open.channel && <ChannelForm channel={open.channel} onClose={() => setOpen(null)} onDone={() => { setOpen(null); load(); }} />}
      {open?.kind === 'connect' && open.channel && <Connect channel={open.channel} isAdmin={data.is_admin} onClose={() => setOpen(null)} onChanged={load} />}
      {open?.kind === 'import' && open.channel && <ImportOrders channel={open.channel} onClose={() => setOpen(null)} onDone={load} />}
      {open?.kind === 'stock' && open.channel && <Stock channel={open.channel} canEdit={canEdit} onClose={() => { setOpen(null); load(); }} />}
      {open?.kind === 'payout' && open.channel && <Payout channel={open.channel} currency={cur} onClose={() => setOpen(null)} onDone={() => { setOpen(null); load(); }} />}
    </div>
  );
}

function ChannelForm({ channel, onClose, onDone }: { channel?: Channel; onClose: () => void; onDone: () => void }) {
  const [form, setForm] = useState({ platform: channel?.platform || 'daraz', name: channel?.name || '', kind: channel?.kind || 'marketplace',
    commission_pct: String(channel?.commission_pct ?? ''), fee_per_order: String(channel?.fee_per_order ?? ''), is_active: channel?.is_active ?? true });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        await rpc('commerce', 'save_channel', { p_id: channel?.id || null, p_data: { ...form, commission_pct: form.commission_pct || 0, fee_per_order: form.fee_per_order || 0 } });
        toast.success(channel ? 'Channel saved' : 'Channel added');
        onDone();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={channel ? `Edit ${channel.name}` : 'Add a channel'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          {!channel && <label>Platform<select value={form.platform} onChange={(e) => setForm({ ...form, platform: e.target.value })}>{Object.entries(PLATFORM).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>}
          {!channel && form.platform === 'other' && <label>Type<select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}><option value="marketplace">Marketplace</option><option value="food">Food delivery</option></select></label>}
          <label>Name<input value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} maxLength={80} placeholder={PLATFORM[form.platform]} /></label>
          <label>Commission %<input type="number" step="0.001" min={0} max={100} value={form.commission_pct} onChange={(e) => setForm({ ...form, commission_pct: e.target.value })} /></label>
          <label>Fixed fee per order<input type="number" step="0.01" min={0} value={form.fee_per_order} onChange={(e) => setForm({ ...form, fee_per_order: e.target.value })} /></label>
          {channel && <label className="check"><input type="checkbox" checked={form.is_active} onChange={(e) => setForm({ ...form, is_active: e.target.checked })} /> Taking orders</label>}
        </div>
        <p className="muted small">If an order says what commission the platform took, that figure is used instead.</p>
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function Connect({ channel, isAdmin, onClose, onChanged }: { channel: Channel; isAdmin: boolean; onClose: () => void; onChanged: () => void }) {
  const [token, setToken] = useState(channel.token);
  const { busy, run } = useSubmit();
  const url = token && typeof window !== 'undefined' ? `${window.location.origin}/api/channels/inbound/${token}` : '';
  const copy = async () => { try { await navigator.clipboard.writeText(url); toast.success('Address copied'); } catch { toast.error('Copy didn’t work. Select the address and copy it.'); } };
  const rotate = async () => {
    if (!(await confirmDialog('Make a new address? The old one stops working straight away.'))) return;
    return run(async () => {
      try { setToken(await rpc('commerce', 'rotate_channel_token', { p_id: channel.id })); toast.success('New address made'); onChanged(); }
      catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    });
  };
  return (
    <Modal title={`Connect ${channel.name}`} onClose={onClose}>
      <div className="stack">
        <div>
          <h4>Live connection to {PLATFORM[channel.platform]}</h4>
          <p><span className="badge pending">Not connected</span> GET-LY doesn’t hold {PLATFORM[channel.platform]} partner keys yet, so orders and stock don’t flow on their own. To connect it directly you will need:</p>
          <ul>{(KEYS[channel.platform] || KEYS.other).map((k) => <li key={k}>{k}</li>)}</ul>
          <p className="muted small">Never send these keys by chat or email. When a live connection is added, they will be entered on this screen by an owner.</p>
        </div>
        <div>
          <h4>What works today</h4>
          <ul>
            <li><strong>Import orders</strong> from the file the seller centre exports.</li>
            <li><strong>Webhook</strong>: any tool that can post JSON (a connector, Zapier, your own script) can send orders to the address below.</li>
            <li><strong>Stock</strong>: every stock change is queued for this channel. Download it as a file and upload it to the seller centre.</li>
          </ul>
        </div>
        {isAdmin ? (
          <div>
            <h4>Webhook address</h4>
            <p className="muted small">Keep it private: anyone with this address can send orders. Orders arrive as the person who made the address.</p>
            <input readOnly value={url} onFocus={(e) => e.currentTarget.select()} aria-label="Webhook address" />
            <div className="form-actions"><button type="button" onClick={copy}>Copy</button><button type="button" disabled={busy} onClick={rotate}>Make a new address</button></div>
            <pre className="small" style={{ whiteSpace: 'pre-wrap', overflowX: 'auto' }}>{`POST, JSON body:
{ "external_ref": "D-10042", "customer_name": "Ali", "phone": "0300...",
  "address": "...", "city": "Lahore", "shipping": 150,
  "commission": 120,            (optional: otherwise worked out)
  "items": [ { "sku": "TSHIRT-M", "quantity": 2, "unit_price": 1200 } ] }`}</pre>
          </div>
        ) : <p className="muted small">An owner or admin can see the webhook address.</p>}
        <div className="form-actions"><button type="button" onClick={onClose}>Close</button></div>
      </div>
    </Modal>
  );
}

const HEADERS = ['order_number', 'sku', 'name', 'quantity', 'unit_price', 'customer_name', 'phone', 'address', 'city', 'shipping', 'commission'];

function ImportOrders({ channel, onClose, onDone }: { channel: Channel; onClose: () => void; onDone: () => void }) {
  const [orders, setOrders] = useState<any[] | null>(null);
  const [problem, setProblem] = useState('');
  const [result, setResult] = useState<any>(null);
  const { busy, run } = useSubmit();

  const readFile = async (file: File) => {
    setProblem(''); setResult(null);
    const table = parseCsv(await file.text()).filter((r) => r.some((c) => c.trim()));
    if (table.length < 2) { setProblem('The file has no orders in it.'); return; }
    const head = table[0].map((h) => h.trim().toLowerCase().replace(/\s+/g, '_'));
    const col = (name: string) => head.indexOf(name);
    if (col('order_number') < 0 || col('quantity') < 0 || col('unit_price') < 0) { setProblem('The file needs order_number, quantity and unit_price columns. Download the template to see the layout.'); return; }
    const grouped = new Map<string, any>();
    for (const r of table.slice(1)) {
      const get = (name: string) => (col(name) >= 0 ? (r[col(name)] || '').trim() : '');
      const ref = get('order_number');
      if (!ref) continue;
      const o = grouped.get(ref) || { external_ref: ref, customer_name: get('customer_name'), phone: get('phone'), address: get('address'), city: get('city'),
        shipping: get('shipping') || 0, ...(get('commission') !== '' ? { commission: get('commission') } : {}), items: [] };
      o.items.push({ sku: get('sku'), name: get('name'), quantity: get('quantity'), unit_price: get('unit_price') });
      grouped.set(ref, o);
    }
    setOrders(Array.from(grouped.values()));
  };

  const submit = (e: FormEvent) => {
    e.preventDefault();
    if (!orders?.length) return;
    return run(async () => {
      try {
        const r = await rpc('commerce', 'import_channel_orders', { p_channel: channel.id, p_orders: orders.slice(0, 500), p_source: 'csv' });
        setResult(r);
        toast.success(`${r.created} created, ${r.duplicates} already here, ${r.failed} not created`);
        onDone();
      } catch (err: any) { setProblem(err.message); }
    });
  };

  return (
    <Modal title={`Import ${channel.name} orders`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">One row per item. Rows with the same order number make one order. An order number already brought in is skipped, so the same file can be imported twice safely.</p>
        <div className="form-actions"><button type="button" className="small" onClick={() => downloadCsv('channel-orders-template.csv', [HEADERS, ['D-10042', 'TSHIRT-M', 'T-shirt medium', 2, 1200, 'Ali Khan', '03001234567', 'House 1, Street 2', 'Lahore', 150, '']])}>Download template</button></div>
        <label>CSV file<input type="file" accept=".csv,text/csv" onChange={(e) => e.target.files?.[0] && readFile(e.target.files[0])} /></label>
        {orders && <p>{orders.length} {orders.length === 1 ? 'order' : 'orders'} found{orders.length > 500 && ' (the first 500 will be imported)'}.</p>}
        {result && result.failed > 0 && (
          <ul className="small">{result.results.filter((x: any) => x.result === 'failed').slice(0, 10).map((x: any) => <li key={x.external_ref}>#{x.external_ref}: {x.error}</li>)}</ul>
        )}
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy || !orders?.length}>{busy ? 'Importing…' : 'Import'}</button><button type="button" onClick={onClose}>Close</button></div>
      </form>
    </Modal>
  );
}

function Stock({ channel, canEdit, onClose }: { channel: Channel; canEdit: boolean; onClose: () => void }) {
  const [data, setData] = useState<any>(null);
  const [skus, setSkus] = useState<Record<string, string>>({});
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const load = useCallback(async () => {
    try {
      const d = await rpc('commerce', 'channel_stock', { p_channel: channel.id });
      setData(d);
      setSkus(Object.fromEntries(d.items.map((i: any) => [i.item_id, i.external_sku || ''])));
    } catch (err: any) { setProblem(err.message); }
  }, [channel.id]);
  useEffect(() => { load(); }, [load]);

  const saveSku = (itemId: string) => run(async () => {
    try { await rpc('commerce', 'save_channel_listing', { p_channel: channel.id, p_item: itemId, p_sku: skus[itemId] || '' }); toast.success('Saved'); load(); }
    catch (err: any) { toast.error('That didn’t save', { detail: err.message }); }
  });
  const pending = (data?.queue || []).filter((q: any) => q.status === 'pending');
  const download = () => run(async () => {
    downloadCsv(`${channel.name.replace(/\W+/g, '-').toLowerCase()}-stock.csv`, [['sku', 'quantity'], ...pending.map((q: any) => [q.external_sku, q.quantity])]);
    if (!(await confirmDialog('Did the file download? Mark these stock levels as sent once you have uploaded it to the seller centre.'))) return;
    try { await rpc('commerce', 'mark_stock_pushed', { p_channel: channel.id, p_ids: pending.map((q: any) => q.id) }); toast.success('Marked as sent'); load(); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  return (
    <Modal title={`${channel.name} stock`} onClose={onClose}>
      <div className="stack">
        {problem && <p className="error">{problem}</p>}
        {!data ? <SkeletonTable rows={4} columns={3} /> : (
          <>
            <div>
              <h4>Waiting to send ({pending.length})</h4>
              {pending.length === 0 ? <p className="muted small">Stock on {channel.name} is up to date with what was last sent.</p> : (
                <>
                  <p className="muted small">Every time stock changes for a linked item, its new level is queued here. With no live connection yet, download the file and upload it to the seller centre.</p>
                  <div className="form-actions"><button type="button" className="primary" disabled={busy} onClick={download}>Download stock file</button></div>
                </>
              )}
            </div>
            <div>
              <h4>Link items to {channel.name} SKUs</h4>
              {data.items.length === 0 ? <p className="muted small">Add items in Inventory first.</p> : (
                <div className="table-wrap" style={{ maxHeight: 320, overflowY: 'auto' }}>
                  <table>
                    <thead><tr><th>Item</th><th className="num">In stock</th><th>{channel.name} SKU</th><th /></tr></thead>
                    <tbody>
                      {data.items.map((i: any) => (
                        <tr key={i.item_id}>
                          <td>{i.name}<div className="muted small">{i.sku}</div></td>
                          <td className="num">{Number(i.quantity)}</td>
                          <td><input value={skus[i.item_id] || ''} onChange={(e) => setSkus({ ...skus, [i.item_id]: e.target.value })} maxLength={80} disabled={!canEdit} aria-label={`${channel.name} SKU for ${i.name}`} /></td>
                          <td>{canEdit && (skus[i.item_id] || '') !== (i.external_sku || '') && <button type="button" className="small" disabled={busy} onClick={() => saveSku(i.item_id)}>Save</button>}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
              <p className="muted small">Orders match items by this SKU first, then by your own SKU or barcode, then by name.</p>
            </div>
          </>
        )}
        <div className="form-actions"><button type="button" onClick={onClose}>Close</button></div>
      </div>
    </Modal>
  );
}

function Payout({ channel, currency, onClose, onDone }: { channel: Channel; currency: string; onClose: () => void; onDone: () => void }) {
  const [accounts, setAccounts] = useState<any[]>([]);
  const [form, setForm] = useState({ amount: String(Math.max(0, Number(channel.owed)) || ''), account: '', date: new Date().toISOString().slice(0, 10), reference: '' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => {
    rows('accounting', 'accounts', (q: any) => q.eq('is_cash', true).eq('is_active', true).not('code', 'in', '(1270,1280)').order('code'))
      .then((list) => { setAccounts(list); if (list[0]) setForm((f) => ({ ...f, account: f.account || list[0].id })); })
      .catch(() => setProblem('Your bank accounts didn’t load'));
  }, []);
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (!(await confirmDialog(`Record ${amount(form.amount, currency)} paid out by ${channel.name}? This posts to your books.`))) return;
    return run(async () => {
      setProblem('');
      try {
        await rpc('commerce', 'record_channel_payout', { p_channel: channel.id, p_amount: form.amount, p_account: form.account, p_date: form.date, p_reference: form.reference });
        toast.success('Payout recorded');
        onDone();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={`${channel.name} payout`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">{channel.name} owes you {amount(channel.owed, currency)} after commission. Record what landed in your bank.</p>
        <div className="form-grid">
          <label>Amount<input type="number" step="0.01" min={0.01} value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} required /></label>
          <label>Paid into<select value={form.account} onChange={(e) => setForm({ ...form, account: e.target.value })} required>{accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}</select></label>
          <label>Date<input type="date" value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} required /></label>
          <label>Reference<input value={form.reference} onChange={(e) => setForm({ ...form, reference: e.target.value })} maxLength={80} placeholder="Statement number" /></label>
        </div>
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy || !form.account}>{busy ? 'Saving…' : 'Record payout'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

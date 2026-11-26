// Courier labels on Pick, pack and ship: the connection card (list page), "Get rates" and "Buy label"
// (packed pick list), and the label with "Track" and "Cancel label" (shipped pick list).
// Setup, labels and tracking live in the procure schema (migration 897); buying and tracking go through
// /api/inventory/courier, which reads the provider key on the server.
import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { call, ops } from '@/components/OpsKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { partnerPost } from '@/lib/partnerApi';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

type Addr = { name?: string; company?: string; street1?: string; street2?: string; city?: string; state?: string; zip?: string; country?: string; phone?: string; email?: string };
type Connection = {
  connected: boolean; can_manage: boolean; provider?: 'test_courier' | 'shippo'; provider_name?: string; mode?: string; is_active?: boolean;
  has_secret?: boolean; ship_from?: Addr; label_format?: string; notify_customer?: boolean; webhook_url?: string | null; updated_by?: string;
};
type Rate = { id: string; carrier: string; service: string; amount: number | null; currency: string | null; est_days: number | null };
type Label = {
  id: string; provider_name: string; mode: string; carrier: string; service: string | null; amount: number | null; currency: string | null;
  tracking_number: string; tracking_url: string | null; label_url: string; label_format: string; status: string; cancel_detail: string | null;
  tracking_status: string; tracking_label: string; tracking_detail: string | null; tracking_location: string | null; tracking_at: string | null;
  last_error: string | null; shipped_notice: string | null; delivered_notice: string | null; can_cancel: boolean; created_by: string; created_at: string;
  events: { status: string; label: string; detail: string | null; location: string | null; occurred_at: string }[];
};

const price = (amount: number | null, currency: string | null) =>
  amount == null ? 'Price on request' : `${currency || ''} ${Number(amount).toFixed(2)}`.trim();
const when = (iso: string | null) => (iso ? new Date(iso).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : '');
const TONE: Record<string, string> = { delivered: 'delivered', in_transit: 'pending', out_for_delivery: 'pending', pre_transit: 'new', failure: 'failed', returned: 'failed', unknown: 'draft' };

function AddressFields({ value, onChange, label }: { value: Addr; onChange: (a: Addr) => void; label: string }) {
  const field = (key: keyof Addr, name: string, extra: Record<string, unknown> = {}) => (
    <label>{name}<input value={value[key] || ''} onChange={(e) => onChange({ ...value, [key]: e.target.value })} aria-label={`${label} ${name.toLowerCase()}`} {...extra} /></label>
  );
  return (
    <div className="form-grid">
      {field('name', 'Name', { required: true, maxLength: 80 })}
      {field('company', 'Company', { maxLength: 80 })}
      {field('street1', 'Street', { required: true, maxLength: 120 })}
      {field('street2', 'Street line 2', { maxLength: 120 })}
      {field('city', 'City', { required: true, maxLength: 80 })}
      {field('state', 'State or county', { maxLength: 40 })}
      {field('zip', 'Postcode', { required: true, maxLength: 20 })}
      {field('country', 'Country code', { required: true, maxLength: 2, placeholder: 'GB', pattern: '[A-Za-z]{2}', title: 'Two letters, like GB, US or PK' })}
      {field('phone', 'Phone', { maxLength: 30, inputMode: 'tel' })}
      {field('email', 'Email', { maxLength: 200, type: 'email' })}
    </div>
  );
}

// ---------------------------------------------------------------- list page: connection card + setup
export function CourierSetupCard() {
  const [conn, setConn] = useState<Connection | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState(false);
  const load = useCallback(async () => {
    try { setConn(await call<Connection>('carrier_connection')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  if (error) return <ErrorNotice title="Could not load courier labels" message={error} onRetry={load} />;
  if (!conn) return null;
  return (
    <>
      <div className={ops.slot}>
        {conn.connected ? (
          <span><strong>Courier labels: {conn.provider_name}.</strong> Get rates and buy a label on any packed order. Test mode: labels are not real and nothing is charged.</span>
        ) : (
          <span><strong>Carrier labels: not connected.</strong> Print labels from your carrier's site for now, then type the tracking number in when you ship.{conn.can_manage ? ' Or connect a courier to buy labels here.' : ' An owner or admin can connect a courier.'}</span>
        )}
        {conn.can_manage ? (
          <button type="button" className="small" onClick={() => setOpen(true)}>{conn.provider ? 'Courier settings' : 'Connect a courier'}</button>
        ) : (
          <span className={`badge ${conn.connected ? 'pending' : 'inactive'}`}>{conn.connected ? 'Test mode' : 'Not set up'}</span>
        )}
      </div>
      {open && <CourierSetup conn={conn} onClose={() => setOpen(false)} onSaved={(c) => { setConn(c); }} />}
    </>
  );
}

function CourierSetup({ conn, onClose, onSaved }: { conn: Connection; onClose: () => void; onSaved: (c: Connection) => void }) {
  const [form, setForm] = useState({
    provider: conn.provider || 'test_courier', token: '', label_format: conn.label_format || 'PDF',
    notify_customer: conn.notify_customer ?? true, is_active: conn.is_active ?? true, ship_from: (conn.ship_from || {}) as Addr
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const payload: Record<string, unknown> = { provider: form.provider, label_format: form.label_format, notify_customer: form.notify_customer, is_active: form.is_active, ship_from: form.ship_from };
        if (form.token.trim()) payload.token = form.token.trim();
        const saved = await call<Connection>('save_carrier_connection', { p_data: payload });
        onSaved(saved);
        toast.success(`${saved.provider_name} saved`, { detail: 'Test mode: labels are not real and nothing is charged' });
        if (form.provider !== 'shippo') onClose();
        setForm({ ...form, token: '' });
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => run(async () => {
    if (!(await confirmDialog('Disconnect the courier? Labels already bought stay on their orders, but you will track and cancel them on the courier’s site.'))) return;
    try {
      await call('remove_carrier_connection');
      onSaved(await call<Connection>('carrier_connection'));
      toast.success('Courier disconnected');
      onClose();
    } catch (err: any) { setError(err.message); }
  });
  return (
    <Modal title="Courier labels" onClose={onClose}>
      <form onSubmit={submit} className="stack" style={{ gap: 'var(--s-3)' }}>
        <p className="muted small" style={{ margin: 0 }}>Buy shipping labels from a packed order and follow the parcel until it is delivered. Only test mode is switched on for now, so labels are not real and nothing is charged.</p>
        <label>Courier connection
          <select value={form.provider} onChange={(e) => setForm({ ...form, provider: e.target.value as any })}>
            <option value="test_courier">Test courier (built in, no account needed)</option>
            <option value="shippo">Shippo, test mode (UPS, USPS, DHL, FedEx and more)</option>
          </select>
        </label>
        {form.provider === 'shippo' && (
          <>
            <label>Shippo test token
              <input type="password" autoComplete="off" value={form.token} placeholder={conn.provider === 'shippo' && conn.has_secret ? 'Saved. Leave empty to keep it.' : 'shippo_test_...'}
                onChange={(e) => setForm({ ...form, token: e.target.value })} />
            </label>
            <p className="muted small" style={{ margin: 0 }}>In Shippo, open Settings, API, and copy the test token. It is stored encrypted and only our server reads it. Live tokens are refused until live labels are switched on.</p>
            {conn.provider === 'shippo' && conn.webhook_url && (
              <div className="stack" style={{ gap: 4 }}>
                <span className="small"><strong>Tracking webhook.</strong> In Shippo, Settings, Webhooks, add this address for "Track updated" so deliveries show up straight away. Without it we check every 15 minutes to an hour.</span>
                <div className={ops.row}>
                  <code className={ops.ref} style={{ whiteSpace: 'normal', wordBreak: 'break-all' }}>{conn.webhook_url}</code>
                  <button type="button" className="small" onClick={() => { navigator.clipboard?.writeText(conn.webhook_url || ''); toast.success('Copied'); }}>Copy</button>
                </div>
              </div>
            )}
          </>
        )}
        <h3 style={{ margin: 0 }}>Parcels are sent from</h3>
        <AddressFields label="Sender" value={form.ship_from} onChange={(ship_from) => setForm({ ...form, ship_from })} />
        <div className="form-grid">
          <label>Label file
            <select value={form.label_format} onChange={(e) => setForm({ ...form, label_format: e.target.value })}>
              <option value="PDF">PDF (A4 or letter)</option><option value="PDF_4x6">PDF 4x6 inch</option><option value="ZPLII">ZPL for thermal printers</option>
            </select>
          </label>
        </div>
        <label className="check"><input type="checkbox" checked={form.notify_customer} onChange={(e) => setForm({ ...form, notify_customer: e.target.checked })} /> Email the customer when it ships and when it is delivered</label>
        <p className="muted small" style={{ margin: 0 }}>While in test mode these emails go to the person who bought the label, not the customer.</p>
        <label className="check"><input type="checkbox" checked={form.is_active} onChange={(e) => setForm({ ...form, is_active: e.target.checked })} /> Switched on</label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Close</button>
          {conn.provider && <button type="button" className="ghost" disabled={busy} onClick={remove}>Disconnect</button>}
        </div>
      </form>
    </Modal>
  );
}

// ---------------------------------------------------------------- packed pick list: get rates, buy label
export function CourierShip({ list, onShipped, onConnection }: { list: any; onShipped: () => Promise<void>; onConnection?: (connected: boolean) => void }) {
  const [conn, setConn] = useState<Connection | null>(null);
  const [to, setTo] = useState<Addr>({});
  const [rates, setRates] = useState<Rate[] | null>(null);
  const [chosen, setChosen] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    let live = true;
    (async () => {
      try {
        const panel = await call<{ connection: Connection }>('courier_panel', { p_pick_list: list.id });
        if (!live) return;
        setConn(panel.connection);
        onConnection?.(panel.connection.connected);
        if (panel.connection.connected) {
          const prep = await partnerPost<{ to: Addr }>('/api/inventory/courier', { action: 'prepare', pick_list: list.id });
          if (live) setTo(prep.to || {});
        }
      } catch (err: any) { if (live) setError(err.message); }
    })();
    return () => { live = false; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [list.id]);

  if (!conn?.connected) return error ? <ErrorNotice message={error} /> : null;

  const getRates = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        setError('');
        const out = await partnerPost<{ rates: Rate[] }>('/api/inventory/courier', { action: 'rates', pick_list: list.id, to });
        setRates(out.rates);
        setChosen(out.rates[0]?.id || '');
      } catch (err: any) { setRates(null); setError(err.message); }
    });
  };
  const buy = () => run(async () => {
    const rate = rates?.find((r) => r.id === chosen);
    if (!rate) return;
    try {
      setError('');
      const out = await partnerPost<{ label: Label }>('/api/inventory/courier', { action: 'buy', pick_list: list.id, rate: rate.id, to });
      toast.success(`Label bought: ${out.label.tracking_number}`, { detail: `${list.source_ref} is marked shipped${out.label.shipped_notice && out.label.shipped_notice !== 'off' ? `, ${out.label.shipped_notice}` : ''}`,
        action: { label: 'Print label', onClick: () => window.open(out.label.label_url, '_blank', 'noopener') } });
      await onShipped();
    } catch (err: any) { setError(err.message); }
  });

  return (
    <section className="card">
      <div className={ops.spread}>
        <h2 style={{ margin: 0 }}>Buy a label</h2>
        <span className="badge pending">{conn.provider_name}, test mode</span>
      </div>
      <p className="muted small">Check where it's going, get rates for the {list.cartons.length} {list.cartons.length === 1 ? 'carton' : 'cartons'} you packed, then buy the label. Buying it marks the order shipped.</p>
      <form onSubmit={getRates}>
        <AddressFields label="Delivery" value={to} onChange={(a) => { setTo(a); setRates(null); }} />
        <div className="form-actions"><button disabled={busy} aria-busy={busy || undefined}>{busy && !rates ? 'Getting rates…' : rates ? 'Get rates again' : 'Get rates'}</button></div>
      </form>
      {rates && (
        <fieldset className="stack" style={{ gap: 6, border: 0, padding: 0, margin: 'var(--s-3) 0 0' }}>
          <legend className="small"><strong>Choose a service</strong></legend>
          {rates.map((r) => (
            <label key={r.id} className="check" style={{ justifyContent: 'space-between' }}>
              <span><input type="radio" name="rate" checked={chosen === r.id} onChange={() => setChosen(r.id)} /> {r.carrier} {r.service}
                {r.est_days != null && <span className="muted"> · {r.est_days === 1 ? '1 day' : `${r.est_days} days`}</span>}</span>
              <strong>{price(r.amount, r.currency)}</strong>
            </label>
          ))}
          <div className="form-actions"><button type="button" className="primary" disabled={busy || !chosen} aria-busy={busy || undefined} onClick={buy}>{busy ? 'Buying…' : 'Buy label'}</button></div>
        </fieldset>
      )}
      <ErrorNotice message={error} />
    </section>
  );
}

// ---------------------------------------------------------------- labels on a pick list: track, cancel
export function CourierTracking({ list, onChanged }: { list: any; onChanged: () => Promise<void> }) {
  const [labels, setLabels] = useState<Label[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const load = useCallback(async () => {
    try { setLabels((await call<{ labels: Label[] }>('courier_panel', { p_pick_list: list.id })).labels || []); } catch (err: any) { setError(err.message); }
  }, [list.id]);
  useEffect(() => { load(); }, [load, list.status]);

  if (!labels.length) return null;
  const replace = (l: Label) => setLabels(labels.map((x) => (x.id === l.id ? l : x)));
  const track = (l: Label) => run(async () => {
    try {
      const out = await partnerPost<{ label: Label }>('/api/inventory/courier', { action: 'track', label: l.id });
      replace(out.label);
      toast.success(out.label.tracking_label, { detail: out.label.tracking_detail || undefined });
    } catch (err: any) { setError(err.message); }
  });
  const cancel = (l: Label) => run(async () => {
    if (!(await confirmDialog(`Cancel label ${l.tracking_number}? ${list.source_ref} goes back to packed so you can ship it again.`))) return;
    try {
      await partnerPost('/api/inventory/courier', { action: 'cancel', label: l.id });
      toast.success('Label cancelled', { detail: `${list.source_ref} is back to packed` });
      await onChanged();
      await load();
    } catch (err: any) { setError(err.message); }
  });

  return (
    <section className="card">
      <h2 style={{ marginTop: 0 }}>Courier label{labels.length > 1 ? 's' : ''}</h2>
      <div className="stack" style={{ gap: 'var(--s-3)' }}>
        {labels.map((l) => (
          <div key={l.id} className={ops.carton}>
            <div className={ops.spread}>
              <span><strong>{l.carrier}{l.service ? ` ${l.service}` : ''}</strong> <span className={ops.ref}>{l.tracking_number}</span>
                {l.mode === 'test' && <span className="badge pending" style={{ marginLeft: 6 }}>Test</span>}</span>
              <span className={`badge ${l.status === 'cancelled' ? 'cancelled' : TONE[l.tracking_status] || 'draft'}`}>{l.tracking_label}</span>
            </div>
            <p className="small" style={{ margin: '6px 0' }}>
              {price(l.amount, l.currency)} · bought {formatDate(l.created_at)}{l.created_by ? ` by ${l.created_by}` : ''}
              {l.tracking_detail && l.status !== 'cancelled' && <> · {l.tracking_detail}{l.tracking_location ? `, ${l.tracking_location}` : ''}</>}
              {l.status === 'cancelled' && l.cancel_detail && <> · {l.cancel_detail}</>}
            </p>
            {(l.shipped_notice || l.delivered_notice) && <p className="muted small" style={{ margin: '0 0 6px' }}>Customer notice: {[l.shipped_notice && `shipped, ${l.shipped_notice}`, l.delivered_notice && `delivered, ${l.delivered_notice}`].filter(Boolean).join('; ')}</p>}
            {l.last_error && l.status === 'active' && <p className="small" style={{ margin: '0 0 6px' }}>Last tracking check failed: {l.last_error}</p>}
            {l.status === 'active' && (
              <div className={ops.row}>
                <a className="button small" href={l.label_url} target="_blank" rel="noreferrer">Print label{l.label_format === 'ZPLII' ? ' (ZPL)' : ''}</a>
                <button type="button" className="small" disabled={busy} onClick={() => track(l)}>Track</button>
                {l.tracking_url && <a className="button small ghost" href={l.tracking_url} target="_blank" rel="noreferrer">Carrier tracking page</a>}
                {l.can_cancel && <button type="button" className="small ghost" disabled={busy} onClick={() => cancel(l)}>Cancel label</button>}
              </div>
            )}
            {l.events.length > 0 && l.status === 'active' && (
              <ol className="small muted" style={{ margin: '8px 0 0', paddingLeft: 18 }}>
                {l.events.slice(0, 8).map((e, i) => <li key={i}>{when(e.occurred_at)}: {e.detail || e.label}{e.location ? `, ${e.location}` : ''}</li>)}
              </ol>
            )}
          </div>
        ))}
      </div>
      <ErrorNotice message={error} />
    </section>
  );
}

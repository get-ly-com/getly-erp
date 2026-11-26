import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import TravelNav from '@/components/TravelNav';
import { rpc } from '@/lib/db';
import { errorText } from '@/lib/revenue';
import Icon from '@/components/Icon';
import tv from '@/styles/travel.module.css';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function BookingPartner() {
  return <AppShell><BookingApp /></AppShell>;
}

type Connector = { provider: string; mode: 'test' | 'live'; stays_enabled: boolean; is_active: boolean; has_secret: boolean; updated_at: string } | null;

function BookingApp() {
  const [data, setData] = useState<{ connector: Connector } | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState({ mode: 'test' as 'test' | 'live', token: '', stays: false, active: true });
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const connector = await rpc<Connector>('revenue', 'travel_connector');
      setData({ connector });
      if (connector) setForm((f) => ({ ...f, mode: connector.mode, stays: connector.stays_enabled, active: connector.is_active }));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('revenue', 'save_travel_connector', { p_mode: form.mode, p_secret: form.token.trim() || null, p_stays: form.stays, p_active: form.active });
        toast.success('Duffel saved', { detail: form.mode === 'test' ? 'Test mode: bookings are not real' : 'Live mode: bookings are real and paid from your Duffel balance' });
        setForm((f) => ({ ...f, token: '' }));
        await load();
      } catch (err) { toast.error('That didn’t save', { detail: errorText(err) }); }
    });
  };

  const remove = () => run(async () => {
    if (!(await confirmDialog('Disconnect Duffel? Bookings already made stay with their trips.'))) return;
    try {
      await rpc('revenue', 'remove_travel_connector', {});
      toast.success('Duffel disconnected');
      setForm({ mode: 'test', token: '', stays: false, active: true });
      await load();
    } catch (err) { toast.error('That didn’t work', { detail: errorText(err) }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Booking partner</h1>
        <p className="muted">Search and book flights from a trip, checked against your travel policy. Duffel, a licensed travel seller, sells the tickets on your own Duffel account and charges you per booking. Tickets are paid from your Duffel balance.</p>
      </div>
    </div>
  );

  if (error && !data) return <div className={`stack ${tv.page}`}><TravelNav />{head}<ErrorNotice title="This didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className={`stack ${tv.page}`}><TravelNav />{head}<div className="card"><SkeletonText lines={5} /></div></div>;
  const c = data.connector;

  return (
    <div className={`stack ${tv.page}`}>
      <TravelNav />
      {head}
      <div className={`${tv.answer} ${!c ? tv.answerWarn : !c.is_active || !c.has_secret ? tv.answerWarn : ''}`} role="status" aria-live="polite" aria-atomic="true">
        <Icon name={c && c.is_active && c.has_secret ? 'check' : 'warn'} size={20} />
        <span className={tv.answerText}>
          <strong>{!c ? 'Not connected' : !c.has_secret ? 'Connected without an access token' : !c.is_active ? 'Connected but switched off' : c.mode === 'live' ? 'Live: bookings are real and paid' : 'Test mode: nothing booked is real'}</strong>
          <span>{!c ? 'Trips can still be booked on your usual site; add an access token below to search and book from a trip.' : !c.has_secret ? 'Paste an access token below so flight search works.' : !c.is_active ? 'Turn it on below so travellers can search from their trips.' : `Flight search is on${c.stays_enabled ? ', hotel search too' : ''}.`}</span>
        </span>
      </div>
      <form className="card" onSubmit={save} aria-busy={busy}>
        <h2>Duffel account {c && <span className={`badge ${c.mode === 'live' ? 'approved' : 'pending'}`}>{c.mode === 'live' ? 'Live' : 'Test mode'}</span>}</h2>
        <p className="muted small">Create an access token in your Duffel dashboard. It’s stored encrypted and only our server reads it. Leave the box empty to keep the saved one. Only owners and admins can change this.</p>
        <div className="form-grid">
          <label>Mode
            <select value={form.mode} onChange={(e) => setForm({ ...form, mode: e.target.value as 'test' | 'live' })}>
              <option value="test">Test (Duffel Airways, nothing real)</option><option value="live">Live</option>
            </select>
          </label>
          <label>Access token {c?.has_secret && <span className="muted small">(saved)</span>}
            <input type="password" autoComplete="off" placeholder={`duffel_${form.mode}_…`} value={form.token} onChange={(e) => setForm({ ...form, token: e.target.value })} />
          </label>
          <label className="check"><input type="checkbox" checked={form.stays} onChange={(e) => setForm({ ...form, stays: e.target.checked })} /> Hotel search (Duffel Stays)</label>
          <label className="check"><input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} /> Switched on</label>
        </div>
        <p className="muted small">Duffel turns on Stays for each account on request, so leave hotel search off until they confirm. Hotel booking from Get-ly isn’t built yet: search shows prices against your hotel caps, then book through Duffel or your usual site and add the reference to the trip.</p>
        <div className="form-actions">
          {c && <button type="button" className="danger" disabled={busy} onClick={remove}>Disconnect</button>}
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button>
        </div>
      </form>
    </div>
  );
}

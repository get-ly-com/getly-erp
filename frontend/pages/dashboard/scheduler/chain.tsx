import { FormEvent, useEffect, useState } from 'react';
import Link from 'next/link';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import SchedulerNav, { addDays, dayLabel } from '@/components/SchedulerNav';
import { toast } from '@/components/Toast';
import { money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { CompareBars } from '@/components/ui/DataViz';
import sc from '@/styles/scheduler.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function HotelChain() {
  return <AppShell><ChainApp /></AppShell>;
}

type Tab = 'dashboard' | 'properties' | 'rates' | 'guests';
const pct = (n: any) => (n === null || n === undefined ? '–' : `${n}%`);
const cash = (n: any) => (n === null || n === undefined ? '–' : money(n));

function ChainApp() {
  const account = useAccount();
  const isManager = !!account?.isManager;
  const canEdit = !!account?.canEdit;
  const [tab, setTab] = useState<Tab>('dashboard');
  const [chain, setChain] = useState<any>(null);
  const [plans, setPlans] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [pushing, setPushing] = useState<any>(null);

  const load = async () => {
    try {
      const [list, overview] = await Promise.all([
        rpc('scheduler', 'hotel_chain_list', {}),
        rpc('scheduler', 'hotel_overview', { p_from: today(), p_days: 1 })
      ]);
      setChain(list);
      setPlans(overview.rate_plans || []);
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const properties: any[] = chain?.properties || [];

  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <div>
          <h1>Hotel chain</h1>
          <p className="muted">Run several hotels from one place: how full each one is, what it earns per room, rates set once and sent to each property, and one profile per guest wherever they stay. <Link href="/dashboard/scheduler/chain-tools">Central bookings, groups, seasonal prices, loyalty and property profit</Link>.</p>
        </div>
        {isManager && <button className="primary" onClick={() => setEditing({})}><Icon name="plus" size={16} /> Add a property</button>}
      </div>
      <ErrorNotice title={chain ? undefined : 'Could not load the chain'} message={error} onRetry={() => { setError(''); load(); }} />

      {chain && chain.unplaced_rooms > 0 && isManager && (
        <section className={sc.attention} aria-labelledby="chain-attention">
          <h2 id="chain-attention"><Icon name="warn" size={16} />Needs attention</h2>
          <p><span className={sc.num}>{chain.unplaced_rooms}</span> {chain.unplaced_rooms === 1 ? "room isn't" : "rooms aren't"} in a property, so {chain.unplaced_rooms === 1 ? "it isn't" : "they aren't"} counted per hotel. <Link href="/dashboard/scheduler/hotel">Place them on the Hotel page</Link>.</p>
        </section>
      )}

      <div className={sc.phoneTargets}>
        <Segmented label="Chain section" value={tab} onChange={setTab} options={[
          { value: 'dashboard', label: 'Dashboard' }, { value: 'properties', label: `Properties (${properties.length})` },
          { value: 'rates', label: 'Central rates' }, { value: 'guests', label: 'Guests' }
        ]} />
      </div>

      {!chain ? (error ? null : <div role="status" aria-label="Loading the chain"><SkeletonStats count={4} /><SkeletonTable rows={4} columns={6} /></div>)
        : properties.length === 0 && tab !== 'guests' ? (
          <EmptyState icon="scheduler" title="Add your first property"
            line="A property is one hotel in your group. Add each one, then place its rooms in it on the Hotel page. A single hotel doesn't need this; everything keeps working without properties."
            action={isManager ? { label: 'Add a property', onClick: () => setEditing({}) } : undefined} />
        ) : tab === 'dashboard' ? <Dashboard />
        : tab === 'properties' ? <Properties chain={chain} isManager={isManager} onEdit={setEditing} />
        : tab === 'rates' ? <Rates plans={plans} chain={chain} isManager={isManager} onPush={setPushing} />
        : <Guests canEdit={canEdit} />}

      {editing && <PropertyForm property={editing} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
      {pushing && <PushForm plan={pushing} chain={chain} onClose={() => setPushing(null)} onSaved={() => { setPushing(null); load(); }} />}
    </div>
  );
}

function Dashboard() {
  const [from, setFrom] = useState(addDays(today(), -29));
  const [to, setTo] = useState(addDays(today(), 1));
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tries, setTries] = useState(0);
  const [period, setPeriod] = useState<'past' | 'next' | 'custom'>('past');
  useEffect(() => {
    rpc('scheduler', 'hotel_chain_dashboard', { p_from: from, p_to: to })
      .then((d) => { setData(d); setError(''); })
      .catch((err) => setError(err.message));
  }, [from, to, tries]);
  const total = data?.total || {};
  const pick = (v: 'past' | 'next' | 'custom') => {
    setPeriod(v);
    if (v === 'past') { setFrom(addDays(today(), -29)); setTo(addDays(today(), 1)); }
    if (v === 'next') { setFrom(today()); setTo(addDays(today(), 30)); }
  };
  const behind = (data?.properties || []).filter((p: any) => p.occupancy !== null && p.occupancy !== undefined && Number(p.occupancy) < 50 && Number(p.rooms) > 0);
  return (
    <>
      <div className={`card ${sc.phoneTargets}`} style={{ display: 'flex', gap: 12, alignItems: 'end', flexWrap: 'wrap' }}>
        <Segmented label="Nights" value={period} onChange={pick} options={[{ value: 'past', label: 'Last 30 nights' }, { value: 'next', label: 'Next 30 nights' }, { value: 'custom', label: 'Custom' }]} />
        {period === 'custom' && <>
          <label>From<input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
          <label>Up to (not including)<input type="date" value={to} min={addDays(from, 1)} onChange={(e) => setTo(e.target.value)} /></label>
        </>}
      </div>
      <ErrorNotice message={error} onRetry={() => { setError(''); setTries((n) => n + 1); }} />
      {!data ? (error ? null : <div role="status" aria-label="Loading dashboard"><SkeletonStats count={4} /></div>) : (
        <>
          {behind.length > 0 && (
            <section className={sc.attention} aria-labelledby="chain-behind">
              <h2 id="chain-behind"><Icon name="warn" size={16} />Behind</h2>
              <p>{behind.map((p: any) => `${p.name} (${pct(p.occupancy)})`).join(', ')} {behind.length === 1 ? 'is' : 'are'} under 50% full for these nights. Consider a seasonal price or a channel push.</p>
            </section>
          )}
          <p className={sc.headline} aria-live="polite">The chain is <span className={sc.num}>{pct(total.occupancy)}</span> full, earning <span className={sc.num}>{cash(total.revpar)}</span> per room.</p>
          <div className="stats">
            <Stat label="Occupancy" value={<span className={sc.num}>{pct(total.occupancy)}</span>} note={`${total.sold_nights || 0} of ${total.available_nights || 0} room nights sold`} />
            <Stat label="ADR" value={<span className={sc.num}>{cash(total.adr)}</span>} note="Average price per room sold" />
            <Stat label="RevPAR" value={<span className={sc.num}>{cash(total.revpar)}</span>} note="Room income per room you have" />
            <Stat label="Room income" value={<span className={sc.num}>{money(total.room_revenue || 0)}</span>} note={`${total.in_house || 0} guests in house now`} />
          </div>
          <div className="card stack">
            <h2>By property</h2>
            {data.properties.length > 0 && (
              <CompareBars rows={data.properties.map((p: any) => ({ label: p.name, pct: Number(p.occupancy || 0), tone: Number(p.occupancy || 0) < 50 ? 'warn' : 'good' }))}
                note="Occupancy per property. Every number is also in the table below." />
            )}
            <div className="table-wrap"><table>
              <thead><tr><th>Property</th><th className={sc.hidePhone} style={{ textAlign: 'right' }}>Rooms</th><th className={sc.hidePhone} style={{ textAlign: 'right' }}>Nights sold</th><th style={{ textAlign: 'right' }}>Occupancy</th><th className={sc.hidePhone} style={{ textAlign: 'right' }}>ADR</th><th style={{ textAlign: 'right' }}>RevPAR</th><th className={sc.hidePhone} style={{ textAlign: 'right' }}>Room income</th></tr></thead>
              <tbody>
                {data.properties.map((p: any) => (
                  <tr key={p.property_id || 'none'}>
                    <td><strong>{p.name}</strong>{p.city && <span className="muted"> · {p.city}</span>}</td>
                    <td className={`${sc.hidePhone} ${sc.num}`} style={{ textAlign: 'right' }}>{p.rooms}</td>
                    <td className={`${sc.hidePhone} ${sc.num}`} style={{ textAlign: 'right' }}>{p.sold_nights} / {p.available_nights}</td>
                    <td className={sc.num} style={{ textAlign: 'right' }}>{pct(p.occupancy)}</td>
                    <td className={`${sc.hidePhone} ${sc.num}`} style={{ textAlign: 'right' }}>{cash(p.adr)}</td>
                    <td className={sc.num} style={{ textAlign: 'right' }}>{cash(p.revpar)}</td>
                    <td className={`${sc.hidePhone} ${sc.num}`} style={{ textAlign: 'right' }}>{money(p.room_revenue)}</td>
                  </tr>
                ))}
                <tr style={{ fontWeight: 600 }}>
                  <td>Whole chain</td>
                  <td className={`${sc.hidePhone} ${sc.num}`} style={{ textAlign: 'right' }}>{total.rooms || 0}</td>
                  <td className={`${sc.hidePhone} ${sc.num}`} style={{ textAlign: 'right' }}>{total.sold_nights || 0} / {total.available_nights || 0}</td>
                  <td className={sc.num} style={{ textAlign: 'right' }}>{pct(total.occupancy)}</td>
                  <td className={`${sc.hidePhone} ${sc.num}`} style={{ textAlign: 'right' }}>{cash(total.adr)}</td>
                  <td className={sc.num} style={{ textAlign: 'right' }}>{cash(total.revpar)}</td>
                  <td className={`${sc.hidePhone} ${sc.num}`} style={{ textAlign: 'right' }}>{money(total.room_revenue || 0)}</td>
                </tr>
              </tbody>
            </table></div>
            <p className="muted" style={{ fontSize: 13 }}>Counts booked, in-house and checked-out stays at their agreed nightly price, for nights from {dayLabel(data.from)} up to {dayLabel(data.to)}. Rooms out of service aren't counted as available.</p>
          </div>
        </>
      )}
    </>
  );
}

function Properties({ chain, isManager, onEdit }: { chain: any; isManager: boolean; onEdit: (p: any) => void }) {
  return (
    <div className="card stack">
      {chain.unplaced_rooms > 0 && (
        <p className="muted">{chain.unplaced_rooms} room{chain.unplaced_rooms === 1 ? ' isn\'t' : 's aren\'t'} in a property yet. Open <Link href="/dashboard/scheduler/hotel">Hotel, Rooms and rates</Link> and edit each room to place it.</p>
      )}
      <div className="table-wrap"><table>
        <thead><tr><th className={sc.hidePhone}>Code</th><th>Property</th><th className={sc.hidePhone}>City</th><th className={sc.hidePhone}>Phone</th><th style={{ textAlign: 'right' }}>Rooms</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
        <tbody>
          {chain.properties.map((p: any) => (
            <tr key={p.id}>
              <td className={sc.hidePhone}>{p.code}</td><td><strong>{p.name}</strong></td><td className={sc.hidePhone}>{p.city || ''}</td><td className={sc.hidePhone}>{p.phone || ''}</td>
              <td className={sc.num} style={{ textAlign: 'right' }}>{p.rooms}</td>
              <td><span className={`badge ${p.is_active ? 'active' : 'inactive'}`}>{p.is_active ? 'Open' : 'Closed'}</span></td>
              <td style={{ textAlign: 'right' }}>{isManager && <button className="small" aria-label={`Edit ${p.name}`} onClick={() => onEdit(p)}>Edit</button>}</td>
            </tr>
          ))}
        </tbody>
      </table></div>
    </div>
  );
}

function Rates({ plans, chain, isManager, onPush }: { plans: any[]; chain: any; isManager: boolean; onPush: (p: any) => void }) {
  const central = plans.filter((p) => !p.property_id);
  const props: any[] = chain.properties;
  const pushed = (plan: string, prop: string) => chain.property_rates.find((r: any) => r.rate_plan_id === plan && r.property_id === prop);
  return (
    <div className="card stack">
      <p className="muted">Central rates are set once and sold at every property. Push one to set a property's own price for it, or to stop a property selling it. Add or change central rates on the Hotel page (choose "All properties").</p>
      {central.length === 0 ? <EmptyState compact icon="money" title="No central rates yet" line='Add one on the Hotel page, choosing "All properties".' action={{ label: 'Go to Hotel', href: '/dashboard/scheduler/hotel' }} /> : (
        <div className="table-wrap" role="region" tabIndex={0} aria-label="Central rates by property"><table>
          <thead><tr><th>Rate</th><th>Room type</th><th style={{ textAlign: 'right' }}>Central price</th>{props.map((p) => <th key={p.id} style={{ textAlign: 'right' }}>{p.code}</th>)}<th /></tr></thead>
          <tbody>
            {central.map((plan) => (
              <tr key={plan.id} style={{ opacity: plan.is_active ? 1 : 0.6 }}>
                <td>{plan.name}</td><td>{plan.room_type}</td><td style={{ textAlign: 'right' }}>{money(plan.nightly_rate)}</td>
                {props.map((p) => {
                  const r = pushed(plan.id, p.id);
                  return <td key={p.id} style={{ textAlign: 'right' }}>{!r ? <span className="muted">{money(plan.nightly_rate)}</span> : r.is_active ? money(r.nightly_rate) : <span className="muted">Not sold</span>}</td>;
                })}
                <td style={{ textAlign: 'right' }}>{isManager && <button className="small" aria-label={`Push ${plan.name} to properties`} onClick={() => onPush(plan)}>Push to properties</button>}</td>
              </tr>
            ))}
          </tbody>
        </table></div>
      )}
    </div>
  );
}

function Guests({ canEdit }: { canEdit: boolean }) {
  const [search, setSearch] = useState('');
  const [list, setList] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<string | null>(null);
  const [vip, setVip] = useState<'all' | 'vip'>('all');
  const shown = (list || []).filter((g) => vip === 'all' || g.is_vip);
  const load = (q: string) => rpc<any[]>('scheduler', 'hotel_guests_list', { p_search: q || null })
    .then((l) => { setList(l); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { const t = setTimeout(() => load(search), 250); return () => clearTimeout(t); }, [search]);
  return (
    <div className="card stack">
      <div className={`${sc.searchRow} ${sc.phoneTargets}`} role="search">
        <input type="search" aria-label="Search guests by name, email or phone" placeholder="Search by name, email or phone" value={search} onChange={(e) => setSearch(e.target.value)} />
        <Segmented label="Guests" value={vip} onChange={setVip} options={[{ value: 'all', label: `All (${list?.length ?? 0})` }, { value: 'vip', label: `VIP (${(list || []).filter((g) => g.is_vip).length})` }]} />
        {(search || vip !== 'all') && <button type="button" className="link" onClick={() => { setSearch(''); setVip('all'); }}>Clear filters</button>}
      </div>
      <ErrorNotice message={error} onRetry={() => load(search)} />
      <p className="sr-only" role="status" aria-live="polite">{list ? `${shown.length} ${shown.length === 1 ? 'guest' : 'guests'} shown` : ''}</p>
      {!list ? (error ? null : <div role="status" aria-label="Loading guests"><SkeletonTable rows={5} columns={5} /></div>) : (
        <div className="table-wrap"><table>
          <thead><tr><th>Guest</th><th className={sc.hidePhone}>Contact</th><th style={{ textAlign: 'right' }}>Stays</th><th className={sc.hidePhone} style={{ textAlign: 'right' }}>Nights</th><th style={{ textAlign: 'right' }}>Spent</th><th className={sc.hidePhone} style={{ textAlign: 'right' }}>Properties</th><th className={sc.hidePhone}>Last stay</th></tr></thead>
          <tbody>
            {shown.map((g) => (
              <tr key={g.id}>
                <td><button type="button" className="link" onClick={() => setOpen(g.id)}>{g.name}</button>{g.is_vip && <span className="badge active" style={{ marginLeft: 6 }}>VIP</span>}</td>
                <td className={`muted ${sc.hidePhone}`}>{[g.email, g.phone].filter(Boolean).join(' · ')}</td>
                <td className={sc.num} style={{ textAlign: 'right' }}>{g.stays}</td><td className={`${sc.hidePhone} ${sc.num}`} style={{ textAlign: 'right' }}>{g.nights}</td>
                <td className={sc.num} style={{ textAlign: 'right' }}>{money(g.spend)}</td><td className={`${sc.hidePhone} ${sc.num}`} style={{ textAlign: 'right' }}>{g.properties}</td>
                <td className={sc.hidePhone}>{g.last_stay ? dayLabel(g.last_stay) : ''}</td>
              </tr>
            ))}
            {shown.length === 0 && <tr><td colSpan={7}>{search || vip !== 'all'
              ? <EmptyState compact icon="search" title="No guests match" action={{ label: 'Clear filters', onClick: () => { setSearch(''); setVip('all'); } }} />
              : <EmptyState compact icon="contact" title="No guests yet" line="Every stay you book adds or finds its guest here." />}</td></tr>}
          </tbody>
        </table></div>
      )}
      {open && <GuestProfile id={open} canEdit={canEdit} onClose={() => setOpen(null)} onSaved={() => load(search)} />}
    </div>
  );
}

function GuestProfile({ id, canEdit, onClose, onSaved }: { id: string; canEdit: boolean; onClose: () => void; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [data, setData] = useState<any>(null);
  const [form, setForm] = useState<any>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    rpc('scheduler', 'hotel_guest_profile', { p_guest: id }).then((d) => {
      setData(d);
      const g = d.guest;
      setForm({ name: g.name, email: g.email || '', phone: g.phone || '', is_vip: g.is_vip, preferences: g.preferences || '', notes: g.notes || '' });
    }).catch((err) => setError(err.message));
  }, [id]);
  const set = (key: string, value: any) => setForm((f: any) => ({ ...f, [key]: value }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('scheduler', 'hotel_save_guest', { p_guest: id, p_data: form });
        toast.success('Guest profile saved', { detail: 'Every property sees the change' });
        onSaved();
        onClose();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={data?.guest?.name || 'Guest'} onClose={onClose}>
      {!data || !form ? (error ? <p className="error" role="alert">{error}</p> : <div role="status" aria-label="Loading guest"><SkeletonTable rows={3} columns={3} /></div>) : (
        <form onSubmit={submit} className="stack">
          <div className="form-grid">
            <label>Name<input required maxLength={200} disabled={!canEdit} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
            <label>Email<input type="email" maxLength={254} disabled={!canEdit} value={form.email} onChange={(e) => set('email', e.target.value)} /></label>
            <label>Phone<input maxLength={40} disabled={!canEdit} value={form.phone} onChange={(e) => set('phone', e.target.value)} /></label>
            <label className="check"><input type="checkbox" disabled={!canEdit} checked={form.is_vip} onChange={(e) => set('is_vip', e.target.checked)} /> VIP guest</label>
          </div>
          <label>Preferences<textarea rows={2} maxLength={2000} disabled={!canEdit} value={form.preferences} onChange={(e) => set('preferences', e.target.value)} placeholder="High floor, feather-free pillows" /></label>
          <label>Notes for staff<textarea rows={2} maxLength={2000} disabled={!canEdit} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
          <h3>Stays at every property</h3>
          <div className="table-wrap"><table>
            <thead><tr><th>#</th><th>Property</th><th className={sc.hidePhone}>Room</th><th>Arrive</th><th className={sc.hidePhone}>Leave</th><th className={sc.hidePhone} style={{ textAlign: 'right' }}>Rate</th></tr></thead>
            <tbody>
              {data.stays.map((s: any) => (
                <tr key={s.id}>
                  <td><Link href={`/dashboard/scheduler/folio?id=${s.id}`}>{s.number}</Link></td>
                  <td>{s.property || <span className="muted">Not in a property</span>}</td>
                  <td className={sc.hidePhone}>{s.room_number || s.room_type}</td><td>{dayLabel(s.check_in)}</td><td className={sc.hidePhone}>{dayLabel(s.check_out)}</td>
                  <td className={`${sc.hidePhone} ${sc.num}`} style={{ textAlign: 'right' }}>{money(s.nightly_rate)}</td>
                </tr>
              ))}
            </tbody>
          </table></div>
          {error && <p className="error" role="alert">{error}</p>}
          <div className="form-actions">
            {canEdit && <button disabled={busy} aria-busy={busy} className="primary">{busy ? 'Saving…' : 'Save'}</button>}
            <button type="button" onClick={onClose}>Close</button>
          </div>
        </form>
      )}
    </Modal>
  );
}

function PropertyForm({ property, onClose, onSaved }: { property: any; onClose: () => void; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  const [form, setForm] = useState<any>({ code: property.code || '', name: property.name || '', city: property.city || '', address: property.address || '', phone: property.phone || '', is_active: property.is_active ?? true });
  const set = (key: string, value: any) => setForm((f: any) => ({ ...f, [key]: value }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('scheduler', 'hotel_save_property', { p_id: property.id || null, p_data: form });
        toast.success(property.id ? 'Property saved' : `${form.name} added`, { detail: property.id ? undefined : 'Now place its rooms in it on the Hotel page' });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={property.id ? `Edit ${property.name}` : 'Add a property'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={120} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="Harbour View Hotel" /></label>
          <label>Short code<input required maxLength={10} value={form.code} onChange={(e) => set('code', e.target.value)} placeholder="HVH" /></label>
          <label>City<input maxLength={80} value={form.city} onChange={(e) => set('city', e.target.value)} /></label>
          <label>Phone<input maxLength={40} value={form.phone} onChange={(e) => set('phone', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Address<input maxLength={300} value={form.address} onChange={(e) => set('address', e.target.value)} /></label>
        </div>
        {property.id && <label className="check" style={{ marginTop: 12 }}><input type="checkbox" checked={form.is_active} onChange={(e) => set('is_active', e.target.checked)} /> Open and taking bookings</label>}
        {error && <p className="error" role="alert">{error}</p>}
        <div className="form-actions"><button disabled={busy} aria-busy={busy} className="primary">{busy ? 'Saving…' : 'Save'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function PushForm({ plan, chain, onClose, onSaved }: { plan: any; chain: any; onClose: () => void; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  const [chosen, setChosen] = useState<string[]>(chain.properties.filter((p: any) => p.is_active).map((p: any) => p.id));
  const [rate, setRate] = useState('');
  const [active, setActive] = useState(true);
  const toggle = (id: string) => setChosen((c) => (c.includes(id) ? c.filter((x) => x !== id) : [...c, id]));
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (!active && !(await confirmDialog(`Stop selling ${plan.name} at ${chosen.length} ${chosen.length === 1 ? 'property' : 'properties'}?`))) return;
    run(async () => {
      try {
        const out = await rpc('scheduler', 'hotel_push_rate', { p_plan: plan.id, p_properties: chosen, p_rate: rate === '' ? null : Number(rate), p_active: active });
        toast.success(`${out.plan} sent to ${out.pushed} propert${out.pushed === 1 ? 'y' : 'ies'}`);
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Push ${plan.name} (${plan.room_type})`} onClose={onClose}>
      <form onSubmit={submit} className="stack">
        <fieldset className="stack" style={{ border: 0, padding: 0 }}>
          <legend className="muted">Properties</legend>
          {chain.properties.map((p: any) => (
            <label key={p.id} className="check"><input type="checkbox" checked={chosen.includes(p.id)} onChange={() => toggle(p.id)} /> {p.name}</label>
          ))}
        </fieldset>
        <label>Price per night at these properties<input type="number" min="0" step="0.01" value={rate} onChange={(e) => setRate(e.target.value)} placeholder={`Central price, ${money(plan.nightly_rate)}`} /></label>
        <label className="check"><input type="checkbox" checked={active} onChange={(e) => setActive(e.target.checked)} /> Sell this rate at these properties (untick to stop it)</label>
        <p className="muted">New bookings use the pushed price. Stays already booked keep the price they were booked at.</p>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="form-actions"><button disabled={busy || chosen.length === 0} aria-busy={busy} className="primary">{busy ? 'Pushing…' : `Push to ${chosen.length} ${chosen.length === 1 ? 'property' : 'properties'}`}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

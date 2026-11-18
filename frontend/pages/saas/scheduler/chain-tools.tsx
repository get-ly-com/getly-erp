import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import Link from 'next/link';
import AppShell, { useAccount } from '@/components/AppShell';
import { act, Field, Table, Tabs, useRpc } from '@/components/IndustryTools';
import Modal from '@/components/Modal';
import SchedulerNav, { addDays } from '@/components/SchedulerNav';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

// Hotel chain tools: central bookings across all properties, groups and blocks, seasonal and yield pricing,
// loyalty, moving stays between properties, channels per property, and profit and loss per property.
export default function ChainTools() {
  return <AppShell><Tools /></AppShell>;
}

type Tab = 'book' | 'groups' | 'pricing' | 'loyalty' | 'moves' | 'channels' | 'pnl';
const TABS: [Tab, string][] = [['book', 'Central bookings'], ['groups', 'Groups'], ['pricing', 'Seasons and yield'], ['loyalty', 'Loyalty'],
  ['moves', 'Move a stay'], ['channels', 'Channels per property'], ['pnl', 'Property profit']];
const DAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

function Tools() {
  const [tab, setTab] = useState<Tab>('book');
  const router = useRouter();
  useEffect(() => { const q = router.query.tab as Tab; if (TABS.some(([k]) => k === q)) setTab(q); }, [router.query.tab]);
  const pricing = useRpc('scheduler', 'hotel_pricing');
  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <div>
          <h1>Hotel chain tools</h1>
          <p className="muted">Book any property from one screen, hold rooms for groups, price by season and demand, reward repeat guests and see what each hotel earns. Properties and rooms are set up on <Link href="/saas/scheduler/chain">Hotel chain</Link>.</p>
        </div>
      </div>
      <Tabs tabs={TABS} value={tab} onChange={setTab} label="Hotel chain tools" />
      {!pricing.data ? <SkeletonTable rows={4} columns={5} /> : (
        <>
          {tab === 'book' && <Book setup={pricing.data} />}
          {tab === 'groups' && <Groups setup={pricing.data} />}
          {tab === 'pricing' && <Pricing setup={pricing.data} reload={pricing.reload} />}
          {tab === 'loyalty' && <Loyalty />}
          {tab === 'moves' && <Moves setup={pricing.data} />}
          {tab === 'channels' && <Channels setup={pricing.data} />}
          {tab === 'pnl' && <Pnl reloadSetup={pricing.reload} />}
        </>
      )}
    </div>
  );
}

// ---------- Central reservations ----------
function Book({ setup }: { setup: any }) {
  const [q, setQ] = useState({ check_in: today(), check_out: addDays(today(), 1), room_type: '', city: '' });
  const [res, setRes] = useState<any>(null);
  const [booking, setBooking] = useState<any>(null);
  const { busy, run } = useSubmit();
  const search = (e?: FormEvent) => run(async () => {
    e?.preventDefault();
    const r = await act('scheduler', 'hotel_cro_search', { p_in: q.check_in, p_out: q.check_out, p_room_type: q.room_type || null, p_city: q.city || null });
    if (r) setRes(r);
  });
  return (
    <div className="stack">
      <form className="card form-grid" onSubmit={search}>
        <Field label="Arrival"><input type="date" value={q.check_in} onChange={(e) => setQ({ ...q, check_in: e.target.value })} required /></Field>
        <Field label="Departure"><input type="date" value={q.check_out} onChange={(e) => setQ({ ...q, check_out: e.target.value })} required /></Field>
        <Field label="Room type"><select value={q.room_type} onChange={(e) => setQ({ ...q, room_type: e.target.value })}><option value="">Any</option>{(setup.room_types || []).map((t: string) => <option key={t}>{t}</option>)}</select></Field>
        <Field label="City (optional)"><input value={q.city} onChange={(e) => setQ({ ...q, city: e.target.value })} /></Field>
        <div><button className="primary" disabled={busy}>Search all properties</button></div>
      </form>
      {res && (
        <Table empty="No rooms of that type at any property." rows={res.results} columns={[
          { label: 'Property', render: (r) => <><strong>{r.property}</strong>{r.city && <span className="muted"> · {r.city}</span>}</> },
          { label: 'Room type', render: (r) => r.room_type },
          { label: 'Rooms free', render: (r) => (r.free > 0 ? r.free : <span className="badge danger">Full</span>), right: true },
          { label: `Best price for ${res.nights} night${res.nights === 1 ? '' : 's'}`, render: (r) => (r.best ? <>{money(r.best.total)} <span className="muted small">({r.best.plan}, about {money(r.best.average)} a night)</span></> : <span className="muted">No rate</span>), right: true },
          { label: '', render: (r) => r.free > 0 && <button onClick={() => setBooking({ ...r, check_in: res.check_in, check_out: res.check_out })}>Book</button> }
        ]} />
      )}
      {booking && <BookForm option={booking} onClose={() => setBooking(null)} onDone={() => { setBooking(null); search(); }} />}
    </div>
  );
}

function BookForm({ option, onClose, onDone }: { option: any; onClose: () => void; onDone: () => void }) {
  const [f, setF] = useState<any>({ guest_name: '', guest_email: '', guest_phone: '', adults: 1, rate_plan_id: option.best?.rate_plan_id || '' });
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => run(async () => {
    e.preventDefault();
    const r = await act('scheduler', 'hotel_cro_book', { p_property: option.property_id, p_data: { ...f, room_type: option.room_type, check_in: option.check_in, check_out: option.check_out } }, 'Booked');
    if (r) onDone();
  });
  return (
    <Modal title={`Book ${option.room_type} at ${option.property}`} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <p className="muted">{formatDate(option.check_in)} to {formatDate(option.check_out)}. The price is worked out night by night from seasons, weekdays and how full the hotel is.</p>
        <Field label="Guest name"><input value={f.guest_name} onChange={(e) => setF({ ...f, guest_name: e.target.value })} required /></Field>
        <Field label="Email"><input type="email" value={f.guest_email} onChange={(e) => setF({ ...f, guest_email: e.target.value })} /></Field>
        <Field label="Phone"><input value={f.guest_phone} onChange={(e) => setF({ ...f, guest_phone: e.target.value })} /></Field>
        <Field label="Adults"><input type="number" min={1} max={50} value={f.adults} onChange={(e) => setF({ ...f, adults: e.target.value })} /></Field>
        <Field label="Rate"><select value={f.rate_plan_id} onChange={(e) => setF({ ...f, rate_plan_id: e.target.value })}>{(option.plans || []).map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></Field>
        <div className="actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Book the stay</button></div>
      </form>
    </Modal>
  );
}

// ---------- Groups ----------
function Groups({ setup }: { setup: any }) {
  const groups = useRpc<any[]>('scheduler', 'hotel_groups_list');
  const [editing, setEditing] = useState<any>(null);
  const [pickup, setPickup] = useState<any>(null);
  const { busy, run } = useSubmit();
  const status = (g: any, s: string) => run(async () => {
    if (!window.confirm(s === 'released' ? `Release the rooms held for ${g.name}? Rooms not yet named go back on sale.` : `Cancel ${g.name}? Rooms not yet named go back on sale.`)) return;
    if (await act('scheduler', 'hotel_group_set_status', { p_group: g.id, p_status: s }, 'Done') !== undefined) groups.reload();
  });
  return (
    <div className="stack">
      <div><button className="primary" onClick={() => setEditing({ blocks: [{ property_id: setup.properties[0]?.id || '', room_type: setup.room_types[0] || '', check_in: today(), check_out: addDays(today(), 2), rooms: 5, nightly_rate: '' }] })}>New group</button></div>
      {!groups.data ? <SkeletonTable rows={3} columns={4} /> : groups.data.length === 0 ? <div className="card"><p className="muted">No groups yet. A group holds a number of rooms at one or more properties for a wedding, a conference or a tour, until a release date.</p></div> : groups.data.map((g: any) => (
        <div className="card stack" key={g.id}>
          <div style={{ display: 'flex', justifyContent: 'space-between', flexWrap: 'wrap', gap: 8 }}>
            <div><h3 style={{ margin: 0 }}>{g.name}</h3><span className="muted small">{g.contact_name || ''} {g.release_on ? `· held until ${formatDate(g.release_on)}` : ''} {g.released ? '· released' : ''}</span></div>
            {!g.released && <div style={{ display: 'flex', gap: 8 }}><button disabled={busy} onClick={() => status(g, 'released')}>Release rooms</button><button disabled={busy} onClick={() => status(g, 'cancelled')}>Cancel group</button></div>}
          </div>
          <Table empty="No blocks" rows={g.blocks} columns={[
            { label: 'Property', render: (b) => b.property },
            { label: 'Room type', render: (b) => b.room_type },
            { label: 'Dates', render: (b) => `${formatDate(b.check_in)} to ${formatDate(b.check_out)}` },
            { label: 'Named', render: (b) => `${b.picked_up} of ${b.rooms}`, right: true },
            { label: 'Group price', render: (b) => money(b.nightly_rate), right: true },
            { label: '', render: (b) => !g.released && b.picked_up < b.rooms && <button onClick={() => setPickup(b)}>Add a guest</button> }
          ]} />
        </div>
      ))}
      {editing && <GroupForm setup={setup} group={editing} onClose={() => setEditing(null)} onDone={() => { setEditing(null); groups.reload(); }} />}
      {pickup && <PickupForm block={pickup} onClose={() => setPickup(null)} onDone={() => { setPickup(null); groups.reload(); }} />}
    </div>
  );
}

function GroupForm({ setup, group, onClose, onDone }: { setup: any; group: any; onClose: () => void; onDone: () => void }) {
  const [f, setF] = useState<any>({ name: '', contact_name: '', contact_email: '', contact_phone: '', release_on: '', notes: '', ...group });
  const { busy, run } = useSubmit();
  const setBlock = (i: number, k: string, v: any) => setF({ ...f, blocks: f.blocks.map((b: any, j: number) => (j === i ? { ...b, [k]: v } : b)) });
  const save = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('scheduler', 'hotel_group_save', { p_id: null, p_data: f }, 'Group saved and rooms held')) onDone();
  });
  return (
    <Modal title="New group" onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <Field label="Group name"><input value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} required /></Field>
        <Field label="Contact name"><input value={f.contact_name} onChange={(e) => setF({ ...f, contact_name: e.target.value })} /></Field>
        <Field label="Contact email"><input type="email" value={f.contact_email} onChange={(e) => setF({ ...f, contact_email: e.target.value })} /></Field>
        <Field label="Release unnamed rooms after"><input type="date" value={f.release_on} onChange={(e) => setF({ ...f, release_on: e.target.value })} /></Field>
        <h4>Rooms to hold</h4>
        {f.blocks.map((b: any, i: number) => (
          <div className="form-grid card" key={i}>
            <Field label="Property"><select value={b.property_id} onChange={(e) => setBlock(i, 'property_id', e.target.value)}>{setup.properties.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></Field>
            <Field label="Room type"><select value={b.room_type} onChange={(e) => setBlock(i, 'room_type', e.target.value)}>{setup.room_types.map((t: string) => <option key={t}>{t}</option>)}</select></Field>
            <Field label="Arrival"><input type="date" value={b.check_in} onChange={(e) => setBlock(i, 'check_in', e.target.value)} /></Field>
            <Field label="Departure"><input type="date" value={b.check_out} onChange={(e) => setBlock(i, 'check_out', e.target.value)} /></Field>
            <Field label="Rooms"><input type="number" min={1} value={b.rooms} onChange={(e) => setBlock(i, 'rooms', e.target.value)} /></Field>
            <Field label="Group price a night (blank: best rate)"><input type="number" min={0} step="0.01" value={b.nightly_rate} onChange={(e) => setBlock(i, 'nightly_rate', e.target.value)} /></Field>
          </div>
        ))}
        <div><button type="button" onClick={() => setF({ ...f, blocks: [...f.blocks, { ...f.blocks[f.blocks.length - 1] }] })}>Add rooms at another property</button></div>
        <div className="actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Hold the rooms</button></div>
      </form>
    </Modal>
  );
}

function PickupForm({ block, onClose, onDone }: { block: any; onClose: () => void; onDone: () => void }) {
  const [f, setF] = useState({ guest_name: '', guest_email: '', guest_phone: '' });
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('scheduler', 'hotel_group_pickup', { p_block: block.id, p_guest: f }, 'Guest booked into the group')) onDone();
  });
  return (
    <Modal title={`Add a guest at ${block.property}`} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <Field label="Guest name"><input value={f.guest_name} onChange={(e) => setF({ ...f, guest_name: e.target.value })} required /></Field>
        <Field label="Email"><input type="email" value={f.guest_email} onChange={(e) => setF({ ...f, guest_email: e.target.value })} /></Field>
        <Field label="Phone"><input value={f.guest_phone} onChange={(e) => setF({ ...f, guest_phone: e.target.value })} /></Field>
        <div className="actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Book</button></div>
      </form>
    </Modal>
  );
}

// ---------- Seasons, weekdays and yield ----------
function Pricing({ setup, reload }: { setup: any; reload: () => void }) {
  const isManager = !!useAccount()?.isManager;
  const [rule, setRule] = useState<any>(null);
  const [y, setY] = useState<any>(null);
  const [quote, setQuote] = useState<any>({ plan: setup.plans[0]?.id || '', property: setup.properties[0]?.id || '', check_in: today(), check_out: addDays(today(), 3) });
  const [result, setResult] = useState<any>(null);
  const { busy, run } = useSubmit();
  const remove = (kind: string, id: string) => run(async () => {
    if (!window.confirm('Remove this rule?')) return;
    if (await act('scheduler', 'hotel_remove_price_rule', { p_kind: kind, p_id: id }, 'Removed') !== undefined) reload();
  });
  const check = () => run(async () => {
    const r = await act('scheduler', 'hotel_quote', { p_property: quote.property || null, p_plan: quote.plan, p_in: quote.check_in, p_out: quote.check_out });
    if (r) setResult(r);
  });
  const adj = (r: any) => (r.adjust === 'set' ? `Price is ${money(r.value)}` : r.adjust === 'amount' ? `${r.value >= 0 ? '+' : ''}${money(r.value)} a night` : `${r.value >= 0 ? '+' : ''}${r.value}%`);
  return (
    <div className="stack">
      <h3>Season and day-of-week rules</h3>
      <p className="muted">Rules change a rate's nightly price on the dates and days they cover, in priority order (lowest number first).</p>
      {isManager && <div><button className="primary" onClick={() => setRule({ adjust: 'pct', value: 10, priority: 100, weekdays: [] })}>New rule</button></div>}
      <Table empty="No rules yet. Prices are the rate's own price every night." rows={setup.rules} columns={[
        { label: 'Rule', render: (r) => <strong>{r.name}</strong> },
        { label: 'Applies to', render: (r) => `${r.plan || 'All rates'} · ${r.property || 'All properties'}` },
        { label: 'When', render: (r) => `${r.starts_on ? `${formatDate(r.starts_on)} to ${formatDate(r.ends_on)}` : 'All year'}${r.weekdays ? ` · ${r.weekdays.map((d: number) => DAYS[d - 1]).join(', ')}` : ''}` },
        { label: 'Change', render: adj },
        { label: '', render: (r) => isManager && <><button onClick={() => setRule({ ...r, weekdays: r.weekdays || [] })}>Edit</button> <button onClick={() => remove('rule', r.id)}>Remove</button></> }
      ]} />
      <h3>Yield: raise prices as a hotel fills</h3>
      {isManager && <div><button className="primary" onClick={() => setY({ occupancy_from: 80, adjust_pct: 15 })}>New yield rule</button></div>}
      <Table empty="No yield rules." rows={setup.yield} columns={[
        { label: 'When rooms of the type are at least', render: (r) => `${r.occupancy_from}% full` },
        { label: 'Change', render: (r) => `${r.adjust_pct >= 0 ? '+' : ''}${r.adjust_pct}%` },
        { label: 'Where', render: (r) => `${r.property || 'All properties'} · ${r.room_type || 'All room types'}` },
        { label: '', render: (r) => isManager && <><button onClick={() => setY(r)}>Edit</button> <button onClick={() => remove('yield', r.id)}>Remove</button></> }
      ]} />
      <h3>Check a price</h3>
      <div className="card form-grid">
        <Field label="Rate"><select value={quote.plan} onChange={(e) => setQuote({ ...quote, plan: e.target.value })}>{setup.plans.map((p: any) => <option key={p.id} value={p.id}>{p.name} ({p.room_type})</option>)}</select></Field>
        <Field label="Property"><select value={quote.property} onChange={(e) => setQuote({ ...quote, property: e.target.value })}>{setup.properties.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></Field>
        <Field label="Arrival"><input type="date" value={quote.check_in} onChange={(e) => setQuote({ ...quote, check_in: e.target.value })} /></Field>
        <Field label="Departure"><input type="date" value={quote.check_out} onChange={(e) => setQuote({ ...quote, check_out: e.target.value })} /></Field>
        <div><button disabled={busy || !quote.plan} onClick={check}>Show nightly prices</button></div>
      </div>
      {result && <div className="card"><p><strong>{money(result.total)}</strong> in total, about {money(result.average)} a night.</p><p className="muted small">{result.nights.map((n: any) => `${formatDate(n.night)}: ${money(n.price)}`).join(' · ')}</p></div>}
      {rule && <RuleForm setup={setup} rule={rule} onClose={() => setRule(null)} onDone={() => { setRule(null); reload(); }} />}
      {y && <YieldForm setup={setup} rule={y} onClose={() => setY(null)} onDone={() => { setY(null); reload(); }} />}
    </div>
  );
}

function RuleForm({ setup, rule, onClose, onDone }: { setup: any; rule: any; onClose: () => void; onDone: () => void }) {
  const [f, setF] = useState<any>({ name: '', rate_plan_id: '', property_id: '', starts_on: '', ends_on: '', ...rule });
  const { busy, run } = useSubmit();
  const toggle = (d: number) => setF({ ...f, weekdays: f.weekdays.includes(d) ? f.weekdays.filter((x: number) => x !== d) : [...f.weekdays, d] });
  const save = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('scheduler', 'hotel_save_rate_rule', { p_id: rule.id || null, p_data: f }, 'Rule saved')) onDone();
  });
  return (
    <Modal title={rule.id ? 'Edit rule' : 'New rule'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <Field label="Name"><input value={f.name} placeholder="Summer, Weekends, Festival week" onChange={(e) => setF({ ...f, name: e.target.value })} required /></Field>
        <Field label="Rate"><select value={f.rate_plan_id || ''} onChange={(e) => setF({ ...f, rate_plan_id: e.target.value })}><option value="">All rates</option>{setup.plans.map((p: any) => <option key={p.id} value={p.id}>{p.name} ({p.room_type})</option>)}</select></Field>
        <Field label="Property"><select value={f.property_id || ''} onChange={(e) => setF({ ...f, property_id: e.target.value })}><option value="">All properties</option>{setup.properties.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></Field>
        <Field label="From (blank: all year)"><input type="date" value={f.starts_on || ''} onChange={(e) => setF({ ...f, starts_on: e.target.value })} /></Field>
        <Field label="To"><input type="date" value={f.ends_on || ''} onChange={(e) => setF({ ...f, ends_on: e.target.value })} /></Field>
        <fieldset><legend>Days (none ticked: every day)</legend>{DAYS.map((d, i) => <label key={d} style={{ display: 'inline-flex', gap: 4, marginRight: 8 }}><input type="checkbox" checked={f.weekdays.includes(i + 1)} onChange={() => toggle(i + 1)} />{d}</label>)}</fieldset>
        <Field label="How the price changes"><select value={f.adjust} onChange={(e) => setF({ ...f, adjust: e.target.value })}><option value="pct">By a percentage</option><option value="amount">By an amount a night</option><option value="set">Set to a price</option></select></Field>
        <Field label={f.adjust === 'pct' ? 'Percentage (use minus for a discount)' : 'Amount'}><input type="number" step="0.01" value={f.value} onChange={(e) => setF({ ...f, value: e.target.value })} required /></Field>
        <Field label="Priority"><input type="number" value={f.priority} onChange={(e) => setF({ ...f, priority: e.target.value })} /></Field>
        <div className="actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
      </form>
    </Modal>
  );
}

function YieldForm({ setup, rule, onClose, onDone }: { setup: any; rule: any; onClose: () => void; onDone: () => void }) {
  const [f, setF] = useState<any>({ property_id: '', room_type: '', ...rule });
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('scheduler', 'hotel_save_yield_rule', { p_id: rule.id || null, p_data: f }, 'Yield rule saved')) onDone();
  });
  return (
    <Modal title="Yield rule" onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <Field label="When at least this full (%)"><input type="number" min={1} max={100} value={f.occupancy_from} onChange={(e) => setF({ ...f, occupancy_from: e.target.value })} required /></Field>
        <Field label="Change the price by (%)"><input type="number" step="0.1" value={f.adjust_pct} onChange={(e) => setF({ ...f, adjust_pct: e.target.value })} required /></Field>
        <Field label="Property"><select value={f.property_id || ''} onChange={(e) => setF({ ...f, property_id: e.target.value })}><option value="">All properties</option>{setup.properties.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></Field>
        <Field label="Room type"><select value={f.room_type || ''} onChange={(e) => setF({ ...f, room_type: e.target.value })}><option value="">All room types</option>{setup.room_types.map((t: string) => <option key={t}>{t}</option>)}</select></Field>
        <div className="actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
      </form>
    </Modal>
  );
}

// ---------- Loyalty ----------
function Loyalty() {
  const isManager = !!useAccount()?.isManager;
  const [search, setSearch] = useState('');
  const data = useRpc('scheduler', 'hotel_loyalty', { p_search: search || null }, [search]);
  const [settings, setSettings] = useState<any>(null);
  const [adjust, setAdjust] = useState<any>(null);
  const { busy, run } = useSubmit();
  const saveSettings = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('scheduler', 'hotel_loyalty_settings_save', { p_data: settings }, 'Loyalty settings saved') !== undefined) { setSettings(null); data.reload(); }
  });
  const saveAdjust = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('scheduler', 'hotel_loyalty_adjust', { p_guest: adjust.guest_id, p_points: Number(adjust.points), p_note: adjust.note }, 'Points updated') !== undefined) { setAdjust(null); data.reload(); }
  });
  const s = data.data?.settings;
  return (
    <div className="stack">
      {s && (
        <div className="card" style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
          <p style={{ margin: 0 }}>{s.is_active ? <>Guests earn <strong>{s.points_per_unit}</strong> point{Number(s.points_per_unit) === 1 ? '' : 's'} for each 1 they spend, at check-out. A point is worth {money(s.point_value)} off a future stay. Tiers: {s.tiers.map((t: any) => `${t.name} from ${t.min}`).join(', ')}.</> : 'Loyalty is off. Turn it on to give guests points at check-out.'}</p>
          {isManager && <button onClick={() => setSettings({ ...s, is_active: true })}>Settings</button>}
        </div>
      )}
      <p className="muted small">To use points, open a booking under Move a stay or on the Hotel page and choose Use points on the Members table below.</p>
      <input type="search" placeholder="Search guests" value={search} onChange={(e) => setSearch(e.target.value)} style={{ maxWidth: 320 }} />
      {!data.data ? <SkeletonTable rows={4} columns={5} /> : (
        <Table empty="No points earned yet." rows={data.data.members} columns={[
          { label: 'Guest', render: (m) => <><strong>{m.name}</strong>{m.email && <span className="muted"> · {m.email}</span>}</> },
          { label: 'Tier', render: (m) => <span className="badge">{m.tier}</span> },
          { label: 'Points to spend', render: (m) => m.balance, right: true },
          { label: 'Earned in total', render: (m) => m.lifetime, right: true },
          { label: '', render: (m) => isManager && <button onClick={() => setAdjust({ guest_id: m.guest_id, name: m.name, points: '', note: '' })}>Add or take off</button> }
        ]} />
      )}
      {settings && (
        <Modal title="Loyalty settings" onClose={() => setSettings(null)}>
          <form className="stack" onSubmit={saveSettings}>
            <label><input type="checkbox" checked={settings.is_active} onChange={(e) => setSettings({ ...settings, is_active: e.target.checked })} /> Loyalty is on</label>
            <Field label="Points for each 1 spent"><input type="number" step="0.01" min={0} value={settings.points_per_unit} onChange={(e) => setSettings({ ...settings, points_per_unit: e.target.value })} /></Field>
            <Field label="What one point is worth"><input type="number" step="0.0001" min={0} value={settings.point_value} onChange={(e) => setSettings({ ...settings, point_value: e.target.value })} /></Field>
            {settings.tiers.map((t: any, i: number) => (
              <div className="form-grid" key={i}>
                <Field label="Tier"><input value={t.name} onChange={(e) => setSettings({ ...settings, tiers: settings.tiers.map((x: any, j: number) => (j === i ? { ...x, name: e.target.value } : x)) })} /></Field>
                <Field label="From points earned"><input type="number" min={0} value={t.min} onChange={(e) => setSettings({ ...settings, tiers: settings.tiers.map((x: any, j: number) => (j === i ? { ...x, min: Number(e.target.value) } : x)) })} /></Field>
              </div>
            ))}
            <div className="actions"><button type="button" onClick={() => setSettings(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
      {adjust && (
        <Modal title={`Points for ${adjust.name}`} onClose={() => setAdjust(null)}>
          <form className="stack" onSubmit={saveAdjust}>
            <Field label="Points (minus to take off)"><input type="number" value={adjust.points} onChange={(e) => setAdjust({ ...adjust, points: e.target.value })} required /></Field>
            <Field label="Why"><input value={adjust.note} onChange={(e) => setAdjust({ ...adjust, note: e.target.value })} required /></Field>
            <div className="actions"><button type="button" onClick={() => setAdjust(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

// ---------- Move a stay / use points ----------
function Moves({ setup }: { setup: any }) {
  const tools = useRpc('scheduler', 'hotel_chain_tools');
  const [moving, setMoving] = useState<any>(null);
  const [redeem, setRedeem] = useState<any>(null);
  const { busy, run } = useSubmit();
  const move = (e: FormEvent) => run(async () => {
    e.preventDefault();
    const r = await act('scheduler', 'hotel_move_stay', { p_reservation: moving.id, p_property: moving.to, p_room_type: moving.room_type || null, p_reprice: !!moving.reprice, p_reason: moving.reason || null }, 'Stay moved');
    if (r) { setMoving(null); tools.reload(); }
  });
  const usePoints = (e: FormEvent) => run(async () => {
    e.preventDefault();
    const r: any = await act('scheduler', 'hotel_loyalty_redeem', { p_reservation: redeem.id, p_points: Number(redeem.points) });
    if (r) { setRedeem(null); tools.reload(); window.alert(`${r.points_used} points used: ${money(r.value)} off. New nightly price ${money(r.nightly_rate)}.`); }
  });
  return (
    <div className="stack">
      {!tools.data ? <SkeletonTable rows={4} columns={6} /> : (
        <>
          <Table empty="No upcoming or in-house stays." rows={tools.data.upcoming} columns={[
            { label: 'Stay', render: (v) => <><strong>#{v.number}</strong> {v.guest_name}</> },
            { label: 'Property', render: (v) => v.property || 'Not in a property' },
            { label: 'Dates', render: (v) => `${formatDate(v.check_in)} to ${formatDate(v.check_out)}` },
            { label: 'Room type', render: (v) => v.room_type },
            { label: 'A night', render: (v) => money(v.nightly_rate), right: true },
            { label: '', render: (v) => <><button onClick={() => setMoving({ ...v, to: setup.properties.find((p: any) => p.id !== v.property_id)?.id || '', reprice: false })}>Move</button>{v.status === 'booked' && <> <button onClick={() => setRedeem({ ...v, points: '' })}>Use points</button></>}</> }
          ]} />
          <h3>Recent moves</h3>
          <Table empty="No stays moved yet." rows={tools.data.moves} columns={[
            { label: 'Stay', render: (m) => `#${m.number} ${m.guest_name}` },
            { label: 'From', render: (m) => m.from || '–' },
            { label: 'To', render: (m) => m.to },
            { label: 'Price a night', render: (m) => `${money(m.old_rate)} → ${money(m.new_rate)}` },
            { label: 'Why', render: (m) => m.reason || '' },
            { label: 'When', render: (m) => formatDate(m.moved_at) }
          ]} />
        </>
      )}
      {moving && (
        <Modal title={`Move stay #${moving.number}`} onClose={() => setMoving(null)}>
          <form className="stack" onSubmit={move}>
            <Field label="Move to"><select value={moving.to} onChange={(e) => setMoving({ ...moving, to: e.target.value })}>{setup.properties.filter((p: any) => p.id !== moving.property_id).map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></Field>
            <Field label="Room type"><select value={moving.room_type} onChange={(e) => setMoving({ ...moving, room_type: e.target.value })}>{setup.room_types.map((t: string) => <option key={t}>{t}</option>)}</select></Field>
            {moving.status === 'booked' && <label><input type="checkbox" checked={moving.reprice} onChange={(e) => setMoving({ ...moving, reprice: e.target.checked })} /> Use the new property's price (otherwise the guest keeps their price)</label>}
            <Field label="Why"><input value={moving.reason || ''} onChange={(e) => setMoving({ ...moving, reason: e.target.value })} placeholder="Overbooked, guest asked, maintenance" /></Field>
            <div className="actions"><button type="button" onClick={() => setMoving(null)}>Cancel</button><button className="primary" disabled={busy || !moving.to}>Move the stay</button></div>
          </form>
        </Modal>
      )}
      {redeem && (
        <Modal title={`Use points on stay #${redeem.number}`} onClose={() => setRedeem(null)}>
          <form className="stack" onSubmit={usePoints}>
            <p className="muted">The points' value comes off the nightly price before check-in.</p>
            <Field label="Points to use"><input type="number" min={1} value={redeem.points} onChange={(e) => setRedeem({ ...redeem, points: e.target.value })} required /></Field>
            <div className="actions"><button type="button" onClick={() => setRedeem(null)}>Cancel</button><button className="primary" disabled={busy}>Use points</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

// ---------- Channels per property ----------
function Channels({ setup }: { setup: any }) {
  const isManager = !!useAccount()?.isManager;
  const tools = useRpc('scheduler', 'hotel_chain_tools');
  const { busy, run } = useSubmit();
  const set = (c: any, property: string) => run(async () => {
    if (await act('scheduler', 'hotel_set_channel_property', { p_channel: c.id, p_property: property || null }, 'Channel updated') !== undefined) tools.reload();
  });
  return (
    <div className="stack">
      <p className="muted">Tie a booking channel to one property: the rooms it is offered are counted at that property only, and bookings that arrive on it are put in a room there. Add channels on the <Link href="/saas/scheduler/hotel">Hotel</Link> page.</p>
      {!tools.data ? <SkeletonTable rows={3} columns={4} /> : (
        <Table empty="No channels yet." rows={tools.data.channels} columns={[
          { label: 'Channel', render: (c) => <strong>{c.name}</strong> },
          { label: 'Property', render: (c) => (isManager ? <select disabled={busy} value={c.hotel_property || ''} onChange={(e) => set(c, e.target.value)}><option value="">Whole chain</option>{setup.properties.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select> : c.property || 'Whole chain') },
          { label: 'Nights waiting to send', render: (c) => c.queued, right: true },
          { label: 'Status', render: (c) => (c.is_active ? 'On' : 'Off') }
        ]} />
      )}
    </div>
  );
}

// ---------- Property P&L ----------
function Pnl({ reloadSetup }: { reloadSetup: () => void }) {
  const isManager = !!useAccount()?.isManager;
  const first = `${today().slice(0, 7)}-01`;
  const [range, setRange] = useState({ from: first, to: today() });
  const data = useRpc('scheduler', 'hotel_property_pnl', { p_from: range.from, p_to: range.to }, [range.from, range.to]);
  const { busy, run } = useSubmit();
  const link = (p: any, cc: string) => run(async () => {
    if (await act('scheduler', 'hotel_property_cost_center', { p_property: p.property_id, p_cost_center: cc || null }, 'Cost centre linked') !== undefined) { data.reload(); reloadSetup(); }
  });
  const d: any = data.data;
  return (
    <div className="stack">
      <p className="muted">Income from stays billed at each property, plus anything posted in the books to the property's cost centre: bills, wages, other income. Put the property's cost centre on bills and journals to see its costs here.</p>
      <div className="card form-grid">
        <Field label="From"><input type="date" value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} /></Field>
        <Field label="To"><input type="date" value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} /></Field>
      </div>
      {data.error && <p className="error">{data.error}</p>}
      {!d ? <SkeletonTable rows={4} columns={6} /> : (
        <>
          <Table empty="No properties." rows={d.properties} columns={[
            { label: 'Property', render: (p) => <strong>{p.name}</strong> },
            { label: 'Cost centre', render: (p) => (!isManager ? (p.cost_center_id ? 'Linked' : 'Not linked')
              : p.cost_center_id ? <select disabled={busy} value={p.cost_center_id} onChange={(e) => link(p, e.target.value)}>{d.cost_centers.map((c: any) => <option key={c.id} value={c.id}>{c.name}</option>)}</select>
              : <button disabled={busy} onClick={() => link(p, '')}>Create a cost centre</button>) },
            { label: 'Stays billed', render: (p) => p.stays, right: true },
            { label: 'Stay income', render: (p) => money(p.stay_income), right: true },
            { label: 'Other income', render: (p) => money(p.other_income), right: true },
            { label: 'Costs', render: (p) => money(p.costs), right: true },
            { label: 'Profit', render: (p) => <strong>{money(p.profit)}</strong>, right: true }
          ]} />
          <div className="card"><p>Whole chain: income {money(Number(d.total.stay_income) + Number(d.total.other_income))}, costs {money(d.total.costs)}, profit <strong>{money(d.total.profit)}</strong>.</p></div>
        </>
      )}
    </div>
  );
}

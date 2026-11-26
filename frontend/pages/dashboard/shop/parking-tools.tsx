import { useState } from 'react';
import AppShell from '@/components/AppShell';
import { Tabs } from '@/components/FleetForms';
import { useRpc } from '@/components/RetailKit';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { toast } from '@/components/Toast';
import { call, ConfirmButton, FormButton, Table } from '@/components/ToolKit';

export default function ParkingTools() {
  return <AppShell><ParkingToolsApp /></AppShell>;
}

const TABS = [
  { key: 'rules', label: 'Tariffs and rules' },
  { key: 'desk', label: 'Lost tickets and validation' },
  { key: 'partners', label: 'Partner shops' },
  { key: 'bookings', label: 'Bookings' },
  { key: 'devices', label: 'Cameras, barriers and kiosks' }
];
const DAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const METHODS = [{ value: 'cash', label: 'Cash' }, { value: 'card', label: 'Card' }, { value: 'bank', label: 'Bank transfer' }];

function ParkingToolsApp() {
  const [tab, setTab] = useState('rules');
  const { data, error, reload } = useRpc<any>('commerce', 'pk_tools');
  return (
    <div className="stack">
      <ShopNav />
      <div className="page-head"><div><h1>Parking tools</h1><p className="muted">Time-of-day prices, overstay and lost-ticket charges, partner validation, pre-booking, and the link for cameras, barriers and pay machines.</p></div></div>
      {data && <Attention clear="Every device has checked in today and every booking is paid." items={[
        (() => { const n = (data.devices || []).filter((d: any) => !d.last_seen_at || Date.now() - new Date(d.last_seen_at).getTime() > 864e5).length; return n > 0 && { label: `${n} ${n === 1 ? 'device hasn’t' : 'devices haven’t'} been heard from in a day`, onClick: () => setTab('devices'), cta: 'Show', tone: 'danger' as const }; })(),
        (() => { const n = (data.bookings || []).filter((b: any) => !b.paid && b.starts_at && new Date(b.starts_at).getTime() > Date.now()).length; return n > 0 && { label: `${n} upcoming ${n === 1 ? 'booking isn’t' : 'bookings aren’t'} paid yet`, onClick: () => setTab('bookings'), cta: 'Show', tone: 'warn' as const }; })()
      ]} />}
      <Tabs tabs={TABS} value={tab} onChange={setTab} />
      {error && <ErrorNotice title="This page didn’t load" message={error} onRetry={reload} />}
      {!data && !error && <SkeletonTable rows={4} columns={3} />}
      {data && tab === 'rules' && <Rules data={data} reload={reload} />}
      {data && tab === 'desk' && <Desk data={data} reload={reload} />}
      {data && tab === 'partners' && <Partners data={data} reload={reload} />}
      {data && tab === 'bookings' && <Bookings data={data} reload={reload} />}
      {data && tab === 'devices' && <Devices data={data} reload={reload} />}
    </div>
  );
}

const bandsText = (bands: any[]) => (bands || []).map((b) => `${(b.days || []).map((d: number) => DAYS[d - 1]).join(',')}; ${String(b.starts).slice(0, 5)}; ${String(b.ends).slice(0, 5)}; ${b.hourly_rate}; ${b.label || ''}`).join('\n');
const parseBands = (text: string) => text.split('\n').map((l) => l.trim()).filter(Boolean).map((l) => {
  const [days, starts, ends, hourly_rate, label] = l.split(';').map((x) => x.trim());
  const list = (days || '').split(',').map((d) => DAYS.findIndex((x) => x.toLowerCase() === d.trim().slice(0, 3).toLowerCase()) + 1).filter((n) => n > 0);
  return { days: list.length ? list : [1, 2, 3, 4, 5, 6, 7], starts, ends, hourly_rate, label };
});

function Rules({ data, reload }: { data: any; reload: () => void }) {
  return (
    <div className="stack">
      {data.lots.map((l: any) => (
        <div className="card stack" key={l.id}>
          <div className="page-head"><strong>{l.name}</strong>
            {data.can_manage && (
              <FormButton label="Change" title={`Rules for ${l.name}`} okText="Saved" onDone={reload}
                intro={<p className="muted small">Time bands, one per line: days; from; to; price an hour; name. Example: Mon,Tue,Wed,Thu,Fri; 08:00; 18:00; 4; Daytime. Hours outside every band use the normal hourly rate ({l.hourly_rate}).</p>}
                fields={[{ key: 'bands', label: 'Time bands', type: 'textarea' }, { key: 'tz', label: 'Time zone, like Asia/Dubai or Europe/London' },
                  { key: 'max_stay_minutes', label: 'Longest stay allowed (minutes)', type: 'number' }, { key: 'overstay_fee_per_hour', label: 'Overstay charge per extra hour', type: 'number' },
                  { key: 'lost_ticket_fee', label: 'Lost ticket fee', type: 'number' }, { key: 'booking_enabled', label: 'Take online bookings', type: 'checkbox' },
                  { key: 'booking_spaces', label: 'Spaces that can be booked', type: 'number' }]}
                initial={{ ...l, bands: bandsText(l.bands) }}
                run={(v) => call('commerce', 'pk_save_rules', { p_lot: l.id, p_data: v, p_bands: parseBands(String(v.bands || '')) })} />
            )}
          </div>
          <Table rows={l.bands} empty={`Same price all day: ${amount(l.hourly_rate, data.currency)} an hour.`} cols={[['label', 'Band'], ['days', 'Days', (b) => b.days.map((d: number) => DAYS[d - 1]).join(', ')], ['starts', 'From'], ['ends', 'To'], ['hourly_rate', 'Per hour']]} />
          <p className="muted small">Longest stay: {l.max_stay_minutes ? `${l.max_stay_minutes} minutes, then ${amount(l.overstay_fee_per_hour || 0, data.currency)} an hour` : 'no limit'}. Lost ticket: {l.lost_ticket_fee != null ? amount(l.lost_ticket_fee, data.currency) : 'not set'}. Online booking: {l.booking_enabled ? 'on' : 'off'}.</p>
        </div>
      ))}
      {!data.lots.length && <p className="muted">Add a car park on the Parking page first.</p>}
    </div>
  );
}

function Desk({ data, reload }: { data: any; reload: () => void }) {
  const lots = data.lots.map((l: any) => ({ value: l.id, label: l.name }));
  return (
    <div className="stack">
      <div className="card stack"><strong>Lost ticket</strong>
        <p className="muted small">Finds the car by its number and charges the stay plus the lost-ticket fee. If the car isn&apos;t on record, the lost-ticket fee alone is charged.</p>
        <FormButton label="Charge a lost ticket" title="Lost ticket" okText="Charged and closed" primary onDone={reload}
          fields={[{ key: 'lot', label: 'Car park', type: 'select', required: true, options: lots }, { key: 'plate', label: 'Vehicle number', required: true }, { key: 'method', label: 'Paid by', type: 'select', required: true, options: METHODS }]}
          initial={{ method: 'cash', lot: lots[0]?.value }}
          run={(v) => call('commerce', 'pk_lost_ticket', { p_lot: v.lot, p_plate: v.plate, p_method: v.method, p_confirm: true }).then((r) => { toast.success(`Charged ${amount(r.fee, data.currency)}`); return r; })} />
      </div>
      <div className="card stack"><strong>Validate a ticket for a partner shop</strong>
        <FormButton label="Validate" title="Validate a ticket" okText="Validated" onDone={reload}
          fields={[{ key: 'ticket', label: 'Ticket code', required: true }, { key: 'partner', label: 'Shop validation code', required: true }]}
          run={(v) => call('commerce', 'pk_validate', { p_ticket_code: v.ticket, p_partner_code: v.partner }).then((r) => { toast.success(`Now ${amount(r.fee, data.currency)} to pay (was ${amount(r.base_fee, data.currency)})`); return r; })} />
      </div>
    </div>
  );
}

function Partners({ data, reload }: { data: any; reload: () => void }) {
  return (
    <div className="card stack">
      <div className="page-head"><strong>Partner shops</strong>
        {data.can_manage && (
          <FormButton label="Add a partner" title="Add a partner shop" okText="Partner added" primary onDone={reload}
            intro={<p className="muted small">Each shop gets a validation code. Free time or a discount comes off its customers&apos; tickets, and you invoice the shop for what was given.</p>}
            fields={[{ key: 'name', label: 'Shop name', required: true }, { key: 'free_minutes', label: 'Free minutes', type: 'number' }, { key: 'discount_pct', label: 'Or % off', type: 'number' },
              { key: 'email', label: 'Email for invoices' }, { key: 'phone', label: 'Phone' }]}
            run={(v) => call('commerce', 'pk_save_partner', { p_id: null, p_data: v })} />
        )}
      </div>
      <Table rows={data.partners} empty="No partners yet." cols={[['name', 'Shop'], ['code', 'Validation code'], ['free_minutes', 'Free minutes'], ['discount_pct', '% off'], ['this_month', 'Validations this month'], ['unbilled', 'Not yet invoiced']]}
        actions={(p) => data.can_manage && Number(p.unbilled) > 0 && (
          <ConfirmButton label="Invoice" okText="Invoice sent" confirm={`Invoice ${p.name} for ${amount(p.unbilled, data.currency)}?`}
            run={() => call('commerce', 'pk_bill_partner', { p_partner: p.id, p_to: null, p_confirm: true })} onDone={reload} />
        )} />
    </div>
  );
}

function Bookings({ data, reload }: { data: any; reload: () => void }) {
  const lots = data.lots.map((l: any) => ({ value: l.id, label: l.name }));
  const link = typeof window !== 'undefined' ? `${window.location.origin}/park/${data.tenant_id}` : '';
  return (
    <div className="stack">
      <div className="card stack">
        <div className="page-head"><strong>Bookings</strong>
          <FormButton label="Book a space" title="Book a space" okText="Booked" primary onDone={reload}
            fields={[{ key: 'lot', label: 'Car park', type: 'select', required: true, options: lots }, { key: 'plate', label: 'Vehicle number', required: true }, { key: 'name', label: 'Name', required: true },
              { key: 'phone', label: 'Phone' }, { key: 'starts_at', label: 'Arrives', type: 'datetime-local', required: true }, { key: 'ends_at', label: 'Leaves', type: 'datetime-local', required: true },
              { key: 'method', label: 'Paid now by', type: 'select', options: METHODS }]}
            initial={{ lot: lots[0]?.value }}
            run={(v) => call('commerce', 'pk_book', { p_lot: v.lot, p_data: { ...v, starts_at: new Date(v.starts_at).toISOString(), ends_at: new Date(v.ends_at).toISOString() }, p_method: v.method || null })} />
        </div>
        <p className="muted small">Customers can book online at <a href={link} target="_blank" rel="noreferrer">{link}</a> for car parks with online booking turned on. They pay on arrival. A booked car&apos;s number is recognised at the gate, and a paid booking covers its time.</p>
        <Table rows={data.bookings} empty="No bookings." cols={[['code', 'Code'], ['lot', 'Car park'], ['plate', 'Vehicle'], ['name', 'Name'], ['starts_at', 'Arrives'], ['ends_at', 'Leaves'], ['price', 'Price'], ['paid', 'Paid'], ['status', 'Status'], ['source', 'Made']]}
          actions={(b) => b.status === 'booked' && (
            <span style={{ display: 'inline-flex', gap: 4 }}>
              {!b.paid && <FormButton label="Paid" title={`Take payment for ${b.code}`} okText="Paid" onDone={reload}
                fields={[{ key: 'method', label: 'Paid by', type: 'select', required: true, options: METHODS }]} initial={{ method: 'card' }}
                run={(v) => call('commerce', 'pk_booking_pay', { p_booking: b.id, p_method: v.method, p_confirm: true })} />}
              <ConfirmButton label="Cancel" okText="Cancelled" confirm="Cancel this booking?" run={() => call('commerce', 'pk_booking_cancel', { p_booking: b.id })} onDone={reload} />
            </span>
          )} />
      </div>
    </div>
  );
}

function Devices({ data, reload }: { data: any; reload: () => void }) {
  const [shown, setShown] = useState<any>(null);
  const lots = data.lots.map((l: any) => ({ value: l.id, label: l.name }));
  const url = `${process.env.NEXT_PUBLIC_SUPABASE_URL}/rest/v1/rpc/pk_device_event`;
  return (
    <div className="stack">
      <div className="card stack">
        <div className="page-head"><strong>Cameras, barriers and pay machines</strong>
          {data.can_manage && (
            <FormButton label="Add a device" title="Add a device" okText="Device added" primary onDone={(d) => { setShown(d); reload(); }}
              fields={[{ key: 'lot', label: 'Car park', type: 'select', required: true, options: lots },
                { key: 'kind', label: 'Device', type: 'select', required: true, options: [{ value: 'entry_camera', label: 'Entry camera / barrier' }, { value: 'exit_camera', label: 'Exit camera / barrier' }, { value: 'kiosk', label: 'Pay machine (pay on foot)' }] },
                { key: 'name', label: 'Name, like North gate' }]}
              run={(v) => call('commerce', 'pk_add_device', { p_lot: v.lot, p_kind: v.kind, p_name: v.name })} />
          )}
        </div>
        <p className="muted small">Your installer points each device at <code>{url}</code> (POST, header <code>Content-Profile: commerce</code>) with its key, for example <code>{'{"p_token": "device key", "p_event": {"plate": "AB12CDE"}}'}</code>. A pay machine sends <code>{'{"code": "ticket code", "action": "pay"}'}</code> after taking the card. The reply says whether to open the barrier. Each make of camera or barrier needs its installer to make that call.</p>
        {shown && <p>Key for {shown.name}: <code>{shown.token}</code>. Copy it now; it is not shown again.</p>}
        <Table rows={data.devices} empty="No devices yet." cols={[['name', 'Device'], ['lot', 'Car park'], ['kind', 'Type'], ['last_seen_at', 'Last heard from'], ['token_hint', 'Key ends']]}
          actions={(d) => data.can_manage && <ConfirmButton label="Remove" okText="Removed" confirm="Stop this device working?" run={() => call('commerce', 'pk_remove_device', { p_device: d.id })} onDone={reload} />} />
      </div>
      <div className="card"><strong>Latest device events</strong>
        <Table rows={data.events} empty="Nothing yet." cols={[['created_at', 'Time'], ['device', 'Device'], ['plate', 'Vehicle'], ['code', 'Ticket'], ['opened', 'Barrier opened'], ['message', 'Message']]} />
      </div>
    </div>
  );
}

import { useState } from 'react';
import AppShell from '@/components/AppShell';
import { Tabs } from '@/components/FleetForms';
import { useRpc } from '@/components/RetailKit';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { toast } from '@/components/Toast';
import { call, ConfirmButton, FormButton, Table } from '@/components/ToolKit';

export default function CarWashTools() {
  return <AppShell><CarWashToolsApp /></AppShell>;
}

const TABS = [
  { key: 'extras', label: 'Extras' },
  { key: 'members', label: 'Memberships' },
  { key: 'screen', label: 'Wait screen and texts' },
  { key: 'prepaid', label: 'Prepaid washes' },
  { key: 'tunnel', label: 'Tunnel controller' }
];

function CarWashToolsApp() {
  const [tab, setTab] = useState('extras');
  const { data, error, reload } = useRpc<any>('commerce', 'cw_tools');
  return (
    <div className="stack">
      <ShopNav />
      <div className="page-head"><div><h1>Car wash tools</h1><p className="muted">Extras on each wash, memberships billed every month, a wait screen with a text when the car is ready, prepaid washes in the books, and the tunnel link.</p></div></div>
      {data && <Attention clear="Memberships are billing and the wait screen is live." items={[
        (() => { const n = (data.memberships || []).filter((m: any) => m.subscription_status && !['active', 'trial', 'canceled', 'cancelled', 'ended', 'paused'].includes(m.subscription_status)).length; return n > 0 && { label: `${n} ${n === 1 ? 'membership has' : 'memberships have'} a billing problem`, onClick: () => setTab('members'), cta: 'Show', tone: 'danger' as const }; })(),
        !data.sms_live && { label: 'Texts aren’t live, so customers won’t hear their car is ready', onClick: () => setTab('screen'), cta: 'Set up', tone: 'warn' }
      ]} />}
      <Tabs tabs={TABS} value={tab} onChange={setTab} />
      {error && <ErrorNotice title="This page didn’t load" message={error} onRetry={reload} />}
      {!data && !error && <SkeletonTable rows={4} columns={3} />}
      {data && tab === 'extras' && <Extras data={data} reload={reload} />}
      {data && tab === 'members' && <Members data={data} reload={reload} />}
      {data && tab === 'screen' && <Screen data={data} reload={reload} />}
      {data && tab === 'prepaid' && <Prepaid data={data} reload={reload} />}
      {data && tab === 'tunnel' && <Tunnel data={data} reload={reload} />}
    </div>
  );
}

function Extras({ data, reload }: { data: any; reload: () => void }) {
  return (
    <div className="stack">
      <div className="card stack">
        <div className="page-head"><strong>Extras you offer</strong>
          {data.can_manage && (
            <FormButton label="Add an extra" title="Add an extra" okText="Extra saved" primary onDone={reload}
              fields={[{ key: 'name', label: 'Name, like Wax or Tyre shine', required: true }, { key: 'price', label: 'Price', type: 'number', required: true }, { key: 'minutes', label: 'Extra minutes it takes', type: 'number' }]}
              run={(v) => call('commerce', 'cw_extra_save', { p_id: null, p_name: v.name, p_price: v.price, p_minutes: v.minutes || 0 })} />
          )}
        </div>
        <Table rows={data.extras} empty="No extras yet." cols={[['name', 'Extra'], ['price', 'Price', (e) => amount(e.price, data.currency)], ['minutes', 'Minutes']]} />
      </div>
      <div className="card stack"><strong>Cars in the queue</strong>
        <p className="muted small">Extras are charged when the car is paid for, even when a card or membership covers the wash.</p>
        <Table rows={data.queue} empty="No cars waiting." cols={[['label', 'Car'], ['status', 'Status'], ['extras', 'Extras']]}
          actions={(q) => (
            <FormButton label="Extras" title={`Extras for ${q.label}`} okText="Extras saved" onDone={reload}
              fields={data.extras.map((e: any) => ({ key: e.id, label: `${e.name} (${amount(e.price, data.currency)})`, type: 'checkbox' as const }))}
              initial={Object.fromEntries(data.extras.map((e: any) => [e.id, q.extras.includes(e.name)]))}
              run={(v) => call('commerce', 'cw_set_extras', { p_queue: q.value, p_extras: Object.keys(v).filter((k) => v[k]) })} />
          )} />
      </div>
    </div>
  );
}

function Members({ data, reload }: { data: any; reload: () => void }) {
  const plans = data.plans.filter((p: any) => p.kind === 'unlimited');
  return (
    <div className="card stack">
      <div className="page-head"><strong>Memberships that renew</strong>
        <FormButton label="Start a membership" title="Start a membership" okText="Membership started" primary disabled={!plans.length} onDone={reload}
          intro={<p className="muted small">This makes a subscription that bills the member every period. Each invoice is emailed with a link to pay by card. The membership card stays valid while the member is paid up.</p>}
          fields={[{ key: 'plan', label: 'Membership plan', type: 'select', required: true, options: plans }, { key: 'name', label: 'Member name', required: true },
            { key: 'email', label: 'Email (for the bills)', required: true }, { key: 'phone', label: 'Phone' }, { key: 'plate', label: 'Vehicle number' }]}
          run={(v) => call('commerce', 'cw_start_membership', { p_plan: v.plan, p_data: v })} />
      </div>
      {!plans.length && <p className="muted small">Add an unlimited membership plan on the Car wash page first.</p>}
      <Table rows={data.memberships} empty="No renewing memberships yet." cols={[['code', 'Card'], ['customer', 'Member'], ['plate', 'Vehicle'], ['plan', 'Plan'], ['subscription_status', 'Billing'], ['next_bill', 'Next bill'], ['valid_to', 'Valid to']]} />
    </div>
  );
}

function Screen({ data, reload }: { data: any; reload: () => void }) {
  const [key, setKey] = useState('');
  const s = data.settings;
  const link = key && typeof window !== 'undefined' ? `${window.location.origin}/wash-screen/${key}` : '';
  return (
    <div className="stack">
      <div className="card stack"><strong>Wait screen</strong>
        <p className="muted small">Open the link on a TV in the waiting area. It shows queue numbers, the last 3 characters of each plate, and when each car will be ready. No names or phone numbers.</p>
        {data.can_manage && (
          <div className="form-actions">
            {s.has_screen && <ConfirmButton label="Show the link" okText="Here it is" run={() => call('commerce', 'cw_keys').then((k: any) => k.screen)} onDone={setKey} />}
            <ConfirmButton label={s.has_screen ? 'Make a new link (the old one stops)' : 'Make the screen link'} okText="Link ready"
              confirm={s.has_screen ? 'The current screen will stop updating. Continue?' : undefined} run={() => call('commerce', 'cw_new_key', { p_kind: 'screen' })} onDone={(k) => { setKey(k); reload(); }} />
          </div>
        )}
        {link && <p><a href={link} target="_blank" rel="noreferrer">{link}</a></p>}
      </div>
      <div className="card stack"><strong>Text when the car is ready</strong>
        <p className="muted small">When a car is marked ready, customers who agreed to a text get this message. Tick &ldquo;text me&rdquo; when adding them to the queue on the Car wash page. {data.sms_live ? 'Texts go out through your SMS account.' : 'Texts are in test mode until you connect an SMS account under Marketing, SMS.'}</p>
        {data.can_manage && (
          <FormButton label="Change the message" title="Ready text" okText="Saved" onDone={reload}
            intro={<p className="muted small">Use {'{name}'} and {'{plate}'} to fill in the customer&apos;s name and vehicle.</p>}
            fields={[{ key: 'sms_when_ready', label: 'Send the text', type: 'checkbox' }, { key: 'ready_text', label: 'Message', type: 'textarea' }]}
            initial={{ sms_when_ready: s.sms_when_ready, ready_text: s.ready_text }} run={(v) => call('commerce', 'cw_save_settings', { p_data: { ...v, defer_prepaid: s.defer_prepaid } })} />
        )}
        <p>&ldquo;{s.ready_text}&rdquo;</p>
        <Table rows={data.queue.filter((q: any) => q.sms_ok)} empty="Nobody in the queue has asked for a text." cols={[['label', 'Car'], ['status', 'Status'], ['sms_sent_at', 'Text sent']]} />
      </div>
    </div>
  );
}

function Prepaid({ data, reload }: { data: any; reload: () => void }) {
  const s = data.settings;
  return (
    <div className="card stack"><strong>Prepaid washes in the books</strong>
      <p className="muted small">Money for punch cards and prepaid memberships is held as Deferred Revenue (money for washes not given yet). Each wash used moves its share into sales; unlimited cards earn day by day; whatever is left when a card runs out is earned then.</p>
      <p>Held now: <b>{amount(data.deferred.held, data.currency)}</b> on {data.deferred.cards} cards.</p>
      <div className="form-actions">
        <ConfirmButton small={false} label="Bring the books up to date" okText="Done" run={() => call('commerce', 'cw_recognise', { p_through: null })}
          onDone={(r) => { toast.success(`${amount(r.amount, data.currency)} moved into sales`); reload(); }} />
        {data.can_manage && (
          <ConfirmButton label={s.defer_prepaid ? 'Stop holding new sales as deferred' : 'Hold new sales as deferred'} okText="Saved"
            run={() => call('commerce', 'cw_save_settings', { p_data: { sms_when_ready: s.sms_when_ready, ready_text: s.ready_text, defer_prepaid: !s.defer_prepaid } })} onDone={reload} />
        )}
      </div>
    </div>
  );
}

function Tunnel({ data, reload }: { data: any; reload: () => void }) {
  const [key, setKey] = useState('');
  const url = `${process.env.NEXT_PUBLIC_SUPABASE_URL}/rest/v1/rpc/cw_tunnel_event`;
  return (
    <div className="stack">
      <div className="card stack"><strong>Tunnel controller link</strong>
        <p className="muted small">Your controller installer sends an event to <code>{url}</code> (POST, header <code>Content-Profile: commerce</code>) with body <code>{'{"p_key": "key", "p_event": {"event": "entered", "plate": "AB12CDE"}}'}</code>. &ldquo;entered&rdquo; moves the car to washing, &ldquo;finished&rdquo; marks it ready (and sends the text). Each controller make needs its installer to make that call.</p>
        {data.can_manage && <ConfirmButton label={data.settings.has_tunnel ? 'Make a new key (the old one stops)' : 'Make a key'} okText="Key ready"
          run={() => call('commerce', 'cw_new_key', { p_kind: 'tunnel' })} onDone={(k) => { setKey(k); reload(); }} />}
        {key && <p>Key: <code>{key}</code>. Copy it now.</p>}
      </div>
      <div className="card"><strong>Latest tunnel events</strong>
        <Table rows={data.tunnel_events} empty="Nothing yet." cols={[['created_at', 'Time'], ['event', 'Event'], ['plate', 'Vehicle'], ['bay', 'Bay'], ['message', 'Message']]} />
      </div>
    </div>
  );
}

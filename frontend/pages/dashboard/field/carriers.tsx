import { FormEvent, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import { Tabs } from '@/components/FleetForms';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { call, ConfirmButton, FormButton, Table } from '@/components/ToolKit';
import { formatDate, money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

// Carriers and their rate cards, and a rate shop that prices one shipment against every card at once (8210).
export default function Carriers() {
  return <AppShell><CarriersApp /></AppShell>;
}

const TABS = [
  { key: 'shop', label: 'Compare prices' },
  { key: 'rates', label: 'Rate cards' },
  { key: 'carriers', label: 'Carriers' }
];

function CarriersApp() {
  const [tab, setTab] = useState('shop');
  const { data, error, reload } = useRpc<any>('field', 'lg_carriers_overview');
  const tabs = TABS.map((t) => ({ ...t, count: !data ? undefined : t.key === 'rates' ? data.rates?.length : t.key === 'carriers' ? data.carriers?.length : undefined }));
  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head"><div><h1>Carrier rates</h1>
        <p className="muted">Keep each carrier&rsquo;s agreed prices and see who is cheapest and fastest for a shipment before you book.</p></div></div>
      <Tabs tabs={tabs} value={tab} onChange={setTab} label="Carrier rates" />
      <ErrorNotice message={error} onRetry={reload} />
      {!data && !error && <SkeletonTable rows={4} columns={4} />}
      {data && tab === 'shop' && <Shop hasRates={(data.rates || []).length > 0} onAdd={() => setTab('rates')} />}
      {data && tab === 'rates' && <Rates data={data} reload={reload} />}
      {data && tab === 'carriers' && <CarrierList data={data} reload={reload} />}
    </div>
  );
}

function Shop({ hasRates, onAdd }: { hasRates: boolean; onAdd: () => void }) {
  const [form, setForm] = useState({ origin: '', dest: '', weight: '', volume: '' });
  const [result, setResult] = useState<any>(null);
  const { busy, run } = useSubmit();
  if (!hasRates) {
    return <EmptyState icon="field" title="No rate cards yet" line="Add each carrier's prices first, then compare them here."
      action={<button className="primary" onClick={onAdd}>Add a rate card</button>} />;
  }
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        setResult(await call('field', 'lg_rate_shop', { p_origin: form.origin, p_dest: form.dest, p_weight: Number(form.weight) || 0, p_volume: Number(form.volume) || 0 }));
      } catch (err: any) { toast.error('Could not compare prices', { detail: err.message }); }
    });
  };
  const set = (k: keyof typeof form) => (e: any) => setForm({ ...form, [k]: e.target.value });
  return (
    <div className="stack">
      <form className="card form-grid" onSubmit={submit}>
        <label>From (zone or city)<input value={form.origin} onChange={set('origin')} placeholder="e.g. Dubai" /></label>
        <label>To (zone or city)<input value={form.dest} onChange={set('dest')} placeholder="e.g. Abu Dhabi" /></label>
        <label>Weight (kg)<input type="number" min="0" step="0.1" value={form.weight} onChange={set('weight')} /></label>
        <label>Volume (m³)<input type="number" min="0" step="0.01" value={form.volume} onChange={set('volume')} /></label>
        <div className="form-actions"><button className="primary" disabled={busy}>{busy ? 'Comparing…' : 'Compare prices'}</button></div>
      </form>
      {result && (result.quotes || []).length === 0 && <p className="muted">No carrier has a live rate for that route. Add one under Rate cards, or use * for any place.</p>}
      {result && (result.quotes || []).length > 0 && (
        <div className="card">
          <Table rows={result.quotes} empty="" cols={[
            ['carrier', 'Carrier'], ['service', 'Service', undefined, true],
            ['price', 'Price', (r) => <strong>{money(r.price)}</strong>],
            ['transit_days', 'Days', (r) => `${r.transit_days} day${r.transit_days === 1 ? '' : 's'}`],
            ['tags', '', (r) => (r.tags || []).map((t: string) => <span key={t} className="badge" style={{ marginRight: 4 }}>{t}</span>)],
            ['why', 'Why?', (r) => <span className="muted small">{r.why}</span>, true]]} />
        </div>
      )}
    </div>
  );
}

const rateFields = (carriers: any[]) => [
  { key: 'carrier_id', label: 'Carrier', type: 'select' as const, required: true, options: carriers.map((c: any) => ({ value: c.id, label: c.name })) },
  { key: 'service', label: 'Service (e.g. Standard, Express)' },
  { key: 'origin_zone', label: 'From zone (* for anywhere)' }, { key: 'dest_zone', label: 'To zone (* for anywhere)' },
  { key: 'min_charge', label: 'Minimum charge', type: 'number' as const, step: '0.01' },
  { key: 'base_charge', label: 'Base charge', type: 'number' as const, step: '0.01' },
  { key: 'per_kg', label: 'Price per kg', type: 'number' as const, step: '0.0001' },
  { key: 'fuel_pct', label: 'Fuel surcharge %', type: 'number' as const, step: '0.01' },
  { key: 'volume_divisor', label: 'Kg counted per m³', type: 'number' as const, step: '1' },
  { key: 'transit_days', label: 'Days in transit', type: 'number' as const, step: '1' },
  { key: 'valid_from', label: 'Valid from', type: 'date' as const }, { key: 'valid_to', label: 'Valid to', type: 'date' as const }
];

function Rates({ data, reload }: { data: any; reload: () => void }) {
  const carriers = (data.carriers || []).filter((c: any) => c.active);
  return (
    <div className="card stack">
      <div className="page-head"><strong>Rate cards</strong>
        <FormButton label="Add rate card" title="Add rate card" okText="Rate card saved" primary disabled={!carriers.length}
          fields={rateFields(carriers)} initial={{ carrier_id: carriers[0]?.id || '', service: 'Standard', origin_zone: '*', dest_zone: '*', volume_divisor: 333, transit_days: 1 }}
          run={(v) => call('field', 'lg_save_rate', { p_id: null, p_data: v })} onDone={reload} /></div>
      {!carriers.length && <p className="muted">Add a carrier first.</p>}
      <Table search="Search rate cards" rows={data.rates} empty="No rate cards yet." cols={[
        ['carrier', 'Carrier'], ['service', 'Service', undefined, true],
        ['lane', 'Route', (r) => `${r.origin_zone} to ${r.dest_zone}`],
        ['price', 'Price', (r) => `${money(r.base_charge)} + ${r.per_kg}/kg (min ${money(r.min_charge)})${Number(r.fuel_pct) > 0 ? ` + ${r.fuel_pct}% fuel` : ''}`],
        ['transit_days', 'Days', undefined, true],
        ['valid', 'Valid', (r) => (r.valid_from || r.valid_to ? `${r.valid_from ? formatDate(r.valid_from) : 'any'} to ${r.valid_to ? formatDate(r.valid_to) : 'any'}` : 'Always'), true]]}
        actions={(r) => (
          <span className="row">
            <FormButton label="Edit" title="Edit rate card" okText="Rate card saved" fields={rateFields(carriers)} initial={r}
              run={(v) => call('field', 'lg_save_rate', { p_id: r.id, p_data: v })} onDone={reload} />
            <ConfirmButton label="Delete" confirm="Delete this rate card?" okText="Rate card deleted"
              run={() => call('field', 'lg_delete_rate', { p_id: r.id })} onDone={reload} />
          </span>
        )} />
    </div>
  );
}

const carrierFields = [
  { key: 'name', label: 'Carrier name', required: true }, { key: 'contact', label: 'Contact (phone or email)' },
  { key: 'account_no', label: 'Our account number' }, { key: 'active', label: 'In use', type: 'checkbox' as const }
];

function CarrierList({ data, reload }: { data: any; reload: () => void }) {
  return (
    <div className="card stack">
      <div className="page-head"><strong>Carriers</strong>
        <FormButton label="Add carrier" title="Add carrier" okText="Carrier saved" primary fields={carrierFields} initial={{ active: true }}
          run={(v) => call('field', 'lg_save_carrier', { p_id: null, p_data: v })} onDone={reload} /></div>
      <Table search="Search carriers" rows={data.carriers} empty="No carriers yet. Add the hauliers and couriers you use." cols={[
        ['name', 'Carrier'], ['contact', 'Contact', undefined, true], ['account_no', 'Account', undefined, true],
        ['rates', 'Rate cards'], ['active', 'Status', (r) => (r.active ? 'In use' : 'Not in use')]]}
        actions={(r) => <FormButton label="Edit" title="Edit carrier" okText="Carrier saved" fields={carrierFields} initial={r}
          run={(v) => call('field', 'lg_save_carrier', { p_id: r.id, p_data: v })} onDone={reload} />} />
    </div>
  );
}

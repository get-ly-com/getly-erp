import { useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import Icon from '@/components/Icon';
import { SkeletonTable } from '@/components/Skeleton';
import s from '@/styles/field.module.css';
import { Tabs } from '@/components/FleetForms';
import { useRpc } from '@/components/RetailKit';
import { toast } from '@/components/Toast';
import { call, ConfirmButton, FormButton, Table } from '@/components/ToolKit';
import { downloadCsv } from '@/lib/csv';
import useSubmit from '@/lib/useSubmit';

export default function DealerTools() {
  return <AppShell><DealerToolsApp /></AppShell>;
}

const TABS = [
  { key: 'stock', label: 'Stock and VIN' },
  { key: 'deals', label: 'Deal terms' },
  { key: 'finance', label: 'Finance' },
  { key: 'commission', label: 'Commission' },
  { key: 'paperwork', label: 'Registration and title' },
  { key: 'listings', label: 'Listings' },
  { key: 'vat', label: 'VAT' }
];

// The free US government VIN service (vPIC). Works best for cars built for North America; others may decode partly.
async function decodeVin(vin: string) {
  const res = await fetch(`https://vpic.nhtsa.dot.gov/api/vehicles/DecodeVinValues/${encodeURIComponent(vin.trim())}?format=json`);
  if (!res.ok) throw new Error('The VIN service did not answer. Try again later.');
  const row = (await res.json())?.Results?.[0];
  if (!row || (!row.Make && !row.Model)) throw new Error('That VIN could not be decoded. Enter the make and model yourself.');
  return Object.fromEntries(Object.entries(row).filter(([, v]) => v !== '' && v !== null)) as Record<string, string>;
}

function DealerToolsApp() {
  const [tab, setTab] = useState('stock');
  const { data, error, reload } = useRpc<any>('field', 'dealer_tools');
  const todayIso = new Date().toISOString().slice(0, 10);
  const lateTasks = (data?.paperwork || []).filter((r: any) => r.status !== 'done' && r.due_on && String(r.due_on) < todayIso);
  const waitingFinance = (data?.finance || []).filter((r: any) => r.status === 'submitted');
  const owed = (data?.commissions || []).filter((r: any) => r.status === 'owed');
  const tabs = TABS.map((x) => ({
    ...x,
    count: !data ? undefined : ({ stock: (data.vehicles || []).length, finance: (data.finance || []).length, commission: (data.commissions || []).length, paperwork: (data.paperwork || []).length, listings: (data.listings || []).length } as Record<string, number>)[x.key],
    flag: (x.key === 'paperwork' && lateTasks.length > 0) || (x.key === 'finance' && waitingFinance.length > 0)
  }));
  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head"><div><h1>Car sales tools</h1><p className="muted">VIN decoding, reconditioning bills, finance applications, trade-in payoffs, VAT, commission, paperwork and listings.</p></div></div>
      {data && (lateTasks.length > 0 || waitingFinance.length > 0 || owed.length > 0) && (
        <div className={`${s.attention} ${lateTasks.length ? s.attentionBad : ''}`} role="note" aria-label="Needs attention">
          <Icon name="warn" size={16} />
          <span>
            <strong>Needs attention</strong>
            {[lateTasks.length ? `${lateTasks.length} paperwork ${lateTasks.length === 1 ? 'task is' : 'tasks are'} overdue` : '',
              waitingFinance.length ? `${waitingFinance.length} finance ${waitingFinance.length === 1 ? 'application is' : 'applications are'} waiting for the lender` : '',
              owed.length ? `${owed.length} ${owed.length === 1 ? 'commission is' : 'commissions are'} owed` : ''].filter(Boolean).join(' · ')}
          </span>
          {lateTasks.length > 0 && tab !== 'paperwork' && <button type="button" className="small" onClick={() => setTab('paperwork')}>See paperwork</button>}
          {waitingFinance.length > 0 && tab !== 'finance' && <button type="button" className="small" onClick={() => setTab('finance')}>See finance</button>}
        </div>
      )}
      <Tabs tabs={tabs} value={tab} onChange={setTab} label="Car sales tools" />
      <ErrorNotice message={error} onRetry={reload} />
      {!data && !error && <SkeletonTable rows={4} columns={4} />}
      {data && tab === 'stock' && <Stock data={data} reload={reload} />}
      {data && tab === 'deals' && <Deals data={data} reload={reload} />}
      {data && tab === 'finance' && <Finance data={data} reload={reload} />}
      {data && tab === 'commission' && <Commission data={data} reload={reload} />}
      {data && tab === 'paperwork' && <Paperwork data={data} reload={reload} />}
      {data && tab === 'listings' && <Listings data={data} reload={reload} />}
      {data && tab === 'vat' && <Vat data={data} reload={reload} />}
    </div>
  );
}

function Stock({ data, reload }: { data: any; reload: () => void }) {
  const { busy, run } = useSubmit();
  const decodeFor = (v: any) => run(async () => {
    try { const d = await decodeVin(v.vin); await call('field', 'dealer_store_vin_decode', { p_vehicle: v.value, p_decoded: d }); toast.success(`Decoded: ${d.ModelYear || ''} ${d.Make || ''} ${d.Model || ''}`); reload(); }
    catch (err: any) { toast.error('Could not decode', { detail: err.message }); }
  });
  return (
    <div className="stack">
      <div className="card stack">
        <div className="page-head"><strong>Cars in stock</strong>
          <FormButton label="Add a car by VIN" title="Add a car by VIN" okText="Car added" primary onDone={reload}
            intro={<p className="muted small">We look the VIN up and fill in the make, model, year and trim.</p>}
            fields={[{ key: 'vin', label: 'VIN', required: true }, { key: 'purchase_cost', label: 'What you paid', type: 'number', required: true },
              { key: 'asking_price', label: 'Asking price', type: 'number' }, { key: 'mileage', label: 'Mileage (km)', type: 'number' }, { key: 'registration', label: 'Registration' }]}
            run={async (v) => {
              const d = await decodeVin(v.vin);
              const car = await call('field', 'dealer_save_vehicle', { p_id: null, p_data: { ...v, make: d.Make ? d.Make[0] + d.Make.slice(1).toLowerCase() : '?', model: d.Model || '?', year: d.ModelYear || '' } });
              return call('field', 'dealer_store_vin_decode', { p_vehicle: car.id, p_decoded: d });
            }} />
        </div>
        <Table search="Search cars" rows={data.vehicles} empty="No cars in stock." cols={[['label', 'Car'], ['vin', 'VIN', undefined, true], ['status', 'Status'], ['decoded', 'VIN decoded', undefined, true], ['vat_qualifying', 'VAT-qualifying', undefined, true], ['billed_recon', 'Recon billed', undefined, true]]}
          actions={(v) => (
            <span style={{ display: 'inline-flex', gap: 4 }}>
              {!v.decoded && <button className="small" disabled={busy} onClick={() => decodeFor(v)}>Decode VIN</button>}
              <ConfirmButton label={v.vat_qualifying ? 'Not VAT-qualifying' : 'VAT-qualifying'} okText="Saved" run={() => call('field', 'dealer_set_vat_qualifying', { p_vehicle: v.value, p_qualifying: !v.vat_qualifying })} onDone={reload} />
              <FormButton label="Recon bill" title={`Supplier bill for ${v.label}`} okText="Bill recorded against the car" onDone={reload}
                intro={<p className="muted small">The bill goes to Accounting to pay, and its cost is held with the car until it sells.</p>}
                fields={[{ key: 'vendor', label: 'Supplier', type: 'select', required: true, options: data.vendors }, { key: 'description', label: 'Work done', required: true },
                  { key: 'amount', label: 'Amount', type: 'number', required: true }, { key: 'date', label: 'Bill date', type: 'date' }, { key: 'ref', label: 'Their invoice number' }]}
                run={(f) => call('field', 'dealer_recon_bill', { p_vehicle: v.value, p_vendor: f.vendor, p_description: f.description, p_amount: f.amount, p_date: f.date || null, p_vendor_ref: f.ref })} />
            </span>
          )} />
      </div>
    </div>
  );
}

const openDeals = (data: any) => data.deals.filter((d: any) => d.status === 'draft');

function Deals({ data, reload }: { data: any; reload: () => void }) {
  return (
    <div className="card stack">
      <strong>Open deals</strong>
      <p className="muted small">Set VAT, the finance still owed on a trade-in (we pay it off and add it to the buyer&apos;s invoice), and who sold the car. Then invoice the deal from its deal sheet.</p>
      <Table search="Search deals" rows={openDeals(data)} empty="No open deals." cols={[['label', 'Deal'], ['vat_scheme', 'VAT', undefined, true], ['trade_in_payoff', 'Trade-in payoff', undefined, true], ['finance_amount', 'Finance']]}
        actions={(d) => (
          <span style={{ display: 'inline-flex', gap: 4 }}>
            <FormButton label="Terms" title={`Terms for ${d.label}`} okText="Terms saved" onDone={reload}
              fields={[{ key: 'vat_scheme', label: 'VAT', type: 'select', required: true, options: [{ value: 'none', label: 'No VAT' }, { value: 'standard', label: 'Standard VAT on the price' }, { value: 'margin', label: 'Margin scheme (VAT on the profit, not shown to the buyer)' }] },
                { key: 'trade_in_payoff', label: 'Finance still owed on the trade-in', type: 'number' }, { key: 'payoff_vendor_id', label: 'Owed to (finance company as a supplier)', type: 'select', options: data.vendors }]}
              initial={{ vat_scheme: d.vat_scheme, trade_in_payoff: d.trade_in_payoff }} run={(v) => call('field', 'dealer_set_deal_terms', { p_deal: d.value, p_data: v })} />
            <FormButton label="Salesperson" title="Who sold this car" okText="Saved" onDone={reload}
              fields={[{ key: 'user', label: 'Salesperson', type: 'select', required: true, options: data.team }]}
              run={(v) => call('field', 'dealer_set_salesperson', { p_deal: d.value, p_user: v.user })} />
          </span>
        )} />
    </div>
  );
}

function Finance({ data, reload }: { data: any; reload: () => void }) {
  return (
    <div className="card stack">
      <div className="page-head"><strong>Finance applications</strong>
        <FormButton label="New application" title="Send a finance application" okText="Application recorded" primary onDone={reload}
          fields={[{ key: 'deal', label: 'Deal', type: 'select', required: true, options: data.deals.map((d: any) => ({ value: d.value, label: d.label })) },
            { key: 'lender', label: 'Finance company', required: true }, { key: 'amount', label: 'Amount to borrow', type: 'number', required: true },
            { key: 'term_months', label: 'Months', type: 'number' }, { key: 'apr', label: 'APR %', type: 'number' }, { key: 'dealer_commission', label: 'Commission they pay you', type: 'number' },
            { key: 'reference', label: 'Their reference' }]}
          run={(v) => call('field', 'dealer_finance_apply', { p_deal: v.deal, p_data: v })} />
      </div>
      <Table search="Search applications" rows={data.finance} empty="No applications yet." cols={[['deal_number', 'Deal'], ['customer', 'Buyer', undefined, true], ['lender', 'Lender', undefined, true], ['amount', 'Amount'], ['status', 'Status'], ['reference', 'Ref', undefined, true], ['paid_on', 'Paid out', undefined, true]]}
        actions={(f) => (
          <span style={{ display: 'inline-flex', gap: 4 }}>
            {f.status === 'submitted' && <>
              <ConfirmButton label="Approved" okText="Approved" run={() => call('field', 'dealer_finance_decide', { p_app: f.id, p_status: 'approved' })} onDone={reload} />
              <ConfirmButton label="Declined" okText="Recorded" run={() => call('field', 'dealer_finance_decide', { p_app: f.id, p_status: 'declined' })} onDone={reload} />
            </>}
            {f.status === 'approved' && f.deal_status === 'invoiced' && (
              <FormButton label="Paid out" title="The lender paid" okText="Payout recorded" onDone={reload}
                fields={[{ key: 'account', label: 'Paid into', type: 'select', required: true, options: data.cash_accounts }, { key: 'date', label: 'Date', type: 'date' }, { key: 'amount', label: 'Amount', type: 'number' }]}
                initial={{ amount: f.amount }}
                run={(v) => call('field', 'dealer_finance_payout', { p_app: f.id, p_account: v.account, p_date: v.date || null, p_amount: v.amount || null, p_confirm: true })} />
            )}
          </span>
        )} />
    </div>
  );
}

function Commission({ data, reload }: { data: any; reload: () => void }) {
  return (
    <div className="stack">
      <div className="card stack"><strong>Commission plans</strong>
        <p className="muted small">Worked out when a deal is invoiced: a flat amount per car plus a share of the profit after buying, prep and add-on costs (and margin VAT). It is booked as wages owed.</p>
        <Table rows={data.team} empty="No team members." cols={[['label', 'Person'], ['pct', '% of profit'], ['flat', 'Per car']]}
          actions={(m) => data.is_manager && (
            <FormButton label="Set" title={`Commission for ${m.label}`} okText="Saved" onDone={reload}
              fields={[{ key: 'pct', label: '% of profit', type: 'number' }, { key: 'flat', label: 'Flat amount per car', type: 'number' }]} initial={{ pct: m.pct ?? 0, flat: m.flat ?? 0 }}
              run={(v) => call('field', 'dealer_save_commission_plan', { p_user: m.value, p_pct: v.pct || 0, p_flat: v.flat || 0 })} />
          )} />
      </div>
      <div className="card"><strong>Commission earned</strong>
        <Table search="Search commissions" rows={data.commissions} empty="None yet." cols={[['deal_number', 'Deal', undefined, true], ['person', 'Person'], ['profit', 'Profit', undefined, true], ['amount', 'Commission'], ['status', 'Status'], ['paid_on', 'Paid', undefined, true]]}
          actions={(c) => c.status === 'owed' && data.is_manager && (
            <FormButton label="Pay" title="Pay commission" okText="Paid" onDone={reload}
              fields={[{ key: 'account', label: 'Paid from', type: 'select', required: true, options: data.cash_accounts }, { key: 'date', label: 'Date', type: 'date' }]}
              run={(v) => call('field', 'dealer_pay_commission', { p_commission: c.id, p_account: v.account, p_date: v.date || null, p_confirm: true })} />
          )} />
      </div>
    </div>
  );
}

const KINDS = [['registration', 'Registration'], ['title_transfer', 'Title / logbook to buyer'], ['title_received', 'Title / logbook received'], ['number_plates', 'Number plates'], ['emissions', 'Emissions or inspection'], ['other', 'Other']];

function Paperwork({ data, reload }: { data: any; reload: () => void }) {
  return (
    <div className="card stack">
      <div className="page-head"><strong>Registration and title paperwork</strong>
        <FormButton label="Add a task" title="Add paperwork" okText="Added" primary onDone={reload}
          fields={[{ key: 'vehicle_id', label: 'Car', type: 'select', required: true, options: data.vehicles }, { key: 'kind', label: 'What', type: 'select', required: true, options: KINDS.map(([value, label]) => ({ value, label })) },
            { key: 'due_on', label: 'Due', type: 'date' }, { key: 'fee', label: 'Fee', type: 'number' }, { key: 'notes', label: 'Notes', type: 'textarea' }]}
          run={(v) => call('field', 'dealer_save_paperwork', { p_id: null, p_data: v })} />
      </div>
      <p className="muted small">Selling a car adds its registration and title tasks automatically, and a trade-in adds getting its title.</p>
      <Table search="Search paperwork" rows={data.paperwork} empty="Nothing to do." cols={[['car', 'Car'], ['deal_number', 'Deal', undefined, true], ['kind', 'What', (p) => KINDS.find(([k]) => k === p.kind)?.[1]], ['status', 'Status'], ['due_on', 'Due', undefined, true], ['late', 'Late', undefined, true], ['reference', 'Reference', undefined, true], ['notes', 'Notes', undefined, true]]}
        actions={(p) => p.status !== 'done' && (
          <FormButton label="Update" title="Update paperwork" okText="Updated" onDone={reload}
            fields={[{ key: 'status', label: 'Status', type: 'select', required: true, options: [{ value: 'to_do', label: 'To do' }, { value: 'sent', label: 'Sent off' }, { value: 'done', label: 'Done' }, { value: 'not_needed', label: 'Not needed' }] },
              { key: 'reference', label: 'Reference number' }, { key: 'notes', label: 'Notes', type: 'textarea' }]}
            initial={{ status: p.status, reference: p.reference }} run={(v) => call('field', 'dealer_save_paperwork', { p_id: p.id, p_data: v })} />
        )} />
    </div>
  );
}

function Listings({ data, reload }: { data: any; reload: () => void }) {
  const { busy, run } = useSubmit();
  const feed = () => run(async () => {
    try {
      const rows: any[] = await call('field', 'dealer_stock_feed');
      const cols = ['stock_number', 'vin', 'registration', 'make', 'model', 'variant', 'year', 'colour', 'mileage', 'price', 'status', 'fuel', 'body', 'engine_litres', 'transmission', 'notes'];
      downloadCsv('stock-feed.csv', [cols, ...rows.map((r) => cols.map((c) => r[c] ?? ''))]);
      reload();
    } catch (err: any) { toast.error('Could not make the feed', { detail: err.message }); }
  });
  return (
    <div className="card stack">
      <div className="page-head"><strong>Where each car is advertised</strong>
        <span style={{ display: 'inline-flex', gap: 6 }}>
          <button disabled={busy} onClick={feed}>Download stock feed (CSV)</button>
          <FormButton label="Record a listing" title="Record a listing" okText="Saved" primary onDone={reload}
            fields={[{ key: 'vehicle_id', label: 'Car', type: 'select', required: true, options: data.vehicles }, { key: 'site', label: 'Website', required: true }, { key: 'price', label: 'Advertised price', type: 'number' },
              { key: 'url', label: 'Link to the advert' }, { key: 'external_ref', label: 'Their advert number' }, { key: 'leads', label: 'Enquiries so far', type: 'number' }]}
            run={(v) => call('field', 'dealer_save_listing', { p_vehicle: v.vehicle_id, p_data: v })} />
        </span>
      </div>
      <p className="muted small">Upload the stock feed to sites that take a CSV feed. Sold cars drop out of the feed and their listings are marked removed.</p>
      <Table search="Search listings" rows={data.listings} empty="No listings recorded." cols={[['car', 'Car'], ['site', 'Website', undefined, true], ['price', 'Price'], ['status', 'Status'], ['listed_on', 'Listed', undefined, true], ['leads', 'Enquiries', undefined, true], ['url', 'Link', (l) => l.url ? <a href={l.url} target="_blank" rel="noreferrer">Open</a> : '', true]]} />
    </div>
  );
}

function Vat({ data, reload }: { data: any; reload: () => void }) {
  const [rate, setRate] = useState(data.vat_rate_id || '');
  const [margin, setMargin] = useState(!!data.use_margin_scheme);
  return (
    <div className="card stack">
      <strong>VAT on car sales</strong>
      <p className="muted small">Standard VAT is added to the price and add-ons. Under the margin scheme the buyer&apos;s invoice shows no VAT; VAT is due on the profit (sale price less what you paid) and is moved from sales to VAT owed when the deal is invoiced. Cars bought with VAT you reclaimed are VAT-qualifying and use standard VAT.</p>
      <div className="form-grid">
        <label>VAT rate<select value={rate} disabled={!data.is_manager} onChange={(e) => setRate(e.target.value)}><option value="">Choose</option>{data.tax_rates.map((r: any) => <option key={r.value} value={r.value}>{r.label}</option>)}</select></label>
        <label style={{ flexDirection: 'row', gap: 8, alignItems: 'center' }}><input type="checkbox" checked={margin} disabled={!data.is_manager} onChange={(e) => setMargin(e.target.checked)} /> I use the margin scheme for used cars</label>
      </div>
      {data.is_manager && <ConfirmButton small={false} label="Save" okText="VAT settings saved" run={() => call('field', 'dealer_save_vat', { p_rate: rate || null, p_margin: margin })} onDone={reload} />}
      {!data.tax_rates.length && <p className="muted small">Add your VAT rate under Accounting, Tax first.</p>}
    </div>
  );
}

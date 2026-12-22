import Link from 'next/link';
import { FormEvent, ReactNode, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav from '@/components/InventoryNav';
import LocationStaff from '@/components/LocationStaff';
import { PriceRule, PriceRuleInputs, ruleFrom } from '@/components/PriceFromCost';
import { inv } from '@/components/RetailKit';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, money } from '@/lib/api';
import { StockControls, docRef, priceFromCost, useStockControls } from '@/lib/stockControls';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/inventory.module.css';

// Approvals, signatures, document numbers, lot and serial numbers, prices and delivery emails (migration 8960)
export default function StockRules() {
  return <AppShell><RulesApp /></AppShell>;
}

function RulesApp() {
  const { controls, error, reload } = useStockControls();
  const [places, setPlaces] = useState<any[]>([]);
  useEffect(() => { api.get('/api/inventory/locations').then(setPlaces).catch(() => setPlaces([])); }, []);
  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Stock rules" line="Who approves stock changes, how documents are numbered, and what happens on its own." />
      <InventoryNav />
      <ErrorNotice title="Could not load the rules" message={error} onRetry={reload} />
      {!controls ? !error && <div className="card"><SkeletonText lines={8} /></div> : (
        <>
          {!controls.can_edit && <p className="muted">Only owners and admins can change these.</p>}
          <RulesForm initial={controls} onSaved={reload} />
          {controls.can_edit && (
            <section className="card stack">
              <div><h2>Who works where</h2><p className="muted">Limit someone to certain warehouses. They can't adjust, count, receive, move or send out stock anywhere else, but they can still see it.
                Invoices and bills are not held up. A transfer needs someone who can work at the place it leaves, and someone at the place it arrives.</p></div>
              <LocationStaff places={places} />
            </section>
          )}
        </>
      )}
    </div>
  );
}

function Section({ title, line, children }: { title: string; line: ReactNode; children: ReactNode }) {
  return <section className="card stack"><div><h2>{title}</h2><p className="muted">{line}</p></div>{children}</section>;
}

function RulesForm({ initial, onSaved }: { initial: StockControls; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState<StockControls>(initial);
  const [price, setPrice] = useState<PriceRule>(ruleFrom(initial));
  const [limit, setLimit] = useState(Number(initial.adjust_limit) ? String(initial.adjust_limit) : '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (changes: Partial<StockControls>) => setForm((old) => ({ ...old, ...changes }));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const { can_edit: _canEdit, ...rest } = form;
        await inv('save_control_settings', { p_data: { ...rest, delivery_note: form.delivery_note || '', adjust_limit: limit || '0', price_basis: price.basis, price_rate: price.rate, price_round: price.round } });
        setError('');
        toast.success('Stock rules saved');
        await onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const check = (field: 'managers_too' | 'approve_counts' | 'sign_approvals' | 'auto_lots' | 'auto_serials' | 'delivery_email', label: string) => (
    <label className="check"><input type="checkbox" checked={form[field]} onChange={(e) => set({ [field]: e.target.checked })} />{label}</label>
  );
  const prefix = (field: 'prefix_delivery' | 'prefix_receipt' | 'prefix_transfer' | 'prefix_adjustment' | 'lot_prefix' | 'serial_prefix', label: string, sample: (p: string) => string) => (
    <label>{label}
      <input required maxLength={12} pattern="[A-Za-z0-9][A-Za-z0-9\/\-]*" title="Letters, numbers, dashes or slashes" value={form[field]} onChange={(e) => set({ [field]: e.target.value.toUpperCase() })} />
      <span className="muted small">Looks like {sample(form[field])}</span>
    </label>
  );
  const dated = (p: string) => `${p}-${new Date().toISOString().slice(2, 10).replace(/-/g, '')}-0001`;
  const example = priceFromCost(10, price.basis, Number(price.rate), price.round);

  return (
    <form onSubmit={submit}>
      <fieldset disabled={!initial.can_edit || busy} className="stack" style={{ border: 0, padding: 0, margin: 0, minWidth: 0 }}>
        <Section title="Approval for stock changes" line={<>Applies to Adjust stock and taking stock out of a lot. Requests wait in <Link href="/dashboard/inventory/adjustments">Stock changes</Link> until an owner or admin decides.</>}>
          <div className="form-grid">
            <label>Which changes need approval
              <select value={form.adjust_approval} onChange={(e) => set({ adjust_approval: e.target.value as StockControls['adjust_approval'] })}>
                <option value="off">None</option>
                <option value="over">Changes over a value</option>
                <option value="all">Every change</option>
              </select>
            </label>
            {form.adjust_approval === 'over' && <label>Worth this much or more, at cost<input type="number" required min="0.01" step="0.01" value={limit} onChange={(e) => setLimit(e.target.value)} />
              <span className="muted small">One person's changes to the same item on the same day are added together</span></label>}
          </div>
          {form.adjust_approval !== 'off' && check('managers_too', 'Owners and admins need someone else to approve theirs too')}
          {check('approve_counts', 'Only owners and admins can apply a stock count')}
          {form.adjust_approval !== 'off' && !form.approve_counts && <p className="muted small">Without this, staff can still change stock through a stock count. Opening stock on a new item is never held.</p>}
          {check('sign_approvals', 'Ask for a signature when approving a stock change or a transfer')}
        </Section>
        <Section title="Document numbers" line="The letters in front of each number. Numbers carry on from where they are. Entries already in the history and the books keep their old letters.">
          <div className="form-grid">
            {prefix('prefix_delivery', 'Delivery notes', (p) => docRef(p, 42))}
            {prefix('prefix_receipt', 'Goods received', (p) => docRef(p, 42))}
            {prefix('prefix_transfer', 'Transfers', (p) => docRef(p, 42))}
            {prefix('prefix_adjustment', 'Stock changes', (p) => docRef(p, 42))}
          </div>
        </Section>
        <Section title="Lot and serial numbers" line="Numbers are made when goods come in. A lot number you type yourself is always kept.">
          {check('auto_lots', 'Make a lot number when none is typed')}
          {check('auto_serials', 'Make a serial number for each unit of items that use serials')}
          <div className="form-grid">
            {prefix('lot_prefix', 'Lot numbers start with', dated)}
            {prefix('serial_prefix', 'Serial numbers start with', dated)}
          </div>
        </Section>
        <Section title="Prices from cost" line="Your usual rate. It's offered when you add or edit an item, and when you price several at once. Nothing changes on its own.">
          <div className="form-grid"><PriceRuleInputs rule={price} onChange={setPrice} /></div>
          {example !== null && <p className="muted">An item that costs {money(10)} would sell for {money(example)}.</p>}
        </Section>
        <Section title="Delivery emails" line="Tells the customer when their delivery note is marked delivered, with the goods, carrier and tracking number. One email for each delivery note.">
          {check('delivery_email', 'Email the customer when a delivery goes out')}
          {form.delivery_email && <label>Add a line to every email<textarea rows={2} maxLength={500} placeholder="Optional, e.g. Please check your goods within 2 days" value={form.delivery_note || ''} onChange={(e) => set({ delivery_note: e.target.value })} /></label>}
        </Section>
        <ErrorNotice message={error} />
        {initial.can_edit && <div className="form-actions"><button className="primary" aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save rules'}</button></div>}
      </fieldset>
    </form>
  );
}

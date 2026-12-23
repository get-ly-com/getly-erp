import { FormEvent, useState } from 'react';
import type { InvoiceSetting } from '@/components/CommissionInvoices';
import Modal from '@/components/Modal';
import { hr } from '@/components/RetailKit';
import { money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

// Adds or changes a commission rule: who, what it covers, and how it pays (migrations 8905 and 9350)

type Pays = 'percent' | 'ladder' | 'fixed' | 'profit';
type Step = { from: number; rate: number };
export type Rule = {
  id: string;
  who: string;
  user_id: string | null;
  applies_to: string;
  target: string | null;
  item_id: string | null;
  service_id: string | null;
  min_target_pct: number | null;
  rate_pct: number;
  active: boolean;
  // Missing on a database without 9350
  pays?: Pays;
  fixed_amount?: number | null;
  steps?: Step[] | null;
};
type Named = { id: string; name: string };
export type RuleChoices = {
  currency: string;
  invoices?: InvoiceSetting;
  ways_to_pay?: boolean;
  team: Named[];
  items: Named[];
  services: Named[];
};
type FormStep = { key: number; from: string; rate: string };

export const COVERS: Record<string, string> = {
  all: 'All sales',
  products: 'All products',
  services: 'All services',
  item: 'One product',
  service: 'One service',
  field: 'Field jobs',
  invoices: 'Invoices',
  first_order: "A new customer's first order",
};
const PAYS: Record<Pays, string> = {
  percent: 'A percentage of the sale',
  ladder: 'A ladder: a higher rate as sales grow',
  fixed: 'A fixed amount',
  profit: 'A percentage of the profit',
};
const PER: Record<string, string> = {
  all: 'product unit, booking, field job or invoice',
  products: 'unit',
  item: 'unit',
  services: 'booking',
  service: 'booking',
  field: 'field job',
  invoices: 'invoice',
  first_order: 'new customer',
};
const MAX_STEPS = 10;

/** What a rule pays, in a few words: "5%", "25.00 per invoice", "2%, then 5% from 10,000.00". */
export function rulePays(rule: Rule, currency: string) {
  const amount = (value: number) => money(Number(value), currency);
  if (rule.pays === 'fixed') return `${amount(rule.fixed_amount || 0)} per ${PER[rule.applies_to]}`;
  if (rule.pays === 'ladder')
    return (rule.steps || [])
      .map((step, i) => (i === 0 ? `${Number(step.rate)}%` : `then ${Number(step.rate)}% from ${amount(step.from)}`))
      .join(', ');
  if (rule.pays === 'profit') return `${Number(rule.rate_pct)}% of profit`;
  return `${Number(rule.rate_pct)}%`;
}

const text = (value: number | null | undefined) => (value == null ? '' : String(Number(value)));

export default function CommissionRuleForm({
  rule,
  data,
  onClose,
  onDone,
}: {
  rule: Partial<Rule>;
  data: RuleChoices;
  onClose: () => void;
  onDone: () => void;
}) {
  const [form, setForm] = useState({
    user_id: rule.user_id || '',
    applies_to: rule.applies_to || 'all',
    item_id: rule.item_id || '',
    service_id: rule.service_id || '',
    pays: rule.pays || ('percent' as Pays),
    rate_pct: rule.pays === 'fixed' || rule.pays === 'ladder' ? '' : text(rule.rate_pct),
    fixed_amount: text(rule.fixed_amount),
    min_target_pct: text(rule.min_target_pct),
    active: rule.active ?? true,
  });
  const [steps, setSteps] = useState<FormStep[]>(() =>
    (
      rule.steps || [
        { from: 0, rate: null },
        { from: null, rate: null },
      ]
    ).map((step, i) => ({
      key: i,
      from: text(step.from),
      rate: text(step.rate),
    })),
  );
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  // An older database would drop what it does not know and save the rule as one that always applies, or as a plain percentage
  const hasTargets = Boolean(data.invoices);
  const hasWays = Boolean(data.ways_to_pay);
  const bonus = form.applies_to === 'first_order';
  const pays: Pays = bonus ? 'fixed' : form.pays;
  const covers = Object.entries(COVERS).filter(
    ([key]) => (hasTargets || key !== 'invoices') && (hasWays || key !== 'first_order'),
  );
  const setStep = (key: number, change: Partial<FormStep>) =>
    setSteps((before) => before.map((step) => (step.key === key ? { ...step, ...change } : step)));
  const addStep = () =>
    setSteps((before) => [...before, { key: Math.max(...before.map((s) => s.key)) + 1, from: '', rate: '' }]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const { pays: _, fixed_amount, ...basic } = form;
        const ways = hasWays ? { pays, fixed_amount, steps: steps.map(({ from, rate }) => ({ from, rate })) } : {};
        await hr('save_commission_rule', { p_id: rule.id || null, p_data: { ...basic, ...ways } });
        onDone();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={rule.id ? 'Edit commission rule' : 'Add a commission rule'} onClose={onClose}>
      <form onSubmit={submit}>
        <label>
          Who
          <select value={form.user_id} onChange={(e) => setForm({ ...form, user_id: e.target.value })}>
            <option value="">Everyone</option>
            {data.team.map((person) => (
              <option key={person.id} value={person.id}>
                {person.name}
              </option>
            ))}
          </select>
        </label>
        <label>
          Covers
          <select value={form.applies_to} onChange={(e) => setForm({ ...form, applies_to: e.target.value })}>
            {covers.map(([key, label]) => (
              <option key={key} value={key}>
                {label}
              </option>
            ))}
          </select>
        </label>
        {form.applies_to === 'item' && (
          <label>
            Product
            <select required value={form.item_id} onChange={(e) => setForm({ ...form, item_id: e.target.value })}>
              <option value="">Choose a product</option>
              {data.items.map((item) => (
                <option key={item.id} value={item.id}>
                  {item.name}
                </option>
              ))}
            </select>
          </label>
        )}
        {form.applies_to === 'service' && (
          <label>
            Service
            <select required value={form.service_id} onChange={(e) => setForm({ ...form, service_id: e.target.value })}>
              <option value="">Choose a service</option>
              {data.services.map((service) => (
                <option key={service.id} value={service.id}>
                  {service.name}
                </option>
              ))}
            </select>
          </label>
        )}
        {bonus && (
          <p className="muted small">
            Paid on top of the normal commission, once per customer, when their first invoice in ErpJoy is paid in full.
            It goes to whoever made that sale, from the month you add this rule or switch it back on. Walk-in sales do
            not count. If the customer gets all their money back, the bonus is taken off the next statement.
          </p>
        )}
        {hasWays && !bonus && (
          <label>
            Pays
            <select value={form.pays} onChange={(e) => setForm({ ...form, pays: e.target.value as Pays })}>
              {Object.entries(PAYS).map(([key, label]) => (
                <option key={key} value={key}>
                  {label}
                </option>
              ))}
            </select>
          </label>
        )}
        {(pays === 'percent' || pays === 'profit') && (
          <label>
            {pays === 'profit' ? 'Share of the profit (%)' : 'Rate (%)'}
            <input
              required
              type="number"
              min="0"
              max="100"
              step="0.01"
              value={form.rate_pct}
              onChange={(e) => setForm({ ...form, rate_pct: e.target.value })}
            />
          </label>
        )}
        {pays === 'profit' && (
          <p className="muted small">
            Profit is the sale before tax, less what the products cost. A sale with no known cost earns nothing, so add
            costs to your products first. Work and other lines without a cost are left out.
          </p>
        )}
        {pays === 'fixed' && (
          <label>
            Amount per {PER[form.applies_to]} ({data.currency})
            <input
              required
              type="number"
              min="0.01"
              step="0.01"
              value={form.fixed_amount}
              onChange={(e) => setForm({ ...form, fixed_amount: e.target.value })}
            />
          </label>
        )}
        {pays === 'ladder' && (
          <fieldset
            style={{
              border: 0,
              padding: 0,
              margin: 'var(--s-3) 0',
              minWidth: 0,
              display: 'grid',
              gap: 'var(--s-3)',
              justifyItems: 'start',
            }}
          >
            <legend>Steps</legend>
            <p className="muted small">
              Each part of a person&apos;s sales in a month earns its own rate. The next month starts again from the
              first step.
            </p>
            {steps.map((step, i) => (
              <div key={step.key} style={{ display: 'flex', gap: 'var(--s-3)', alignItems: 'end' }}>
                <label>
                  {i === 0 ? 'Sales from' : 'Then from'} ({data.currency})
                  <input
                    required
                    type="number"
                    min="0"
                    step="0.01"
                    readOnly={i === 0}
                    value={step.from}
                    onChange={(e) => setStep(step.key, { from: e.target.value })}
                  />
                </label>
                <label>
                  Rate (%)
                  <input
                    required
                    type="number"
                    min="0"
                    max="100"
                    step="0.01"
                    value={step.rate}
                    onChange={(e) => setStep(step.key, { rate: e.target.value })}
                  />
                </label>
                {i > 0 && steps.length > 2 && (
                  <button
                    type="button"
                    className="small ghost"
                    aria-label={`Remove step ${i + 1}`}
                    onClick={() => setSteps((before) => before.filter((s) => s.key !== step.key))}
                  >
                    Remove
                  </button>
                )}
              </div>
            ))}
            {steps.length < MAX_STEPS && (
              <button type="button" className="small" onClick={addStep}>
                Add a step
              </button>
            )}
          </fieldset>
        )}
        {hasTargets && !bonus && (
          <>
            <label>
              Only from this share of the sales target (%)
              <input
                type="number"
                min="1"
                max="1000"
                step="0.01"
                placeholder="Always"
                value={form.min_target_pct}
                onChange={(e) => setForm({ ...form, min_target_pct: e.target.value })}
              />
            </label>
            <p className="muted small">
              Leave it empty to apply always. With 100, the rule starts once paid and forecast sales reach the
              month&apos;s target in CRM &gt; Sales targets, and covers that whole month.
            </p>
          </>
        )}
        {form.applies_to === 'invoices' && data.invoices?.now === 'off' && (
          <p className="muted small">Invoices do not earn commission yet. Turn that on at the top of the page.</p>
        )}
        <label className="check">
          <input
            type="checkbox"
            checked={form.active}
            onChange={(e) => setForm({ ...form, active: e.target.checked })}
          />{' '}
          On
        </label>
        {error && (
          <p className="error" role="alert">
            {error}
          </p>
        )}
        <div className="form-actions">
          <button className="primary" disabled={busy}>
            Save
          </button>
          <button type="button" onClick={onClose}>
            Cancel
          </button>
        </div>
      </form>
    </Modal>
  );
}

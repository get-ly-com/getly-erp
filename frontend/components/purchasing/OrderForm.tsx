import { FormEvent, useEffect, useRef, useState } from 'react';
import CurrencyFields from '@/components/CurrencyFields';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import PreparedNote from '@/components/PreparedNote';
import { RecordFieldInputs, useRecordFields } from '@/components/RecordCustomFields';
import OrderDetailsFields, {
  detailsOf,
  detailsToSave,
  type OrderDetails,
} from '@/components/purchasing/OrderDetailsFields';
import { StockLinePicker, useItemUnits, useStockItems } from '@/components/StockUnits';
import { toast } from '@/components/Toast';
import { api, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { blankLine, isShipping, orderTotals, toSavedLine, type OrderOptions } from '@/lib/purchaseOrder';
import useSubmit from '@/lib/useSubmit';

// New and edited purchase orders. Without the order options (migration 9160 not applied) it saves the basic order.

export default function OrderForm({
  initial,
  vendors,
  accounts,
  taxRates,
  costCenters,
  options,
  onClose,
  onSaved,
}: {
  initial: any;
  vendors: any[];
  accounts: any[];
  taxRates: any[];
  costCenters: any[];
  options: OrderOptions | null;
  onClose: () => void;
  onSaved: () => void;
}) {
  const [form, setForm] = useState<any>(initial);
  const [details, setDetails] = useState<OrderDetails>(() => detailsOf(initial));
  const [discountAll, setDiscountAll] = useState('');
  const custom = useRecordFields('purchase_order', initial.id);
  // If a custom field is refused after the order is saved, saving again changes that order instead of making a second one
  const savedOrder = useRef<string | null>(initial.id || null);
  const [error, setError] = useState('');
  const set = (field: string, value: unknown) => setForm({ ...form, [field]: value });

  const setLine = (index: number, field: string, value: string) =>
    set(
      'line_items',
      form.line_items.map((line: any, i: number) => (i === index ? { ...line, [field]: value } : line)),
    );
  // Stock item and the unit it is bought in (case of 12 and so on); stock still arrives in base units
  const stockItems = useStockItems();
  const itemUnits = useItemUnits();
  const stockAccountId = accounts.find((account) => account.code === '1400')?.id;
  const setLineFields = (index: number, changes: any) =>
    set(
      'line_items',
      form.line_items.map((line: any, i: number) => (i === index ? { ...line, ...changes } : line)),
    );

  const totals = orderTotals(form.line_items, taxRates);
  const show = (amount: number) => money(amount, form.currency || undefined);
  const shippingIndex = form.line_items.findIndex(isShipping);
  const goodsCount = form.line_items.filter((line: any) => !isShipping(line)).length;
  const freightAccount =
    accounts.find((account) => account.type === 'expense' && /freight|shipping|carriage|delivery/i.test(account.name))
      ?.id || '';
  const addShipping = () =>
    set('line_items', [
      ...form.line_items,
      { ...blankLine, kind: 'shipping', description: 'Shipping', account_id: freightAccount },
    ]);
  const applyDiscount = () =>
    set(
      'line_items',
      form.line_items.map((line: any) => (isShipping(line) ? line : { ...line, discount_pct: discountAll })),
    );

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      const { id, vendor_id, order_date, expected_date, notes, currency, exchange_rate, line_items } = form;
      try {
        if (options) {
          const savedId = await rpc<string>('accounting', 'save_purchase_order_full', {
            p_order: savedOrder.current,
            p_vendor: vendor_id,
            p_date: order_date,
            p_expected: expected_date || null,
            p_currency: currency || null,
            p_rate: Number(exchange_rate) || null,
            p_lines: line_items.map(toSavedLine),
            p_notes: notes || null,
            p_details: detailsToSave(details),
          });
          savedOrder.current = savedId;
          await custom.save(savedId);
        } else {
          await api.post('/api/accounting/purchase-orders', {
            id,
            vendor_id,
            order_date,
            expected_date,
            notes,
            currency,
            exchange_rate,
            line_items: line_items.map(toSavedLine),
          });
        }
        await onSaved();
        toast.success(id ? 'Order saved' : 'Order created', {
          detail: `${show(totals.total)} with ${vendors.find((vendor) => vendor.id === vendor_id)?.name || 'your vendor'}`,
        });
        onClose();
      } catch (err: any) {
        setError(err.message);
        if (savedOrder.current && !id) onSaved();
      }
    });
  };

  return (
    <Modal title={form.po_number ? `Edit ${form.po_number}` : 'New purchase order'} onClose={onClose}>
      <form onSubmit={submit}>
        <PreparedNote show={Boolean(form._prepared)} note={form._notes?.join(' ')} />
        <div className="form-grid">
          <label>
            Vendor
            <select required value={form.vendor_id} onChange={(e) => set('vendor_id', e.target.value)}>
              <option value="">Choose a vendor</option>
              {vendors
                .filter((vendor) => vendor.is_active || vendor.id === form.vendor_id)
                .map((vendor) => (
                  <option key={vendor.id} value={vendor.id}>
                    {vendor.name}
                  </option>
                ))}
            </select>
          </label>
          <label>
            Order date
            <input required type="date" value={form.order_date} onChange={(e) => set('order_date', e.target.value)} />
          </label>
          <label>
            Expected
            <input type="date" value={form.expected_date} onChange={(e) => set('expected_date', e.target.value)} />
          </label>
          <CurrencyFields
            currency={form.currency}
            rate={form.exchange_rate}
            locked={false}
            onChange={(currency, exchange_rate) => setForm((current: any) => ({ ...current, currency, exchange_rate }))}
          />
        </div>
        <div className="lines">
          {form.line_items.map((line: any, index: number) =>
            isShipping(line) ? null : (
              <div key={index}>
                <div className={options ? 'order-line with-discount' : 'order-line'}>
                  <input
                    required
                    aria-label="Description"
                    placeholder="Description"
                    value={line.description}
                    onChange={(e) => setLine(index, 'description', e.target.value)}
                  />
                  <select
                    required
                    aria-label="Account"
                    value={line.account_id}
                    onChange={(e) => setLine(index, 'account_id', e.target.value)}
                  >
                    <option value="">Account</option>
                    {accounts.map((account) => (
                      <option key={account.id} value={account.id}>
                        {account.code} {account.name}
                      </option>
                    ))}
                  </select>
                  <input
                    required
                    aria-label="Quantity"
                    type="number"
                    min="0.01"
                    step="0.01"
                    value={line.quantity}
                    onChange={(e) => setLine(index, 'quantity', e.target.value)}
                  />
                  <input
                    required
                    aria-label="Unit price"
                    placeholder="Price"
                    type="number"
                    min="0"
                    step="0.01"
                    value={line.unit_price}
                    onChange={(e) => setLine(index, 'unit_price', e.target.value)}
                  />
                  {options && (
                    <input
                      aria-label="Discount percent"
                      title="Discount percent"
                      placeholder="Disc %"
                      type="number"
                      min="0"
                      max="100"
                      step="0.01"
                      value={line.discount_pct ?? ''}
                      onChange={(e) => setLine(index, 'discount_pct', e.target.value)}
                    />
                  )}
                  <select
                    aria-label="Tax"
                    value={line.tax_rate_id || ''}
                    onChange={(e) => setLine(index, 'tax_rate_id', e.target.value)}
                  >
                    <option value="">No tax</option>
                    {taxRates
                      .filter((rate) => rate.is_active || rate.id === line.tax_rate_id)
                      .map((rate) => (
                        <option key={rate.id} value={rate.id}>
                          {rate.name}
                        </option>
                      ))}
                  </select>
                  <select
                    aria-label="Cost center"
                    value={line.cost_center_id || ''}
                    onChange={(e) => setLine(index, 'cost_center_id', e.target.value)}
                  >
                    <option value="">No center</option>
                    {costCenters
                      .filter((center) => center.is_active || center.id === line.cost_center_id)
                      .map((center) => (
                        <option key={center.id} value={center.id}>
                          {center.code} {center.name}
                        </option>
                      ))}
                  </select>
                  <button
                    type="button"
                    aria-label="Remove line"
                    disabled={goodsCount === 1}
                    onClick={() =>
                      set(
                        'line_items',
                        form.line_items.filter((_: any, i: number) => i !== index),
                      )
                    }
                  >
                    ×
                  </button>
                </div>
                <StockLinePicker
                  line={line}
                  items={stockItems}
                  units={itemUnits}
                  stockAccountId={stockAccountId}
                  onChange={(changes) => setLineFields(index, changes)}
                />
              </div>
            ),
          )}
        </div>
        {shippingIndex >= 0 && (
          <div className="form-grid" style={{ margin: '8px 0' }}>
            <label>
              Shipping fee
              <input
                required
                type="number"
                min="0"
                step="0.01"
                value={form.line_items[shippingIndex].unit_price}
                onChange={(e) => setLine(shippingIndex, 'unit_price', e.target.value)}
              />
            </label>
            <label>
              Shipping account
              <select
                required
                value={form.line_items[shippingIndex].account_id}
                onChange={(e) => setLine(shippingIndex, 'account_id', e.target.value)}
              >
                <option value="">Account</option>
                {accounts
                  .filter((account) => account.code !== '1400')
                  .map((account) => (
                    <option key={account.id} value={account.id}>
                      {account.code} {account.name}
                    </option>
                  ))}
              </select>
            </label>
            <label>
              Tax on shipping
              <select
                value={form.line_items[shippingIndex].tax_rate_id || ''}
                onChange={(e) => setLine(shippingIndex, 'tax_rate_id', e.target.value)}
              >
                <option value="">No tax</option>
                {taxRates
                  .filter((rate) => rate.is_active || rate.id === form.line_items[shippingIndex].tax_rate_id)
                  .map((rate) => (
                    <option key={rate.id} value={rate.id}>
                      {rate.name}
                    </option>
                  ))}
              </select>
            </label>
          </div>
        )}
        <div className="row-actions" style={{ flexWrap: 'wrap', justifyContent: 'flex-start' }}>
          <button type="button" onClick={() => set('line_items', [...form.line_items, blankLine])}>
            Add line
          </button>
          {options &&
            (shippingIndex < 0 ? (
              <button type="button" onClick={addShipping}>
                Add shipping fee
              </button>
            ) : (
              <button
                type="button"
                onClick={() =>
                  set(
                    'line_items',
                    form.line_items.filter((line: any) => !isShipping(line)),
                  )
                }
              >
                Remove shipping fee
              </button>
            ))}
          {options && goodsCount > 1 && (
            <>
              <input
                aria-label="Discount percent for every line"
                placeholder="Disc %"
                type="number"
                min="0"
                max="100"
                step="0.01"
                style={{ width: 80 }}
                value={discountAll}
                onChange={(e) => setDiscountAll(e.target.value)}
              />
              <button type="button" disabled={discountAll === ''} onClick={applyDiscount}>
                Apply to every line
              </button>
            </>
          )}
        </div>
        <p>
          Subtotal {show(totals.goods)}
          {totals.discount > 0 && <> · Discount -{show(totals.discount)}</>}
          {totals.shipping > 0 && <> · Shipping {show(totals.shipping)}</>} · Tax {show(totals.tax)} · Total:{' '}
          <strong>{show(totals.total)}</strong>
        </p>
        <BudgetCheck form={{ ...form, line_items: form.line_items.map(toSavedLine) }} />
        {options && <OrderDetailsFields value={details} options={options} onChange={setDetails} />}
        {options && <RecordFieldInputs custom={custom} />}
        <label>
          Notes
          <textarea rows={2} value={form.notes} onChange={(e) => set('notes', e.target.value)} />
        </label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} className="primary">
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

// Remaining budget for each fund and account on the order, before it is sent (public sector budget control).
// Shows only for lines whose cost center belongs to a fund.
function BudgetCheck({ form }: { form: any }) {
  const [check, setCheck] = useState<any | null>(null);
  const key = JSON.stringify([
    form.order_date,
    form.exchange_rate,
    form.line_items.map((l: any) => [l.account_id, l.cost_center_id, l.quantity, l.unit_price]),
  ]);
  useEffect(() => {
    const lines = form.line_items.filter((l: any) => l.account_id && l.cost_center_id);
    if (lines.length === 0) {
      setCheck(null);
      return;
    }
    const timer = setTimeout(() => {
      rpc('accounting', 'ps_po_budget_preview', {
        p_date: form.order_date || today(),
        p_lines: lines,
        p_order: form.id || null,
        p_rate: Number(form.exchange_rate) || 1,
      }).then(setCheck, () => setCheck(null));
    }, 400);
    return () => clearTimeout(timer);
  }, [key]);
  if (!check || check.lines.length === 0) return null;
  return (
    <div className="card" aria-live="polite">
      <strong>Budget left for {check.fiscal_year}</strong>
      <table>
        <thead>
          <tr>
            <th>Fund · account</th>
            <th className="num">Left now</th>
            <th className="num">This order</th>
            <th className="num">Left after</th>
          </tr>
        </thead>
        <tbody>
          {check.lines.map((l: any) => (
            <tr key={l.fund + l.account}>
              <td>
                {l.fund} · {l.account}
              </td>
              <td className="num">{l.no_budget ? 'No budget' : money(l.available)}</td>
              <td className="num">{money(l.this_order)}</td>
              <td className="num">
                {l.no_budget ? '—' : <span className={l.over ? 'error' : ''}>{money(l.left_after)}</span>}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
      {check.lines.some((l: any) => l.over || l.no_budget) && (
        <p
          className={
            check.control_on && (check.block_overspend || check.require_appropriation) ? 'error small' : 'muted small'
          }
        >
          {!check.control_on
            ? 'Budget control is off, so this order can still be sent.'
            : check.lines.some((l: any) => l.over) && check.block_overspend
              ? 'This order goes over budget and will be refused when sent for approval. Ask for a budget transfer first.'
              : check.lines.some((l: any) => l.no_budget) && check.require_appropriation
                ? 'There is no budget line for this fund and account, so the order will be refused.'
                : 'This order goes over budget. It will be allowed and recorded as an overspend.'}
        </p>
      )}
    </div>
  );
}

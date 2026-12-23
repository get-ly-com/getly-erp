import { useState } from 'react';
import { INCOTERMS } from '@/lib/proforma';
import { parseTags, type OrderOptions } from '@/lib/purchaseOrder';

// Delivery, payment and terms on a purchase order (migration 9160). Tags are for the company only and are never printed.

export type OrderDetails = {
  ship_to: string;
  payment_terms: string;
  incoterm: string;
  incoterm_place: string;
  terms: string;
  tags: string;
};

export const detailsOf = (order: any): OrderDetails => ({
  ship_to: order.ship_to || '',
  payment_terms: order.payment_terms || '',
  incoterm: order.incoterm || '',
  incoterm_place: order.incoterm_place || '',
  terms: order.terms || '',
  tags: (order.tags || []).join(', '),
});

export const detailsToSave = (details: OrderDetails) => ({ ...details, tags: parseTags(details.tags) });

export default function OrderDetailsFields({
  value,
  options,
  onChange,
}: {
  value: OrderDetails;
  options: OrderOptions;
  onChange: (value: OrderDetails) => void;
}) {
  const [typed, setTyped] = useState(
    Boolean(value.ship_to) && !options.addresses.some((a) => a.address === value.ship_to),
  );
  const set = (patch: Partial<OrderDetails>) => onChange({ ...value, ...patch });
  const chosenTags = parseTags(value.tags);
  const unused = options.tags
    .filter((tag) => !chosenTags.some((t) => t.toLowerCase() === tag.toLowerCase()))
    .slice(0, 8);

  return (
    <>
      <div className="form-grid" style={{ marginTop: 12 }}>
        <label>
          Deliver to
          <select
            value={typed ? 'other' : value.ship_to}
            onChange={(e) => {
              const other = e.target.value === 'other';
              setTyped(other);
              set({ ship_to: other ? '' : e.target.value });
            }}
          >
            <option value="">Not set</option>
            {options.addresses.map((a) => (
              <option key={`${a.label}${a.address}`} value={a.address}>
                {a.label}
              </option>
            ))}
            <option value="other">Another address</option>
          </select>
        </label>
        <label>
          Payment terms
          <input
            maxLength={200}
            placeholder="30 days after invoice"
            value={value.payment_terms}
            onChange={(e) => set({ payment_terms: e.target.value })}
          />
        </label>
        <label>
          Delivery terms
          <select
            value={value.incoterm}
            onChange={(e) =>
              set({ incoterm: e.target.value, incoterm_place: e.target.value ? value.incoterm_place : '' })
            }
          >
            <option value="">Not set</option>
            {INCOTERMS.map((term) => (
              <option key={term.id} value={term.id}>
                {term.label}
              </option>
            ))}
          </select>
        </label>
        {value.incoterm && (
          <label>
            Place
            <input
              maxLength={120}
              placeholder="Port or city"
              value={value.incoterm_place}
              onChange={(e) => set({ incoterm_place: e.target.value })}
            />
          </label>
        )}
        <label>
          Tags
          <input placeholder="Office, Urgent" value={value.tags} onChange={(e) => set({ tags: e.target.value })} />
        </label>
      </div>
      {typed ? (
        <label>
          Delivery address
          <textarea rows={2} maxLength={500} value={value.ship_to} onChange={(e) => set({ ship_to: e.target.value })} />
        </label>
      ) : (
        value.ship_to && <p className="muted small wrap">{value.ship_to}</p>
      )}
      {unused.length > 0 && (
        <p className="small">
          <span className="muted">Used before:</span>{' '}
          {unused.map((tag) => (
            <button
              key={tag}
              type="button"
              className="link"
              style={{ marginRight: 8 }}
              onClick={() => set({ tags: [...chosenTags, tag].join(', ') })}
            >
              {tag}
            </button>
          ))}
        </p>
      )}
      <label>
        Terms and conditions
        <textarea rows={3} maxLength={4000} value={value.terms} onChange={(e) => set({ terms: e.target.value })} />
      </label>
      {!value.terms && options.terms && (
        <button type="button" className="link" onClick={() => set({ terms: options.terms || '' })}>
          Use the terms from the last order
        </button>
      )}
    </>
  );
}

import { useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { SkeletonTable } from '@/components/Skeleton';
import { RentalItemForm, priceLine } from '@/components/SubscriptionRentals';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/subscriptions.module.css';

export default function RentalItems() {
  return <AppShell><ItemsApp /></AppShell>;
}

// save_rental_item replaces the whole row, so archiving sends the item back as it is
const asData = (item: any, active: boolean) => ({
  name: item.name, description: item.description || '', units: String(item.units), item_id: item.item_id, tax_rate_id: item.tax_rate_id,
  price_hour: item.price_hour ?? '', price_day: item.price_day ?? '', price_week: item.price_week ?? '', price_month: item.price_month ?? '',
  deposit: item.deposit ?? '', late_fee_per_day: item.late_fee_per_day ?? '', is_active: active
});

function ItemsApp() {
  const canEdit = useAccount()?.canEdit;
  const [items, setItems] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setItems(await rpc<any[]>('billing', 'list_rental_items'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const setActive = (item: any, active: boolean) => run(async () => {
    try {
      await rpc('billing', 'save_rental_item', { p_id: item.id, p_data: asData(item, active) });
      await load();
      toast.success(active ? 'Item restored' : 'Item archived', {
        detail: active ? `${item.name} can be booked again.` : `${item.name} can’t be booked. Existing bookings stay.`,
        action: { label: 'Undo', onClick: () => setActive({ ...item, is_active: active }, !active) }
      });
    } catch (err: any) {
      toast.error('Could not change the item', { detail: err.message });
    }
  });

  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Rental items</h1>
          <p className="muted">The equipment you lend out, how many you own, and what it costs to rent.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setEditing({})}><Icon name="plus" size={16} /> New rental item</button>}
      </div>

      <ErrorNotice title="Could not load rental items" message={error} onRetry={load} />

      {!items ? (error ? null : <SkeletonTable rows={4} columns={5} />) : items.length === 0 ? (
        <div className="card">
          <EmptyState icon="item" title="No rental items yet" line="Add something you lend out, like a coffee machine or a printer. Then book it to customers on the Rentals page."
            action={canEdit ? { label: 'New rental item', onClick: () => setEditing({}) } : undefined} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Item</th><th>Prices</th><th className="num">Deposit</th><th className="num">Late fee</th><th>Out now</th><th /></tr></thead>
            <tbody>
              {items.map((item) => (
                <tr key={item.id} style={item.is_active ? undefined : { opacity: 0.7 }}>
                  <td className="wrap">
                    <div className={s.name}>
                      <strong>{item.name}</strong>
                      <span className={s.sub}>{item.description || `${item.units} owned`}</span>
                    </div>
                  </td>
                  <td className="wrap">{priceLine(item)}</td>
                  <td className="num">{Number(item.deposit) ? money(item.deposit) : <span className="muted">—</span>}</td>
                  <td className="num">{Number(item.late_fee_per_day) ? `${money(item.late_fee_per_day)}/day` : <span className="muted">—</span>}</td>
                  <td>
                    {item.is_active ? (
                      <span className={`badge ${item.out_now >= item.units ? 'overdue' : item.out_now ? 'in_progress' : 'active'}`}>{item.out_now} of {item.units} out</span>
                    ) : <span className="badge archived">Archived</span>}
                  </td>
                  <td>
                    {canEdit && (
                      <div className="row-actions">
                        <button type="button" onClick={() => setEditing(item)} aria-label={`Edit ${item.name}`}>Edit</button>
                        <button type="button" className="ghost" disabled={busy} onClick={() => setActive(item, !item.is_active)}>{item.is_active ? 'Archive' : 'Restore'}</button>
                      </div>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {editing && <RentalItemForm item={editing.id ? editing : undefined} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}

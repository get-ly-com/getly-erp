import AppShell from '@/components/AppShell';
import CustomerEmailSettings, { EmailKind } from '@/components/CustomerEmailSettings';
import ShopNav from '@/components/ShopNav';

const KINDS: EmailKind[] = [
  {
    key: 'confirmation',
    title: 'Order confirmation',
    line: 'Sent when an online order is placed, with the items, the total, how to pay and a link to track the order. Card orders are confirmed once the payment goes through.'
  },
  {
    key: 'shipped',
    title: 'Order shipped',
    line: 'Sent when an order is marked shipped or a courier label is booked, with the tracking details and the tracking link. Click and collect orders get the ready to collect message instead.'
  }
];

export default function ShopEmails() {
  return (
    <AppShell>
      <CustomerEmailSettings
        schema="commerce"
        fns={{ get: 'order_email_settings_get', save: 'order_email_settings_save', preview: 'order_email_preview' }}
        nav={<ShopNav />}
        title="Order emails"
        intro="The emails shoppers get automatically from your online shop. Each one goes out once per order."
        kinds={KINDS}
        recordHref={(r) => `/dashboard/shop/orders?id=${r.record_id}`}
        refLabel={(r) => `Order #${r.ref}`}
      />
    </AppShell>
  );
}

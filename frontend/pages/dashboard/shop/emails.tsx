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
  },
  {
    key: 'out_for_delivery',
    title: 'Out for delivery',
    line: 'Sent when you or a courier import marks the shipment out for delivery, so the shopper knows it arrives today. Reminds them to have the money ready for cash on delivery.'
  },
  {
    key: 'delivered',
    title: 'Delivered',
    line: 'Sent when the shipment is marked delivered, with a line inviting them to reply if anything is wrong.'
  },
  {
    key: 'failed_delivery',
    title: 'Delivery failed',
    line: 'Sent when a delivery attempt fails, with the reason you or the courier gave and a request to reply to arrange another try.'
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

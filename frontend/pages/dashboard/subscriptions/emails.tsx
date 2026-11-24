import AppShell from '@/components/AppShell';
import CustomerEmailSettings, { EmailKind } from '@/components/CustomerEmailSettings';
import SubscriptionsNav from '@/components/SubscriptionsNav';

const KINDS: EmailKind[] = [
  {
    key: 'trial_ending',
    title: 'Trial ending',
    line: 'Reminds the customer when their free trial ends and what they will pay after it, with a link to manage the subscription.',
    days: { key: 'trial_days', label: 'Days before the trial ends', min: 1, max: 30 }
  },
  {
    key: 'renewal',
    title: 'Renewal coming up',
    line: 'Tells the customer their subscription is about to renew and for how much, so they can change or cancel in time.',
    days: { key: 'renewal_days', label: 'Days before it renews', min: 1, max: 60 },
    extra: { key: 'renewal_yearly_only', label: 'Only for yearly subscriptions' }
  },
  {
    key: 'payment_failed',
    title: 'Payment overdue',
    line: 'Sent when a subscription turns past due because its invoice is still unpaid, with a link to pay the invoice online.'
  },
  {
    key: 'plan_change',
    title: 'Plan changed',
    line: 'Confirms an upgrade or downgrade, the new price, and any extra charge or credit for the rest of the period.'
  }
];

export default function SubscriptionEmails() {
  return (
    <AppShell>
      <CustomerEmailSettings
        schema="billing"
        fns={{ get: 'sub_email_settings_get', save: 'sub_email_settings_save', preview: 'sub_email_preview' }}
        nav={<SubscriptionsNav />}
        title="Subscription emails"
        intro="The emails your subscribers get automatically about their trial, renewals, overdue payments and plan changes."
        kinds={KINDS}
        recordHref={(r) => `/dashboard/subscriptions/${r.record_id}`}
        refLabel={(r) => r.ref}
      />
    </AppShell>
  );
}

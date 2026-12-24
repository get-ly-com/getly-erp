import { useState } from 'react';
import { EnvTabs, Tabs } from '@/components/admin/AdminKit';
import { PlatformPage } from '@/components/admin/PlatformGate';
import BillingCheck from '@/components/admin/money/BillingCheck';
import ContractHistory from '@/components/admin/money/ContractHistory';
import Contracts from '@/components/admin/money/Contracts';
import CostEntry from '@/components/admin/money/CostEntry';
import CustomerCosts from '@/components/admin/money/CustomerCosts';
import DiscountCodes from '@/components/admin/money/DiscountCodes';
import Movements from '@/components/admin/money/Movements';
import PlanPayments from '@/components/admin/money/PlanPayments';
import Profit from '@/components/admin/money/Profit';
import Summary from '@/components/admin/money/Summary';
import useTab from '@/components/admin/useTab';
import type { Env } from '@/lib/platformAdmin';

const TABS = [
  ['summary', 'Summary'], ['contracts', 'Contracts'], ['changes', 'Changes'], ['profit', 'Profit by company'], ['customer-costs', 'Cost per customer'],
  ['costs', 'Our costs'], ['price-history', 'Price history'], ['billing-check', 'Billing check'],
  ['payments', 'Plan payments'], ['codes', 'Discount codes']
] as const;
type Tab = typeof TABS[number][0];
const KEYS = TABS.map(([key]) => key);
const BY_ENV: Tab[] = ['summary', 'changes', 'profit', 'customer-costs', 'billing-check', 'payments'];

export default function PlatformMoneyPage() {
  return (
    <PlatformPage title="Money" line="What ErpJoy earns and spends, from signed contracts and costs you enter. Numbers that need more data say so instead of guessing.">
      <Money />
    </PlatformPage>
  );
}

function Money() {
  const [tab, setTab] = useTab<Tab>(KEYS);
  const [env, setEnv] = useState<Env>('live');
  return (
    <div className="stack">
      <Tabs label="Money sections" tabs={TABS} value={tab} onChange={setTab} />
      {BY_ENV.includes(tab) && <EnvTabs env={env} onChange={setEnv} />}
      {tab === 'summary' && <Summary env={env} onOpenContracts={() => setTab('contracts')} />}
      {tab === 'contracts' && <Contracts />}
      {tab === 'changes' && <Movements env={env} onOpenContracts={() => setTab('contracts')} />}
      {tab === 'profit' && <Profit env={env} onEnterCosts={() => setTab('costs')} />}
      {tab === 'customer-costs' && <CustomerCosts env={env} onEnterCosts={() => setTab('costs')} />}
      {tab === 'costs' && <CostEntry />}
      {tab === 'price-history' && <ContractHistory />}
      {tab === 'billing-check' && <BillingCheck env={env} />}
      {tab === 'payments' && <PlanPayments env={env} />}
      {tab === 'codes' && <DiscountCodes />}
    </div>
  );
}

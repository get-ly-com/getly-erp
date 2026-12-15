import AppShell from '@/components/AppShell';
import DuplicateSuppliers from '@/components/DuplicateSuppliers';
import PartyList from '@/components/PartyList';
import SupplierPaymentTiming from '@/components/SupplierPaymentTiming';

export default function Vendors() {
  return (
    <AppShell>
      <DuplicateSuppliers />
      <PartyList title="Vendors" noun="vendor" path="/api/accounting/vendors" balanceLabel="You owe" />
      <SupplierPaymentTiming />
    </AppShell>
  );
}

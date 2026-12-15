import AppShell, { useWords } from '@/components/AppShell';
import PartyList from '@/components/PartyList';
import DriftWatch from '@/components/DriftWatch';
import TaxIdGaps from '@/components/TaxIdGaps';
import DuplicateCustomers from '@/components/DuplicateCustomers';

export default function Customers() {
  const words = useWords();
  return (
    <AppShell>
      <PartyList title={words.customers} noun="customer" label={words.customer} labelPlural={words.customers} path="/api/accounting/customers" balanceLabel="Owes you" statementPath="/dashboard/accounting/statements" />
      <DriftWatch />
      <TaxIdGaps />
      <DuplicateCustomers />
    </AppShell>
  );
}

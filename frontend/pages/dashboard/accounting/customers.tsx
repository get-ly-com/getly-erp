import AppShell, { useWords } from '@/components/AppShell';
import PartyList from '@/components/PartyList';
import DriftWatch from '@/components/DriftWatch';

export default function Customers() {
  const words = useWords();
  return (
    <AppShell>
      <PartyList title={words.customers} noun="customer" label={words.customer} labelPlural={words.customers} path="/api/accounting/customers" balanceLabel="Owes you" statementPath="/dashboard/accounting/statements" />
      <DriftWatch />
    </AppShell>
  );
}

import { PlatformPage } from '@/components/admin/PlatformGate';
import PracticeCopies from '@/components/admin/PracticeCopies';

export default function PlatformSandboxesPage() {
  return (
    <PlatformPage title="Practice copies" line="Masked copies of companies, made to try things safely.">
      <PracticeCopies />
    </PlatformPage>
  );
}

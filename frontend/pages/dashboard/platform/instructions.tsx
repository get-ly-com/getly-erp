import Instructions from '@/components/admin/operator/Instructions';
import { PlatformPage } from '@/components/admin/PlatformGate';

export default function PlatformInstructionsPage() {
  return (
    <PlatformPage title="Instructions" line="Change many companies at once by typing what should happen. You see the list first, and can undo for 30 days.">
      <Instructions />
    </PlatformPage>
  );
}

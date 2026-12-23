import AiStop from '@/components/admin/AiStop';
import { PlatformPage } from '@/components/admin/PlatformGate';

// Platform admins only. The database checks the admin list and two-step sign-in, and keeps the history.
export default function PlatformAiStopPage() {
  return (
    <PlatformPage title="AI stop" line="Stop every AI agent in every company at once if something goes wrong.">
      <AiStop />
    </PlatformPage>
  );
}

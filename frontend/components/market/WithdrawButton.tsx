import { useState } from 'react';
import { toast } from '@/components/Toast';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import useSubmit from '@/lib/useSubmit';

// Takes a published version off the marketplace, with the reason companies will see
export default function WithdrawButton({ version, onWithdraw, onDone }: { version: number; onWithdraw: (reason: string) => Promise<unknown>; onDone: () => void }) {
  const [asking, setAsking] = useState(false);
  const { busy, run } = useSubmit();
  const withdraw = (reason: string) => run(async () => {
    setAsking(false);
    try { await onWithdraw(reason); toast.success('Withdrawn'); onDone(); } catch (err: any) { toast.error(err.message); }
  });
  return (
    <>
      <button type="button" className="ghost" disabled={busy} onClick={() => setAsking(true)}>Withdraw<span className="sr-only"> version {version}</span></button>
      {asking && (
        <PlatformAskModal title={`Withdraw version ${version}?`} line="Companies that have it keep it. Nobody new can install it." confirm="Withdraw" danger
          fields={[{ key: 'reason', label: 'Reason', required: true }]} onSubmit={(v) => withdraw(v.reason.trim())} onClose={() => setAsking(false)} />
      )}
    </>
  );
}

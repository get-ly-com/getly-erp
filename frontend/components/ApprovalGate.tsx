import { ReactNode, useEffect, useState } from 'react';
import { rpc, currentCompanyId } from '@/lib/db';

interface ApprovalGateProps {
  amount: number;
  resource: string;
  action?: string;
  children: ReactNode;
  onApprovalRequired?: (level: number) => void;
}

export default function ApprovalGate({
  amount,
  resource,
  action = 'approve',
  children,
  onApprovalRequired
}: ApprovalGateProps) {
  const [approval, setApproval] = useState<{ gate: number; required: boolean } | null>(null);

  useEffect(() => {
    const check = async () => {
      try {
        const userId = (await (window as any).supabase?.auth?.getUser?.())?.data?.user?.id;
        const companyId = await currentCompanyId();
        if (!userId) {
          console.warn('ApprovalGate: Missing userId');
          setApproval({ gate: 0, required: amount > 0 });
          return;
        }

        const result = await rpc<{
          can_perform: boolean;
          approval_gate_level?: number
        }>(
          'public',
          'can_user_perform',
          { p_user_id: userId, p_company_id: companyId, p_resource: resource, p_action: action },
          false
        );

        const gateLevel = result?.approval_gate_level ?? 0;
        const required = amount > gateLevel; // Need approval if amount exceeds gate

        setApproval({ gate: gateLevel, required });
        if (required && onApprovalRequired) {
          onApprovalRequired(gateLevel);
        }
      } catch (err) {
        console.error('ApprovalGate check failed:', err);
        setApproval({ gate: 0, required: amount > 0 });
      }
    };
    check();
  }, [amount, resource, action, onApprovalRequired]);

  if (!approval) return null;

  // Show warning if approval is required
  if (approval.required) {
    return (
      <div>
        <div style={{ padding: '12px', marginBottom: '16px', backgroundColor: '#fff3cd', borderRadius: '4px', color: '#856404' }}>
          ⚠️ This {resource} of ${amount.toFixed(2)} exceeds your approval limit (${approval.gate.toFixed(2)}).
          Requires manager/owner approval.
        </div>
        <div style={{ opacity: 0.6, pointerEvents: 'none' }}>
          {children}
        </div>
      </div>
    );
  }

  return <>{children}</>;
}

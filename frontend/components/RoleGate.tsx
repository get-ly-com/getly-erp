import { ReactNode } from 'react';
import { rpc, currentTenantId } from '@/lib/db';
import { useEffect, useState } from 'react';

interface RoleGateProps {
  resource: string;
  action: string;
  children: ReactNode;
  fallback?: ReactNode;
}

export default function RoleGate({ resource, action, children, fallback }: RoleGateProps) {
  const [allowed, setAllowed] = useState<boolean | null>(null);

  useEffect(() => {
    const check = async () => {
      try {
        const userId = (await (window as any).supabase?.auth?.getUser?.())?.data?.user?.id;
        const companyId = await currentTenantId();
        if (!userId || !companyId) {
          console.warn('RoleGate: Missing userId or companyId', { userId, companyId });
          setAllowed(false);
          return;
        }
        const result = await rpc<{ can_perform: boolean; approval_gate_level?: number; geo_required?: boolean }>(
          'setup',
          'can_user_perform',
          { p_user_id: userId, p_company_id: Number(companyId), p_resource: resource, p_action: action },
          false
        );
        setAllowed(result?.can_perform ?? false);
      } catch (err) {
        console.error('RoleGate check failed:', err);
        setAllowed(false);
      }
    };
    check();
  }, [resource, action]);

  if (allowed === null) return <div />;
  if (!allowed) return <>{fallback || null}</>;
  return <>{children}</>;
}

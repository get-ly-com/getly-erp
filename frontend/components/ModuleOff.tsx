import { useRouter } from 'next/router';
import { ReactNode, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { getSupabase } from '@/lib/supabase';
import LockedModule from '@/components/LockedModule';
import { isOn, isPlanLocked, moduleKeyOf, setModuleState, useModuleState, type ModuleState } from '@/lib/installedModules';
import { ALL_PRODUCTS, productFor } from '@/lib/nav';

// Wraps every page: a page of a module the company has switched off says so instead of opening.
// Owners and admins can switch it back on from here; everyone else is told who can.
export default function ModuleGate({ tenantId, role, children }: { tenantId: string; role: string; children: ReactNode }) {
  const { pathname } = useRouter();
  const state = useModuleState(tenantId);
  // An industry area (Property) is switched and unlocked with the module it belongs to (CRM)
  const own = productFor(pathname);
  const product = own?.within ? ALL_PRODUCTS.find((p) => p.key === moduleKeyOf(own)) : own;
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  if (!product || isOn(product.key, state)) return <>{children}</>;
  // Free plan: a business module it doesn't cover opens as a locked preview with ways to unlock it
  if (state && isPlanLocked(product.key, state)) {
    return <LockedModule tenantId={tenantId} role={role} product={product} state={state}>{children}</LockedModule>;
  }

  const manager = role === 'owner' || role === 'admin';
  const switchOn = async () => {
    setBusy(true);
    setError('');
    const { data, error: e } = await getSupabase().schema('core')
      .rpc('set_modules', { p_tenant: tenantId, p_on: [...(state as ModuleState).modules, product.key] });
    setBusy(false);
    if (e) { setError(e.message); return; }
    setModuleState(tenantId, data as ModuleState);
  };

  return (
    <>
      {error && <ErrorNotice message={error} />}
      <EmptyState
        icon={product.icon}
        title={`${product.name} is switched off`}
        line={manager
          ? `${product.name} isn't part of your company's set-up. Switch it on to use it, or choose modules in Setup.`
          : `${product.name} isn't part of your company's set-up. Ask an owner or admin to switch it on.`}
        action={manager ? { label: busy ? 'Switching on…' : `Switch on ${product.name}`, onClick: busy ? undefined : switchOn } : undefined}
        secondary={{ label: manager ? 'Choose modules' : 'Back to Today', href: manager ? '/dashboard/setup/modules' : '/dashboard/today' }}
      />
    </>
  );
}

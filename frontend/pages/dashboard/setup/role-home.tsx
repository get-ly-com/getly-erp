import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// Role-Only Screens setup (migration 5321): what each job role sees first. Each role starts with tiles chosen from
// its name; an owner can change them. Everyone also gets clock in, leave and expenses.

export default function RoleHome() {
  return <AppShell><RoleHomeApp /></AppShell>;
}

type Tile = { label: string; href: string; icon?: string };
type Role = { role_id: string; name: string; tier: string; people: number; custom: boolean; tiles: Tile[] };

const CHOICES: Tile[] = [
  { label: 'Open the till', href: '/dashboard/shop/register', icon: 'money' },
  { label: 'Today’s orders', href: '/dashboard/shop/orders', icon: 'invoice' },
  { label: 'Kitchen screen', href: '/dashboard/shop/kitchen', icon: 'inventory' },
  { label: 'My jobs today', href: '/dashboard/field/my-jobs', icon: 'calendar' },
  { label: 'Dispatch board', href: '/dashboard/field/dispatch', icon: 'calendar' },
  { label: 'Routes', href: '/dashboard/field/routes', icon: 'map' },
  { label: 'Today’s appointments', href: '/dashboard/scheduler', icon: 'calendar' },
  { label: 'Patients', href: '/dashboard/scheduler/patients', icon: 'people' },
  { label: 'Receive goods', href: '/dashboard/inventory/receiving', icon: 'inventory' },
  { label: 'Stock', href: '/dashboard/inventory', icon: 'inventory' },
  { label: 'My leads', href: '/dashboard/crm/leads', icon: 'deal' },
  { label: 'My tasks', href: '/dashboard/crm/tasks', icon: 'check' },
  { label: 'Invoices and expenses', href: '/dashboard/accounting', icon: 'invoice' },
  { label: 'Bills', href: '/dashboard/accounting/bills', icon: 'invoice' },
  { label: 'Production', href: '/dashboard/manufacturing', icon: 'inventory' },
  { label: 'My projects', href: '/dashboard/projects', icon: 'calendar' },
  { label: 'Team rota', href: '/dashboard/hr/rota', icon: 'people' },
  { label: 'Chat', href: '/dashboard/chat', icon: 'chat' }
];
const MAX_TILES = 6;

function RoleHomeApp() {
  const [roles, setRoles] = useState<Role[] | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState('');

  const load = useCallback(async () => {
    try { setRoles(await rpc<Role[]>('public', 'role_home_list')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = async (role: Role, tiles: Tile[] | null) => {
    setBusy(role.role_id);
    try {
      await rpc('public', 'role_home_save', { p_role: role.role_id, p_tiles: tiles });
      toast.success(tiles ? `${role.name} home saved` : `${role.name} back to the suggested tiles`);
      await load();
    } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
    finally { setBusy(''); }
  };

  const toggle = (role: Role, tile: Tile) => {
    const has = role.tiles.some((t) => t.href === tile.href);
    const next = has ? role.tiles.filter((t) => t.href !== tile.href) : [...role.tiles, tile];
    if (!next.length) { toast.error('Keep at least one tile, or press “Use suggested”.'); return; }
    if (next.length > MAX_TILES) { toast.error(`Pick up to ${MAX_TILES} tiles`); return; }
    save(role, next);
  };

  const head = (
    <div className="page-head"><div>
      <h1>Staff home screens</h1>
      <p className="muted">What each job role sees first when they open ErpJoy: a few big buttons for their daily work, easy on a phone. Everyone also gets clock in, leave and expenses. Owners and admins keep the full Today page. Roles are set up in <Link href="/dashboard/setup/roles">Roles</Link>.</p>
    </div></div>
  );
  if (error) return <div className="stack">{head}<ErrorNotice title="Home screens didn’t load" message={error} onRetry={load} /></div>;
  if (!roles) return <div className="stack">{head}<SkeletonTable rows={4} columns={3} /></div>;

  return (
    <div className="stack">
      {head}
      {roles.length === 0 && <p className="notice">No job roles yet. <Link href="/dashboard/setup/roles">Add roles</Link> and give them to your staff first.</p>}
      {roles.map((r) => (
        <section key={r.role_id} className="card stack" aria-label={r.name}>
          <div className="row" style={{ justifyContent: 'space-between' }}>
            <strong>{r.name} <span className="muted">· {r.people} {r.people === 1 ? 'person' : 'people'}{r.custom ? ' · your choice' : ' · suggested'}</span></strong>
            {r.custom && <button type="button" className="ghost small" disabled={busy === r.role_id} onClick={() => save(r, null)}>Use suggested</button>}
          </div>
          <div className="row" style={{ flexWrap: 'wrap', gap: 6 }}>
            {CHOICES.map((c) => {
              const on = r.tiles.some((t) => t.href === c.href);
              return (
                <button key={c.href} type="button" aria-pressed={on} className={`small ${on ? 'primary' : 'ghost'}`}
                  disabled={busy === r.role_id} onClick={() => toggle(r, c)}>{c.label}</button>
              );
            })}
          </div>
        </section>
      ))}
    </div>
  );
}

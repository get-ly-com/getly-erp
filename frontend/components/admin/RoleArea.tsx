import { ReactNode, createContext, useContext } from 'react';
import { type MyRole, type Needs, OWNER, ROLES, mayChange, maySee } from '@/lib/adminTeam';

// What the signed-in admin's role lets them see. The database checks every call again; this only keeps buttons away that
// would be refused. Outside the admin panel there is no role, so shared screens show everything as before.
export const RoleContext = createContext<MyRole>(OWNER);
export const useMyRole = () => useContext(RoleContext);

export function OwnerOnly({ children }: { children: ReactNode }) {
  return useMyRole().role === 'owner' ? <>{children}</> : null;
}

// One part of the panel. needs: what a role must cover to see it. changes: what it must cover to use its buttons.
// A button that only shows something needs role, aria-expanded or the class "look" to stay (styles/globals.css).
export default function RoleArea({ needs, changes = needs, children }: { needs: Needs; changes?: Needs; children: ReactNode }) {
  const me = useMyRole();
  if (!maySee(me, needs)) return <p className="muted">Your role, {ROLES[me.role].name}, doesn’t include this page. Ask an owner if you need it.</p>;
  if (mayChange(me, changes)) return <>{children}</>;
  return <div className="stack look-only"><p className="muted small" role="note" style={{ margin: 0 }}>You can look here, but not change anything.</p>{children}</div>;
}

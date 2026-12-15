import Link from 'next/link';
import { useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import { rpc } from '@/lib/db';

// Role-Only Screens (migration 5321): staff see their 3-6 daily tasks as big, phone-sized tiles at the top of Today.
// Owners and admins get mode 'full' and nothing is drawn. Tiles are links only; each page checks access as usual.

type Home = { mode: 'full' | 'staff'; roles?: string[]; tiles?: { label: string; href: string; icon?: string }[] };

export default function StaffHome({ tenant }: { tenant: string }) {
  const [home, setHome] = useState<Home | null>(null);
  useEffect(() => {
    let live = true;
    rpc<Home>('public', 'my_home').then((h) => live && setHome(h)).catch(() => live && setHome(null));
    return () => { live = false; };
  }, [tenant]);

  if (!home || home.mode !== 'staff' || !home.tiles?.length) return null;
  return (
    <section aria-label="Your work today" className="stack" style={{ gap: 8 }}>
      {!!home.roles?.length && <span className="muted">Your work as {home.roles.join(', ')}</span>}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(150px, 1fr))', gap: 12 }}>
        {home.tiles.map((t) => (
          <Link key={t.href} href={t.href} className="card"
            style={{ minHeight: 88, display: 'flex', flexDirection: 'column', justifyContent: 'center', alignItems: 'flex-start', gap: 8, textDecoration: 'none', fontSize: 17, fontWeight: 600 }}>
            <Icon name={t.icon || 'sparkle'} size={24} />
            {t.label}
          </Link>
        ))}
      </div>
    </section>
  );
}

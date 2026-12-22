import Link from 'next/link';
import { useRouter } from 'next/router';
import { useWords } from '@/components/AppShell';
import styles from '@/styles/inventory.module.css';

// Inventory is grouped, like Accounting: stock, buying, shipping and planning
export const GROUPS = [
  {
    name: 'Stock',
    sections: [
      { name: 'Items', path: '/dashboard/inventory' },
      { name: 'Warehouses', path: '/dashboard/inventory/locations' },
      { name: 'Transfers', path: '/dashboard/inventory/transfers' },
      { name: 'Stock changes', path: '/dashboard/inventory/adjustments' },
      { name: 'Bins and cycle counts', path: '/dashboard/inventory/bins' },
      { name: 'Barcode labels', path: '/dashboard/inventory/labels' },
      { name: 'Stock counts', path: '/dashboard/inventory/counts' },
      { name: 'Expiry dates', path: '/dashboard/inventory/expiry' },
      { name: 'Serial numbers', path: '/dashboard/inventory/serials' },
      { name: 'RFID tags', path: '/dashboard/inventory/rfid' },
      { name: 'Stock reserves', path: '/dashboard/inventory/reserves' },
      { name: 'Client assets', path: '/dashboard/inventory/assets' },
      { name: 'Client-owned stock', path: '/dashboard/inventory/client-stock' },
      { name: 'Supplier-owned stock', path: '/dashboard/inventory/supplier-stock' },
      { name: 'Warehouse receipts', path: '/dashboard/inventory/commodity' },
      { name: 'Stock value', path: '/dashboard/inventory/valuation' },
      { name: 'Movement summary', path: '/dashboard/inventory/movement-summary' },
      { name: 'Net realisable value', path: '/dashboard/inventory/nrv' },
      { name: 'Profit by product', path: '/dashboard/inventory/profit' },
      { name: 'Stock rules', path: '/dashboard/inventory/rules' }
    ]
  },
  {
    name: 'Buying',
    sections: [
      { name: 'Purchase requests', path: '/dashboard/inventory/requests' },
      { name: 'Blanket orders', path: '/dashboard/inventory/blanket-orders' },
      { name: 'Drop shipping', path: '/dashboard/inventory/drop-ship' },
      { name: 'Quotes', path: '/dashboard/inventory/quotes' },
      { name: 'Contracts', path: '/dashboard/inventory/contracts' },
      { name: 'Spend analysis', path: '/dashboard/inventory/spend-analysis' },
      { name: 'Goods in', path: '/dashboard/inventory/receiving' },
      { name: 'Put-away', path: '/dashboard/inventory/putaway' },
      { name: 'Three-way match', path: '/dashboard/inventory/matching' },
      { name: 'Returns to supplier', path: '/dashboard/inventory/supplier-returns' },
      { name: 'Landed costs', path: '/dashboard/inventory/landed-costs' },
      { name: 'Letters of credit', path: '/dashboard/inventory/letters-of-credit' },
      { name: 'HS customs codes', path: '/dashboard/inventory/hs-codes' },
      { name: 'Suppliers', path: '/dashboard/inventory/suppliers' },
      { name: 'Supplier onboarding', path: '/dashboard/inventory/supplier-onboarding' },
      { name: 'Supplier outlook', path: '/dashboard/inventory/supplier-outlook' }
    ]
  },
  {
    name: 'Shipping',
    sections: [
      { name: 'Pick, pack and ship', path: '/dashboard/inventory/shipping' },
      { name: 'Van sales', path: '/dashboard/inventory/vans' }
    ]
  },
  {
    name: 'Warehouse',
    sections: [
      { name: 'Warehouse dashboard', path: '/dashboard/inventory/warehouse-dashboard' },
      { name: 'Pick on a phone', path: '/dashboard/inventory/pick-mobile' },
      { name: 'When can we deliver?', path: '/dashboard/inventory/promise-dates' },
      { name: 'Pick waves', path: '/dashboard/inventory/waves' },
      { name: 'Staff needed', path: '/dashboard/inventory/labour' },
      { name: 'Cross-dock', path: '/dashboard/inventory/cross-dock' },
      { name: 'Shelf placement', path: '/dashboard/inventory/slotting' },
      { name: 'Loading bay bookings', path: '/dashboard/inventory/dock-schedule' }
    ]
  },
  {
    name: 'Planning',
    sections: [
      { name: 'Demand forecast', path: '/dashboard/inventory/forecast' },
      { name: 'Forecast lab', path: '/dashboard/inventory/forecast-lab' },
      { name: 'Monthly plan review', path: '/dashboard/inventory/sop' },
      { name: 'Replenishment plan', path: '/dashboard/inventory/replenishment' },
      { name: 'ABC classification', path: '/dashboard/inventory/abc' },
      { name: 'Stock aging', path: '/dashboard/inventory/aging' },
      { name: 'Reorder', path: '/dashboard/inventory/reorder' },
      { name: 'Price rises', path: '/dashboard/inventory/price-rises' },
      { name: 'Smart reorder', path: '/dashboard/inventory/smart-reorder' }
    ]
  }
];

// Every section in one list, for anything that still reads them flat
export const SECTIONS = GROUPS.flatMap(({ sections }) => sections);

const matches = (pathname: string, path: string) =>
  pathname === path || (path !== '/dashboard/inventory' && pathname.startsWith(`${path}/`));

export default function InventoryNav() {
  const { pathname } = useRouter();
  const words = useWords();
  const current = GROUPS.find(({ sections }) => sections.some(({ path }) => matches(pathname, path))) || GROUPS[0];
  const label = (name: string, path: string) => (path === '/dashboard/inventory' ? words.items : name);
  return (
    <div>
      <nav className="subnav groups" aria-label="Inventory areas">
        {GROUPS.map((group) => (
          <Link key={group.name} href={group.sections[0].path} className={group === current ? 'active' : ''}>{group.name}</Link>
        ))}
      </nav>
      <nav className="subnav" aria-label={current.name}>
        {current.sections.map(({ name, path }) => (
          <Link key={path} href={path} className={matches(pathname, path) ? 'active' : ''}>{label(name, path)}</Link>
        ))}
      </nav>
    </div>
  );
}

// Stock level for an item: out (none left), low (at or under its reorder level) or good
export const stockLevel = (item: any): 'good' | 'low' | 'out' => {
  const quantity = Number(item.quantity || 0);
  if (quantity <= 0) return 'out';
  if (quantity <= Number(item.reorder_level || 0)) return 'low';
  return 'good';
};

// A small bar that shows how full the shelf is, with a tick at the reorder level.
// Full is the "order up to" amount, or twice the reorder level when that isn't set.
export function StockBar({ item, quantity, bare }: { item: any; quantity?: number; bare?: boolean }) {
  const held = Number(quantity ?? item.quantity ?? 0);
  const reorder = Number(item.reorder_level || 0);
  const full = Math.max(Number(item.reorder_to || 0), reorder * 2, held, 1);
  const level = quantity === undefined ? stockLevel(item) : held <= 0 ? 'out' : held <= reorder ? 'low' : 'good';
  const width = Math.max(held > 0 ? 4 : 0, Math.min(100, Math.round((held / full) * 100)));
  const bar = (
    <span className={`${styles.bar} ${level === 'good' ? '' : styles[level]}`} role="img"
      aria-label={`${held} ${item.unit || ''} on hand${reorder ? `, reorder at ${reorder}` : ''}`}>
      <span style={{ width: `${width}%` }} />
      {reorder > 0 && <i style={{ left: `${Math.min(100, Math.round((reorder / full) * 100))}%` }} />}
    </span>
  );
  if (bare) return bar;
  return (
    <span className={styles.level}>
      <span className={styles.levelTop}>
        <span className={styles.levelQty}>{held} <span className="muted small">{item.unit}</span></span>
        {level !== 'good' && <span className={`badge ${level}`}>{level === 'out' ? 'Out' : 'Low'}</span>}
      </span>
      {bar}
    </span>
  );
}

// "Needs attention": the one callout every inventory screen shows above its list, so the next job is obvious.
// Each point is a sentence (never colour alone) with an optional action to jump to it.
export type AttentionPoint = { label: string; href?: string; onClick?: () => void; action?: string };
export function Attention({ points, clear, tone = 'warn', title = 'Needs attention' }: {
  points: (AttentionPoint | false | null | undefined)[];
  clear?: string;
  tone?: 'warn' | 'bad';
  title?: string;
}) {
  const shown = points.filter(Boolean) as AttentionPoint[];
  if (!shown.length && !clear) return null;
  return (
    <section className={`${styles.attention} ${!shown.length ? styles.clear : tone === 'bad' ? styles.bad : ''}`} aria-label={shown.length ? title : 'All clear'}>
      <div className={styles.attentionHead}>
        <span aria-hidden="true">{shown.length ? '!' : '✓'}</span>
        <span>{shown.length ? title : clear}</span>
      </div>
      {shown.length > 0 && (
        <ul className={styles.attentionList}>
          {shown.map((p) => (
            <li key={p.label}>
              <span>{p.label}</span>
              {p.href ? <Link className="button small ghost always" href={p.href}>{p.action || 'Show'}</Link>
                : p.onClick ? <button type="button" className="small ghost always" onClick={p.onClick}>{p.action || 'Show'}</button> : null}
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}

// Search box with a visible label, for the filter bar
export function SearchBox({ value, onChange, placeholder, label = 'Search' }: { value: string; onChange: (v: string) => void; placeholder?: string; label?: string }) {
  return (
    <label className={styles.grow}>{label}
      <input type="search" value={value} placeholder={placeholder} onChange={(e) => onChange(e.target.value)} />
    </label>
  );
}

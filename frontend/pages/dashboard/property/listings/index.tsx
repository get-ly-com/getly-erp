import Link from 'next/link';
import { useMemo, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HomeCard from '@/components/property/HomeCard';
import PropertyNav, { styles as s } from '@/components/property/kit';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { Card } from '@/lib/property';

export default function ListingsPage() {
  return (
    <AppShell>
      <Listings />
    </AppShell>
  );
}

type Show = 'live' | 'private' | 'draft' | 'under_offer' | 'done' | 'all';
const fits: Record<Show, (c: Card) => boolean> = {
  live: (c) => c.status === 'available',
  private: (c) => c.is_private && c.status !== 'closed' && c.status !== 'withdrawn',
  draft: (c) => c.status === 'draft',
  under_offer: (c) => c.status === 'under_offer',
  done: (c) => c.status === 'closed' || c.status === 'withdrawn',
  all: () => true,
};
const NAMES: Record<Show, string> = {
  all: 'All',
  live: 'On the market',
  private: 'Off-market',
  draft: 'Drafts',
  under_offer: 'Under offer',
  done: 'Sold, let or withdrawn',
};

function Listings() {
  const account = useAccount();
  const { data, error, reload } = useRpc<{
    currency: string;
    listings: Card[];
    agents: { id: string; name: string }[];
  }>('crm', 'property_listings_overview');
  const [show, setShow] = useState<Show>('all');
  const [kind, setKind] = useState('');
  const [agent, setAgent] = useState('');
  const [sort, setSort] = useState('new');
  const [q, setQ] = useState('');
  const list = useMemo(() => {
    const needle = q.trim().toLowerCase();
    const found = (data?.listings || []).filter(
      (c) =>
        fits[show](c) &&
        (!kind || c.kind === kind) &&
        (!agent || c.agent_id === agent) &&
        (!needle ||
          `${c.number} ${c.title} ${c.area || ''} ${c.city || ''} ${c.owner || ''}`.toLowerCase().includes(needle)),
    );
    const by: Record<string, (a: Card, b: Card) => number> = {
      new: (a, b) => b.number - a.number,
      high: (a, b) => Number(b.price || 0) - Number(a.price || 0),
      low: (a, b) => Number(a.price || Infinity) - Number(b.price || Infinity),
      long: (a, b) => (b.days_listed || 0) - (a.days_listed || 0),
    };
    return [...found].sort(by[sort]);
  }, [data, show, kind, agent, q, sort]);
  if (!data)
    return (
      <div className="stack">
        <PropertyNav />
        {error ? (
          <ErrorNotice title="Listings didn’t load" message={error} onRetry={reload} />
        ) : (
          <SkeletonTable rows={4} columns={4} />
        )}
      </div>
    );
  const n = (k: Show) => data.listings.filter(fits[k]).length;
  return (
    <div className="stack">
      <PageHead title="Listings" line="Every property you are selling or letting, public and off-market.">
        {account?.canEdit && (
          <Link className="button primary" href="/dashboard/property/listings/new">
            New listing
          </Link>
        )}
      </PageHead>
      <PropertyNav />
      {error && <ErrorNotice message={error} onRetry={reload} />}
      {data.listings.length === 0 ? (
        <EmptyState
          icon="company"
          title="Add your first property"
          line="It starts as a draft. Nobody outside your team sees it until you put it on the market."
          action={account?.canEdit ? { label: 'New listing', href: '/dashboard/property/listings/new' } : undefined}
        />
      ) : (
        <>
          <div className="card stack" style={{ gap: 'var(--s-3)' }}>
            <Segmented
              size="sm"
              label="Listing status"
              value={show}
              onChange={setShow}
              options={(Object.keys(NAMES) as Show[]).map((k) => ({ value: k, label: `${NAMES[k]} ${n(k)}` }))}
            />
            <div className="form-grid">
              <label>
                Search
                <input
                  type="search"
                  placeholder="Name, area, ref or owner"
                  value={q}
                  onChange={(e) => setQ(e.target.value)}
                />
              </label>
              <label>
                For
                <select value={kind} onChange={(e) => setKind(e.target.value)}>
                  <option value="">Sale and rent</option>
                  <option value="sale">Sale</option>
                  <option value="rent">Rent</option>
                </select>
              </label>
              <label>
                Agent
                <select value={agent} onChange={(e) => setAgent(e.target.value)}>
                  <option value="">Everyone</option>
                  {data.agents.map((a) => (
                    <option key={a.id} value={a.id}>
                      {a.name}
                    </option>
                  ))}
                </select>
              </label>
              <label>
                Order
                <select value={sort} onChange={(e) => setSort(e.target.value)}>
                  <option value="new">Newest first</option>
                  <option value="high">Highest price</option>
                  <option value="low">Lowest price</option>
                  <option value="long">Longest on the market</option>
                </select>
              </label>
            </div>
          </div>
          {list.length === 0 ? (
            <EmptyState
              compact
              icon="search"
              title="No listings match"
              line="Try another search or filter."
              action={{
                label: 'Clear filters',
                onClick: () => {
                  setQ('');
                  setShow('all');
                  setKind('');
                  setAgent('');
                },
              }}
            />
          ) : (
            <div className={s.grid}>
              {list.map((c) => (
                <HomeCard key={c.id} home={c} currency={data.currency} />
              ))}
            </div>
          )}
        </>
      )}
    </div>
  );
}

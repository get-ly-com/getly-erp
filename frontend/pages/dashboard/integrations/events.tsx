import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import IntegrationsNav, { IntegrationsLoading, OnlyManagers } from '@/components/IntegrationsNav';
import CatalogTab from '@/components/events/CatalogTab';
import ConnectionsTab from '@/components/events/ConnectionsTab';
import DeliveriesTab from '@/components/events/DeliveriesTab';
import { CatalogEntry, Connection } from '@/components/events/types';
import { rpc } from '@/lib/db';

// Outgoing events: connect another system, pick which changes it gets (with an optional filter), test it,
// see every delivery with what was sent and answered, and send failed ones again.
// Database: core.bus_* (migrations 3010, 8500-8503). Owners and admins only.
export default function OutgoingEvents() {
  return <AppShell><OutgoingEventsApp /></AppShell>;
}

const TABS = [['connections', 'Connections'], ['deliveries', 'Deliveries'], ['catalog', 'Event list']] as const;
type Tab = typeof TABS[number][0];

function OutgoingEventsApp() {
  const [tab, setTab] = useState<Tab>('connections');
  const [overview, setOverview] = useState<{ is_manager: boolean; subscriptions?: Connection[] } | null>(null);
  const [catalog, setCatalog] = useState<CatalogEntry[]>([]);
  const [error, setError] = useState('');
  const [off, setOff] = useState(false);
  const [deliveriesFor, setDeliveriesFor] = useState('');

  const load = useCallback(async () => {
    try {
      const data = await rpc('core', 'bus_overview');
      setOverview(data);
      if (data.is_manager) setCatalog(await rpc<CatalogEntry[]>('core', 'bus_catalog'));
      setError('');
    } catch (err: any) {
      if (err?.status === 501 || err?.status === 404) setOff(true);
      else setError(err.message);
    }
  }, []);

  useEffect(() => { load(); }, [load]);

  const head = (
    <>
      <IntegrationsNav />
      <div className="page-head">
        <div>
          <h1>Outgoing events</h1>
          <p className="muted">Send what changes in ErpJoy to your other systems as it happens.</p>
        </div>
      </div>
    </>
  );

  if (off) return <div className="stack">{head}<div className="card"><EmptyState compact icon="integrations" title="Not switched on yet" line="Outgoing events appear here once they are set up." /></div></div>;
  if (!overview) return <div className="stack">{head}{error ? <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} /> : <IntegrationsLoading />}</div>;
  if (!overview.is_manager) return <div className="stack">{head}<OnlyManagers /></div>;

  const connections = overview.subscriptions || [];

  return (
    <div className="stack">
      {head}
      <div className="tabs" role="tablist">
        {TABS.map(([key, label]) => (
          <button key={key} role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''}
            onClick={() => { setTab(key); if (key === 'deliveries') setDeliveriesFor(''); }}>{label}</button>
        ))}
      </div>
      <ErrorNotice message={error} onRetry={load} />
      {tab === 'connections' && (
        <ConnectionsTab connections={connections} catalog={catalog} onChanged={load}
          onShowDeliveries={(id) => { setDeliveriesFor(id); setTab('deliveries'); }} />
      )}
      {tab === 'deliveries' && <DeliveriesTab connections={connections} subscriptionId={deliveriesFor} onReplayed={load} />}
      {tab === 'catalog' && <CatalogTab catalog={catalog} />}
    </div>
  );
}

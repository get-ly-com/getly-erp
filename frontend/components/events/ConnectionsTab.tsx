import { useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { dateTime } from '@/components/IntegrationsNav';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import ConnectForm, { ConnectValues } from './ConnectForm';
import { CatalogEntry, Connection } from './types';

// Each connection = a subscription on the event bus that sends to a signed webhook
export default function ConnectionsTab({ connections, catalog, onChanged, onShowDeliveries }: {
  connections: Connection[];
  catalog: CatalogEntry[];
  onChanged: () => Promise<void>;
  onShowDeliveries: (subscriptionId: string) => void;
}) {
  const [adding, setAdding] = useState(false);
  const [filtering, setFiltering] = useState<Connection | null>(null);
  const [secret, setSecret] = useState('');
  const { busy, run } = useSubmit();

  const connect = (values: ConnectValues) => run(async () => {
    try {
      const made = await rpc<{ secret: string }>('core', 'bus_connect', {
        p_name: values.name, p_url: values.url, p_types: values.types, p_match: values.match, p_conditions: values.conditions
      });
      setAdding(false);
      setSecret(made.secret);
      await onChanged();
    } catch (err: any) {
      toast.error('Not connected', { detail: err.message });
    }
  });

  const saveFilter = (values: ConnectValues) => run(async () => {
    if (!filtering) return;
    try {
      await rpc('core', 'bus_set_conditions', { p_id: filtering.id, p_match: values.match, p_conditions: values.conditions });
      toast.success('Filter saved');
      setFiltering(null);
      await onChanged();
    } catch (err: any) {
      toast.error('Not saved', { detail: err.message });
    }
  });

  const sendTest = (c: Connection) => run(async () => {
    try {
      const sent = await rpc<{ event_type: string }>('core', 'bus_send_test', { p_subscription: c.id, p_event_type: null });
      toast.success(`Test ${sent.event_type} sent`, { detail: 'It shows under Deliveries on the webhook within a few seconds.' });
    } catch (err: any) {
      toast.error('Test not sent', { detail: err.message });
    }
  });

  const setOn = (c: Connection, on: boolean) => run(async () => {
    try {
      await rpc('core', 'bus_save', {
        p_id: c.id, p_name: c.name, p_types: c.event_types, p_handler: null, p_webhook: c.webhook_id, p_enabled: on
      });
      await onChanged();
    } catch (err: any) {
      toast.error('Not changed', { detail: err.message });
    }
  });

  const remove = async (c: Connection) => {
    if (!(await confirmDialog(`Disconnect "${c.name}"? Its delivery log goes too. Events stop being sent at once.`))) return;
    run(async () => {
      try {
        // Server side: removes the subscription, and its webhook only if this page made it and nothing else uses it
        await rpc('core', 'bus_disconnect', { p_id: c.id });
        toast.success('Disconnected');
        await onChanged();
      } catch (err: any) {
        toast.error('Not disconnected', { detail: err.message });
      }
    });
  };

  const webhookOnes = connections.filter((c) => c.target === 'webhook');

  return (
    <div className="stack">
      <div className="page-head">
        <p className="muted" style={{ maxWidth: 720 }}>
          Send changes from ErpJoy to your other systems as they happen: a new customer, a changed price, a paid invoice.
          Each event is signed, tried again if your system is down, and can be sent again from Deliveries.
        </p>
        <button className="primary" onClick={() => setAdding(true)} disabled={catalog.length === 0}><Icon name="plus" size={15} />Connect a system</button>
      </div>
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Connection</th><th>Events</th><th>Only when</th><th>Last 7 days</th><th /></tr></thead>
          <tbody>
            {webhookOnes.length === 0 && (
              <tr><td colSpan={5}><EmptyState compact icon="integrations" title="Nothing connected yet"
                line="Connect a system to send it customers, products, orders and more as they change."
                action={{ label: 'Connect a system', onClick: () => setAdding(true) }} /></td></tr>
            )}
            {webhookOnes.map((c) => (
              <tr key={c.id}>
                <td>
                  <strong>{c.name}</strong>
                  <div className="muted small" style={{ wordBreak: 'break-all' }}>{c.webhook_url}</div>
                  <div>
                    {c.enabled ? <span className="badge active">On</span> : <span className="badge inactive">Off</span>}
                    {c.webhook_enabled === false && <span className="badge inactive" style={{ marginLeft: 6 }}>Address turned off after failures</span>}
                  </div>
                </td>
                <td className="small" style={{ fontFamily: 'var(--font-mono)' }}>{c.event_types.join(', ')}</td>
                <td className="small">
                  {c.conditions.length === 0 ? <span className="muted">Every event</span>
                    : c.conditions.map((x) => `${x.field} ${x.op.replace('_', ' ')} ${x.value}`.trim()).join(c.match === 'any' ? ' or ' : ' and ')}
                </td>
                <td className="small">
                  <button className="link" onClick={() => onShowDeliveries(c.id)}>
                    {c.delivered_7} delivered, {c.failed_7} failed{c.waiting ? `, ${c.waiting} waiting` : ''}
                  </button>
                  {c.last_at && <div className="muted">Last {dateTime(c.last_at)}</div>}
                </td>
                <td>
                  <div className="row-actions">
                    <button disabled={busy || !c.enabled || c.webhook_enabled === false} onClick={() => sendTest(c)}>Send test</button>
                    <button onClick={() => setFiltering(c)}>Filter</button>
                    <button disabled={busy} onClick={() => setOn(c, !c.enabled)}>{c.enabled ? 'Turn off' : 'Turn on'}</button>
                    <button disabled={busy} onClick={() => remove(c)}>Disconnect</button>
                  </div>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {adding && <ConnectForm catalog={catalog} busy={busy} onSave={connect} onClose={() => setAdding(false)} />}
      {filtering && <ConnectForm catalog={catalog} connection={filtering} busy={busy} onSave={saveFilter} onClose={() => setFiltering(null)} />}
      {secret && <SecretOnce secret={secret} onClose={() => setSecret('')} />}
    </div>
  );
}

function SecretOnce({ secret, onClose }: { secret: string; onClose: () => void }) {
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(secret);
      toast.success('Copied');
    } catch {
      toast.error('Couldn’t copy', { detail: 'Select the text and copy it yourself.' });
    }
  };
  return (
    <Modal title="Connected — save your signing secret" onClose={onClose}>
      <p>Your system uses this to check each event really came from ErpJoy. It is shown only now.</p>
      <div className="row" style={{ gap: 8, alignItems: 'center' }}>
        <code style={{ wordBreak: 'break-all', flex: 1 }}>{secret}</code>
        <button onClick={copy}><Icon name="copy" size={14} />Copy</button>
      </div>
      <p className="muted small">How to check it: see “Events and webhooks” in the API reference.</p>
      <div className="form-actions"><button className="primary" onClick={onClose}>Done</button></div>
    </Modal>
  );
}

import { FormEvent, useMemo, useState } from 'react';
import Modal from '@/components/Modal';
import ConditionsEditor from './ConditionsEditor';
import { CatalogEntry, Condition, Connection } from './types';

export type ConnectValues = { name: string; url: string; types: string[]; match: 'all' | 'any'; conditions: Condition[] };

// New connection (name, address, events, filter) or, with `connection`, edit only the filter of one
export default function ConnectForm({ catalog, connection, busy, onSave, onClose }: {
  catalog: CatalogEntry[];
  connection?: Connection;
  busy: boolean;
  onSave: (values: ConnectValues) => void;
  onClose: () => void;
}) {
  const editing = Boolean(connection);
  const [name, setName] = useState(connection?.name || '');
  const [url, setUrl] = useState(connection?.webhook_url || '');
  const [types, setTypes] = useState<string[]>(connection?.event_types || []);
  const [match, setMatch] = useState<'all' | 'any'>(connection?.match || 'all');
  const [conditions, setConditions] = useState<Condition[]>(connection?.conditions || []);
  const [search, setSearch] = useState('');

  const modules = useMemo(() => {
    const term = search.trim().toLowerCase();
    const shown = catalog.filter((c) => !term || c.event_type.includes(term) || c.label.toLowerCase().includes(term) || c.module.toLowerCase().includes(term));
    return Array.from(new Set(shown.map((c) => c.module))).map((module) => ({ module, entries: shown.filter((c) => c.module === module) }));
  }, [catalog, search]);

  // Fields offered in the filter: those of every chosen record type, plus previous.<field> for changes
  const fields = useMemo(() => {
    const chosen = catalog.filter((c) => types.some((t) => t === '*' || t === c.event_type || (t.endsWith('.*') && c.event_type.startsWith(t.slice(0, -1)))));
    const names = Array.from(new Set(chosen.flatMap((c) => c.fields || []))).sort();
    return [...names, ...names.map((n) => `previous.${n}`)];
  }, [catalog, types]);

  const toggle = (type: string) => setTypes(types.includes(type) ? types.filter((t) => t !== type) : [...types, type]);
  const toggleAllOf = (entity: string) => {
    const wildcard = `${entity}.*`;
    setTypes(types.includes(wildcard) ? types.filter((t) => t !== wildcard) : [...types.filter((t) => !t.startsWith(`${entity}.`)), wildcard]);
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const clean = conditions.filter((c) => c.field);
    onSave({ name: name.trim(), url: url.trim(), types, match, conditions: clean });
  };

  const entityOf = (type: string) => type.split('.')[0];

  return (
    <Modal title={editing ? `Filter for ${connection?.name}` : 'Connect a system'} onClose={onClose} wide>
      <form onSubmit={submit}>
        {!editing && (
          <>
            <label>Name<input required maxLength={80} value={name} onChange={(e) => setName(e.target.value)} placeholder="Like Warehouse system" /></label>
            <label>Address that receives the events
              <input required type="url" value={url} onChange={(e) => setUrl(e.target.value)} placeholder="https://your-system.example.com/erpjoy-events" />
              <span className="muted small">We send a signed POST for each event. You get the signing secret once, after you connect.</span>
            </label>
            <h3>Which events</h3>
            <input type="search" aria-label="Search events" value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Search: customer, paid, stock…" />
            <div className="stack" style={{ maxHeight: 320, overflow: 'auto', gap: 12 }}>
              {modules.map(({ module, entries }) => (
                <fieldset key={module} className="card" style={{ padding: 12 }}>
                  <legend><strong>{module}</strong></legend>
                  {Array.from(new Set(entries.map((e) => entityOf(e.event_type)))).map((entity) => (
                    <div key={entity} style={{ marginBottom: 6 }}>
                      <label className="check"><input type="checkbox" checked={types.includes(`${entity}.*`)} onChange={() => toggleAllOf(entity)} /> <strong>Every {entity.replace('_', ' ')} event</strong></label>
                      {!types.includes(`${entity}.*`) && (
                        <div className="form-grid">
                          {entries.filter((e) => entityOf(e.event_type) === entity).map((e) => (
                            <label key={e.event_type} className="check" title={e.description}>
                              <input type="checkbox" checked={types.includes(e.event_type)} onChange={() => toggle(e.event_type)} /> {e.label}
                            </label>
                          ))}
                        </div>
                      )}
                    </div>
                  ))}
                </fieldset>
              ))}
              {modules.length === 0 && <p className="muted">No events match “{search}”.</p>}
            </div>
            <p className="muted small">{types.length} chosen{types.length > 30 ? ' — choose up to 30' : ''}</p>
          </>
        )}
        <h3>Only send when (optional)</h3>
        <ConditionsEditor match={match} conditions={conditions} fields={fields}
          onChange={(m, c) => { setMatch(m); setConditions(c); }} />
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy || (!editing && (types.length === 0 || types.length > 30))}>
            {editing ? 'Save filter' : 'Connect'}
          </button>
        </div>
      </form>
    </Modal>
  );
}

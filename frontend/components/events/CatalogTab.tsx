import { Fragment, useMemo, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { toast } from '@/components/Toast';
import { CatalogEntry } from './types';

// Every event a company can send, with its fields and a sample (the company's own latest one when it has one)
export default function CatalogTab({ catalog }: { catalog: CatalogEntry[] }) {
  const [search, setSearch] = useState('');
  const [open, setOpen] = useState('');

  const shown = useMemo(() => {
    const term = search.trim().toLowerCase();
    return catalog.filter((c) => !term || c.event_type.includes(term) || c.label.toLowerCase().includes(term)
      || c.module.toLowerCase().includes(term) || c.description.toLowerCase().includes(term));
  }, [catalog, search]);

  const copy = async (text: string) => {
    try {
      await navigator.clipboard.writeText(text);
      toast.success('Copied');
    } catch {
      toast.error('Couldn’t copy', { detail: 'Select the text and copy it yourself.' });
    }
  };

  return (
    <div className="stack">
      <input type="search" aria-label="Search events" value={search} onChange={(e) => setSearch(e.target.value)}
        placeholder="Search events: customer, paid, stock…" style={{ maxWidth: 420 }} />
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Event</th><th>Area</th><th>What it means</th><th>Last 30 days</th><th /></tr></thead>
          <tbody>
            {shown.length === 0 && <tr><td colSpan={5}><EmptyState compact icon="search" title="No events match" line="Try another word." /></td></tr>}
            {shown.map((c) => {
              const isOpen = open === c.event_type;
              const sample = JSON.stringify(c.sample ?? { record: Object.fromEntries((c.fields || []).map((f) => [f, null])) }, null, 2);
              return (
                <Fragment key={c.event_type}>
                  <tr>
                    <td><strong>{c.label}</strong><div className="small" style={{ fontFamily: 'var(--font-mono)' }}>{c.event_type}</div></td>
                    <td className="small">{c.module}</td>
                    <td className="small">{c.description}</td>
                    <td className="small">{c.last_30_days}</td>
                    <td><button aria-expanded={isOpen} onClick={() => setOpen(isOpen ? '' : c.event_type)}>{isOpen ? 'Hide' : 'Fields and sample'}</button></td>
                  </tr>
                  {isOpen && (
                    <tr>
                      <td colSpan={5}>
                        <p className="small"><strong>Fields:</strong> {(c.fields || []).join(', ') || '—'}</p>
                        <p className="muted small">{c.sample ? 'Your latest real one:' : 'No real one yet. Its shape:'}</p>
                        <pre style={{ maxHeight: 280, overflow: 'auto' }}>{sample}</pre>
                        <button onClick={() => copy(sample)}><Icon name="copy" size={14} />Copy sample</button>
                      </td>
                    </tr>
                  )}
                </Fragment>
              );
            })}
          </tbody>
        </table>
      </div>
    </div>
  );
}

import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { formatDate } from '@/lib/api';
import { Assigned, CHANNELS, Channel, Filters, InboxRow, STATUS_LABEL, Status } from '@/lib/crmInbox';
import s from './inbox.module.css';

type Props = {
  rows: InboxRow[]; filters: Filters; unread: Partial<Record<Channel, number>>; selectedId: string | null;
  hasMore: boolean; busy: boolean; onFilters: (next: Filters) => void; onSelect: (row: InboxRow) => void; onMore: () => void;
};

const when = (value: string | null) => {
  if (!value) return '';
  const d = new Date(value);
  return d.toDateString() === new Date().toDateString() ? d.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }) : formatDate(value);
};

export default function InboxList({ rows, filters, unread, selectedId, hasMore, busy, onFilters, onSelect, onMore }: Props) {
  const set = (patch: Partial<Filters>) => onFilters({ ...filters, ...patch });
  return (
    <section className="stack">
      <div className={s.filters}>
        <label>Channel{' '}
          <select value={filters.channel} onChange={(e) => set({ channel: e.target.value as Channel | '' })}>
            <option value="">All channels</option>
            {(Object.keys(CHANNELS) as Channel[]).map((c) => (
              <option key={c} value={c}>{CHANNELS[c].label}{unread[c] ? ` (${unread[c]} unread)` : ''}</option>
            ))}
          </select>
        </label>
        <label>Status{' '}
          <select value={filters.status} onChange={(e) => set({ status: e.target.value as Status | '' })}>
            <option value="">Any status</option>
            {(Object.keys(STATUS_LABEL) as Status[]).map((st) => <option key={st} value={st}>{STATUS_LABEL[st]}</option>)}
          </select>
        </label>
        <label>Who{' '}
          <select value={filters.assigned} onChange={(e) => set({ assigned: e.target.value as Assigned })}>
            <option value="all">Everyone</option>
            <option value="me">Mine</option>
            <option value="unassigned">Nobody yet</option>
          </select>
        </label>
        <input type="search" placeholder="Search name, email, phone or text" aria-label="Search conversations" maxLength={100}
          value={filters.search} onChange={(e) => set({ search: e.target.value })} />
      </div>
      {rows.length === 0 ? (
        <EmptyState title="No conversations here" line="Try another channel or status, or clear the search." />
      ) : (
        <div className={s.list} role="list">
          {rows.map((row) => (
            <button key={`${row.channel}:${row.id}`} role="listitem" onClick={() => onSelect(row)}
              className={`${s.item} ${row.id === selectedId ? s.selected : ''} ${row.unread > 0 ? s.unread : ''}`}>
              <Icon name={CHANNELS[row.channel].icon} size={18} label={CHANNELS[row.channel].label} />
              <span style={{ minWidth: 0 }}>
                <div className={s.name}>{row.customer_name || row.address || 'Unknown'}</div>
                <div className={s.preview}>{row.subject ? `${row.subject} · ` : ''}{row.preview || ''}</div>
              </span>
              <span className={s.meta}>
                <span className="muted">{when(row.last_at)}</span>
                {row.unread > 0 && <span className={s.count} aria-label={`${row.unread} unread`}>{row.unread}</span>}
                {row.assignee_name && <span className="muted small">{row.assignee_name}</span>}
              </span>
            </button>
          ))}
          {hasMore && <button className="secondary small" disabled={busy} onClick={onMore} style={{ margin: 8 }}>Show more</button>}
        </div>
      )}
    </section>
  );
}

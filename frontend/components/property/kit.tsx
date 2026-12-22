import Link from 'next/link';
import { useRouter } from 'next/router';
import { ReactNode, useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import { SECTIONS } from '@/components/property/sections';
import { useAccount } from '@/components/AppShell';
import { rows, rpc } from '@/lib/db';
import { canSee, useAllowedModules } from '@/lib/navAccess';
import { ListingStatus, Kind, statusName } from '@/lib/property';
import s from '@/styles/property.module.css';

// Shared pieces of the Property pages.
export { s as styles };

export const crm = <T = any,>(name: string, params: Record<string, unknown> = {}) => rpc<T>('crm', name, params);
export const books = <T = any,>(name: string, params: Record<string, unknown> = {}) =>
  rpc<T>('accounting', name, params);

export default function PropertyNav() {
  const { pathname } = useRouter();
  const allowed = useAllowedModules(useAccount()?.tenantId || '');
  const shown = SECTIONS.filter(({ needs }) => !needs || canSee(needs, allowed));
  const current = [...SECTIONS]
    .reverse()
    .find(({ path }) => pathname === path || (path !== '/dashboard/property' && pathname.startsWith(`${path}/`)))?.path;
  return (
    <nav className="subnav no-print" aria-label="Property">
      {shown.map(({ name, path }) => (
        <Link
          key={path}
          href={path}
          className={current === path ? 'active' : ''}
          aria-current={current === path ? 'page' : undefined}
        >
          {name}
        </Link>
      ))}
    </nav>
  );
}

export function Photo({
  src,
  alt = '',
  className,
}: {
  src: string | null | undefined;
  alt?: string;
  className?: string;
}) {
  const [bad, setBad] = useState(false);
  useEffect(() => setBad(false), [src]);
  if (!src || bad)
    return (
      <span className={`${s.noPhoto} ${className || ''}`} role={alt ? 'img' : undefined} aria-label={alt || undefined}>
        <Icon name="company" size={22} />
      </span>
    );
  return (
    <img
      className={`${s.photo} ${className || ''}`}
      src={src}
      alt={alt}
      loading="lazy"
      referrerPolicy="no-referrer"
      onError={() => setBad(true)}
    />
  );
}

const TONE: Record<ListingStatus, string> = {
  draft: 'inactive',
  available: 'active',
  under_offer: 'pending',
  closed: 'closed',
  withdrawn: 'archived',
};
export function StatusBadge({ status, kind }: { status: ListingStatus; kind: Kind }) {
  return <span className={`badge ${TONE[status]}`}>{statusName(status, kind)}</span>;
}

export type Person = { id: string; name: string; email: string | null; phone: string | null };

// More contacts than this and the picker shows a search box
const MOST_PEOPLE = 1000;

// Contacts the signed-in person may see (the database applies "own contacts only" rules)
export function usePeople() {
  const [people, setPeople] = useState<Person[] | null>(null);
  useEffect(() => {
    let live = true;
    rows<Person>('crm', 'contacts', (q) => q.order('name').limit(MOST_PEOPLE)).then(
      (list) => {
        if (live) setPeople(list);
      },
      () => {
        if (live) setPeople([]);
      },
    );
    return () => {
      live = false;
    };
  }, []);
  return people;
}

export function PersonField({
  label,
  value,
  onChange,
  people,
  required,
  known,
}: {
  label: string;
  value: string;
  onChange: (id: string) => void;
  people: Person[] | null;
  required?: boolean;
  known?: string | null;
}) {
  const [search, setSearch] = useState('');
  const [found, setFound] = useState<Person[] | null>(null);
  const [picked, setPicked] = useState('');
  const word = search.trim();
  useEffect(() => {
    if (!word) {
      setFound(null);
      return;
    }
    let live = true;
    const wait = setTimeout(
      () =>
        rows<Person>('crm', 'contacts', (q) =>
          q
            .ilike('name', `%${word.replace(/[\\%_]/g, '\\$&')}%`)
            .order('name')
            .limit(50),
        ).then(
          (list) => {
            if (live) setFound(list);
          },
          () => {
            if (live) setFound([]);
          },
        ),
      300,
    );
    return () => {
      live = false;
      clearTimeout(wait);
    };
  }, [word]);
  const list = found || people || [];
  const missing = value && people && !list.some((p) => p.id === value);
  const choose = (id: string) => {
    setPicked(list.find((p) => p.id === id)?.name || '');
    onChange(id);
  };
  return (
    <>
      {(people?.length || 0) >= MOST_PEOPLE && (
        <label>
          Find {label.toLowerCase()} by name
          <input type="search" value={search} maxLength={100} onChange={(e) => setSearch(e.target.value)} />
        </label>
      )}
      <label>
        {label}
        <select required={required} value={value} onChange={(e) => choose(e.target.value)} disabled={!people}>
          <option value="">
            {!people ? 'Loading contacts…' : found && !found.length ? 'Nobody with that name' : 'Choose a contact'}
          </option>
          {missing && (
            <option value={value}>
              {picked || people.find((p) => p.id === value)?.name || known || 'Someone else’s contact'}
            </option>
          )}
          {list.map((p) => (
            <option key={p.id} value={p.id}>
              {p.name}
              {p.email ? ` (${p.email})` : ''}
            </option>
          ))}
        </select>
        {people && people.length === 0 && (
          <span className="muted small">
            No contacts yet. <Link href="/dashboard/crm/contacts?new=1">Add one in CRM</Link>
          </span>
        )}
      </label>
    </>
  );
}

// The team as choices. Someone who has since left stays in the list while a record is still theirs.
export function agentChoices(
  agents: { id: string; name: string }[] | undefined,
  current?: string | null,
  name?: string | null,
) {
  const list = agents || [];
  return current && !list.some((a) => a.id === current)
    ? [...list, { id: current, name: `${name || 'Former teammate'} (no longer on the team)` }]
    : list;
}

export const when = (iso: string) =>
  new Date(iso).toLocaleString('en-GB', {
    weekday: 'short',
    day: 'numeric',
    month: 'short',
    hour: '2-digit',
    minute: '2-digit',
  });

// A timestamp as the value of a datetime-local box, in this person's own time
export const localInput = (iso?: string) => {
  const d = iso ? new Date(iso) : new Date(Math.ceil((Date.now() + 3600000) / 3600000) * 3600000);
  return new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
};

export function Attention({ items }: { items: { show: boolean; text: string; href: string; action: string }[] }) {
  const list = items.filter((i) => i.show);
  if (!list.length) return null;
  return (
    <section className={`card ${s.attention}`} aria-label="Needs attention">
      <h2>Needs attention</h2>
      <ul>
        {list.map((i) => (
          <li key={i.text}>
            <span>{i.text}</span>
            <Link href={i.href}>{i.action}</Link>
          </li>
        ))}
      </ul>
    </section>
  );
}

export function Facts({ items }: { items: [string, ReactNode][] }) {
  const list = items.filter(([, v]) => v !== null && v !== undefined && v !== '');
  return (
    <dl className={s.facts}>
      {list.map(([k, v]) => (
        <div key={k}>
          <dt>{k}</dt>
          <dd>{v}</dd>
        </div>
      ))}
    </dl>
  );
}

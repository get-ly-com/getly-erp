import Link from 'next/link';
import { useRouter } from 'next/router';
import { KeyboardEvent, useEffect, useId, useRef, useState } from 'react';
import { useWords } from '@/components/AppShell';
import { api } from '@/lib/api';
import styles from '@/styles/crm.module.css';

export const SECTIONS = [
  { name: 'Today', path: '/dashboard/crm' },
  { name: 'Pipeline', path: '/dashboard/crm/pipeline' },
  { name: 'Forecast', path: '/dashboard/crm/forecast' },
  { name: 'Sales targets', path: '/dashboard/crm/sales-targets' },
  { name: 'Win chances', path: '/dashboard/crm/deal-scores' },
  { name: 'Deal insights', path: '/dashboard/crm/deal-insights' },
  { name: 'Territories', path: '/dashboard/crm/territories' },
  { name: 'Leads', path: '/dashboard/crm/leads' },
  { name: 'Qualify leads', path: '/dashboard/crm/qualify' },
  { name: 'Contacts', path: '/dashboard/crm/contacts' },
  { name: 'Companies', path: '/dashboard/crm/companies' },
  { name: 'Company families', path: '/dashboard/crm/account-tree' },
  { name: 'Target accounts', path: '/dashboard/crm/abm' },
  { name: 'Account plans', path: '/dashboard/crm/account-plans' },
  { name: 'Customer health', path: '/dashboard/crm/health' }, // label is swapped for the industry's word at render time
  { name: 'Quotes', path: '/dashboard/crm/quotes' },
  { name: 'Quote margins', path: '/dashboard/crm/quote-margins' },
  { name: 'Selling guide', path: '/dashboard/crm/guided-selling' },
  { name: 'Promises', path: '/dashboard/crm/promises' },
  { name: 'Onboarding', path: '/dashboard/crm/onboarding' },
  { name: 'Pricing', path: '/dashboard/crm/pricing' },
  { name: 'Activities', path: '/dashboard/crm/tasks' },
  { name: 'Inbox', path: '/dashboard/crm/inbox' },
  { name: 'Calls', path: '/dashboard/crm/calls' },
  { name: 'Reports', path: '/dashboard/crm/reports' },
  { name: 'Duplicates', path: '/dashboard/crm/duplicates' },
  { name: 'Sequences', path: '/dashboard/crm/sequences' },
  { name: 'Lead nurture', path: '/dashboard/crm/lead-nurture' },
  { name: 'Automation', path: '/dashboard/crm/automation' },
  { name: 'Website forms', path: '/dashboard/crm/forms' },
  { name: 'Website visits', path: '/dashboard/crm/tracking' },
  { name: 'Email logging', path: '/dashboard/crm/email-sync' },
  { name: 'Settings', path: '/dashboard/crm/settings' }
];

type Hit = { id: string; label: string; kind: string; href: string };

export default function CrmNav() {
  const { pathname, push } = useRouter();
  const words = useWords();
  const label = (name: string, path: string) => (path === '/dashboard/crm/health' ? `${words.customer} health` : name);
  const listId = useId();
  const box = useRef<HTMLDivElement>(null);
  const [query, setQuery] = useState('');
  const [results, setResults] = useState<any>(null);
  const [searching, setSearching] = useState(false);
  const [failed, setFailed] = useState(false);
  const [open, setOpen] = useState(false);
  const [active, setActive] = useState(-1);

  useEffect(() => {
    const text = query.trim();
    if (text.length < 2) {
      setResults(null);
      setSearching(false);
      setFailed(false);
      return;
    }
    let current = true;
    setSearching(true);
    const timer = setTimeout(() => {
      api.get(`/api/crm/search?q=${encodeURIComponent(text)}`)
        .then((found) => { if (current) { setResults(found); setFailed(false); setActive(-1); } })
        .catch(() => { if (current) { setResults(null); setFailed(true); } })
        .finally(() => current && setSearching(false));
    }, 250);
    return () => {
      current = false;
      clearTimeout(timer);
    };
  }, [query]);

  // Close the results when focus or a click leaves the search box.
  useEffect(() => {
    const away = (event: MouseEvent) => { if (box.current && !box.current.contains(event.target as Node)) setOpen(false); };
    document.addEventListener('mousedown', away);
    return () => document.removeEventListener('mousedown', away);
  }, []);

  const hits: Hit[] = results ? [
    ...(results.leads || []).map((row: any) => ({ id: row.id, label: row.name, kind: 'Lead', href: `/dashboard/crm/lead/${row.id}` })),
    ...(results.contacts || []).map((row: any) => ({ id: row.id, label: row.name, kind: 'Contact', href: `/dashboard/crm/contact/${row.id}` })),
    ...(results.companies || []).map((row: any) => ({ id: row.id, label: row.name, kind: 'Company', href: `/dashboard/crm/company/${row.id}` })),
    ...(results.deals || []).map((row: any) => ({ id: row.id, label: row.title, kind: 'Deal', href: `/dashboard/crm/deal/${row.id}` }))
  ] : [];
  const showing = open && query.trim().length >= 2 && (results || failed || searching);
  const status = query.trim().length < 2 ? '' : searching ? 'Searching…' : failed ? 'Search failed. Keep typing to try again.'
    : results ? (hits.length ? `${hits.length} ${hits.length === 1 ? 'match' : 'matches'}` : `No matches for “${query.trim()}”`) : '';

  const keys = (event: KeyboardEvent<HTMLInputElement>) => {
    if (event.key === 'Escape') {
      if (open && query) { event.preventDefault(); setOpen(false); }
      return;
    }
    if (!hits.length) return;
    if (event.key === 'ArrowDown') { event.preventDefault(); setOpen(true); setActive((at) => (at + 1) % hits.length); }
    else if (event.key === 'ArrowUp') { event.preventDefault(); setActive((at) => (at <= 0 ? hits.length - 1 : at - 1)); }
    else if (event.key === 'Enter' && active >= 0) { event.preventDefault(); setOpen(false); push(hits[active].href); }
  };

  return (
    <div className="crm-nav">
      <nav className={`subnav ${styles.crmSubnav}`} aria-label="CRM sections">
        {SECTIONS.map(({ name, path }) => {
          const here = pathname === path;
          return <Link key={path} href={path} className={here ? 'active' : ''} aria-current={here ? 'page' : undefined}>{label(name, path)}</Link>;
        })}
      </nav>
      <div className={`crm-search ${styles.crmSearch}`} ref={box}>
        <input
          type="search"
          role="combobox"
          aria-label="Search leads, contacts, companies and deals"
          aria-expanded={Boolean(showing && hits.length)}
          aria-controls={listId}
          aria-autocomplete="list"
          aria-activedescendant={active >= 0 && hits[active] ? `${listId}-${active}` : undefined}
          placeholder="Search the CRM"
          value={query}
          onFocus={() => setOpen(true)}
          onChange={(e) => { setQuery(e.target.value); setOpen(true); }}
          onKeyDown={keys}
        />
        <span className="sr-only" role="status" aria-live="polite">{status}</span>
        {showing && (
          <div className="crm-results">
            {searching && !results && <p className="muted">Searching…</p>}
            {failed && <p className="muted">Search failed. Keep typing to try again.</p>}
            {results && !hits.length && <p className="muted">No matches. Try part of a name, an email or a company.</p>}
            <ul id={listId} role="listbox" aria-label="Search results" className={styles.searchList}>
              {hits.map((hit, i) => (
                <li key={`${hit.kind}-${hit.id}`} id={`${listId}-${i}`} role="option" aria-selected={i === active}>
                  <Link href={hit.href} className={i === active ? styles.searchActive : ''} onClick={() => setOpen(false)}>
                    <span className={styles.searchLabel}>{hit.label}</span><span className={styles.searchKind}>{hit.kind}</span>
                  </Link>
                </li>
              ))}
            </ul>
          </div>
        )}
      </div>
    </div>
  );
}

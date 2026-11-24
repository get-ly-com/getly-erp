import Link from 'next/link';
import { useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { Avatar } from '@/components/ProjectForms';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { RateCardForm, rateText } from '@/components/WorkforceKit';
import WorkforceNav from '@/components/WorkforceNav';
import { formatDate, money } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import s from '@/styles/workforce.module.css';

export default function Rates() {
  return <AppShell><RatesApp /></AppShell>;
}

function RatesApp() {
  const isManager = useAccount()?.isManager;
  const [cards, setCards] = useState<any[] | null>(null);
  const [people, setPeople] = useState<Record<string, any>>({});
  const [averages, setAverages] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [retired, setRetired] = useState(false);
  const [search, setSearch] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [list, contractors, overview] = await Promise.all([
        rows('workforce', 'rate_cards', (q) => q.order('role').order('rate')),
        rows('workforce', 'contractors'),
        rpc('workforce', 'dashboard').catch(() => null)
      ]);
      const map: Record<string, any> = {};
      for (const row of contractors) map[row.id] = row;
      setCards(list);
      setPeople(map);
      setAverages(overview?.average_rates || []);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const retire = (card: any) => run(async () => {
    try {
      await rpc('workforce', 'retire_rate_card', { p_card: card.id });
      toast.success('Rate retired', { detail: `${people[card.contractor_id]?.full_name || ''} · ${card.role}` });
      await load();
    } catch (err: any) {
      toast.error('Could not retire the rate', { detail: err.message });
    }
  });

  const shown = useMemo(() => {
    const words = search.trim().toLowerCase();
    return (cards || [])
      .filter((row) => retired || row.is_active)
      .filter((row) => !words || `${row.role} ${people[row.contractor_id]?.full_name || ''}`.toLowerCase().includes(words));
  }, [cards, retired, search, people]);

  // The going rate for each role, from the cards themselves
  const ranges = useMemo(() => {
    const result: Record<string, { low: number; high: number; count: number }> = {};
    for (const row of (cards || []).filter((card) => card.is_active)) {
      const key = `${row.role.toLowerCase()}|${row.unit}|${row.currency}`;
      const entry = (result[key] ||= { low: Number(row.rate), high: Number(row.rate), count: 0 });
      entry.low = Math.min(entry.low, Number(row.rate));
      entry.high = Math.max(entry.high, Number(row.rate));
      entry.count += 1;
    }
    return result;
  }, [cards]);
  const total = (cards || []).filter((row) => row.is_active).length;

  return (
    <div className="stack">
      <WorkforceNav />
      <div className="page-head">
        <div>
          <h1>Rate cards</h1>
          <p className="muted">The price you agreed with each contractor for each role. New engagements pick it up, so no one has to look it up.</p>
        </div>
        {isManager && <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> New rate</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} />

      {averages.length > 0 && (
        <div className={s.tiles}>
          {averages.slice(0, 4).map((row) => (
            <div key={`${row.role}-${row.unit}-${row.currency}`} className={s.tile}>
              <span className={s.tileLabel}><Icon name="money" size={15} /> {row.role}</span>
              <span className={s.tileValue}>{rateText(row.average, row.currency, row.unit)}</span>
              <span className={s.tileNote}>Average paid across {row.engagements} {Number(row.engagements) === 1 ? 'engagement' : 'engagements'}{Number(row.low) !== Number(row.high) ? ` · ${money(row.low, row.currency)} to ${money(row.high, row.currency)}` : ''}</span>
            </div>
          ))}
        </div>
      )}

      <div className={s.toolbar}>
        <input type="search" aria-label="Search rates" placeholder="Search by role or contractor" value={search} onChange={(e) => setSearch(e.target.value)} />
        <div className={s.segmented} role="group" aria-label="Show">
          <button type="button" aria-pressed={!retired} onClick={() => setRetired(false)}>In use</button>
          <button type="button" aria-pressed={retired} onClick={() => setRetired(true)}>Include retired</button>
        </div>
        {cards && <span className={s.toolbarEnd} aria-live="polite">{shown.length} shown</span>}
      </div>

      {!cards ? (error ? null : <SkeletonTable rows={4} columns={5} />) : total === 0 && !retired ? (
        <div className="card">
          <EmptyState icon="money" title="No rates yet" line="Save what you pay each contractor. Hiring someone from a job request saves their rate for you."
            action={isManager ? { label: 'New rate', onClick: () => setAdding(true) } : undefined} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another word." action={{ label: 'Clear search', onClick: () => setSearch('') }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Role</th><th>Contractor</th><th>Rate</th><th>Going rate</th><th>Since</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {shown.map((row) => {
                const range = ranges[`${row.role.toLowerCase()}|${row.unit}|${row.currency}`];
                const person = people[row.contractor_id];
                return (
                  <tr key={row.id} style={row.is_active ? undefined : { opacity: 0.6 }}>
                    <td className="wrap"><strong>{row.role}</strong></td>
                    <td className="wrap">{person ? <Link href={`/dashboard/workforce/contractors?open=${person.id}`} className={s.person}><Avatar name={person.full_name} size={24} />{person.full_name}</Link> : '—'}</td>
                    <td className="num"><strong>{rateText(row.rate, row.currency, row.unit)}</strong></td>
                    <td className="num muted">{range && range.count > 1 ? `${money(range.low, row.currency)} – ${money(range.high, row.currency)}` : '—'}</td>
                    <td>{formatDate(row.created_at)}</td>
                    <td><div className="row-actions">{row.is_active ? (isManager && <button type="button" disabled={busy} onClick={() => retire(row)}>Retire</button>) : <span className="badge archived">Retired</span>}</div></td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {adding && <RateCardForm onClose={() => setAdding(false)} onSaved={load} />}
    </div>
  );
}

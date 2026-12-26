import { useCallback, useEffect, useRef, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import { money } from '@/lib/partnerMoney';
import { KIND_SHORT, type Kind, PAGE, type PartnerPage } from '@/lib/partnerScale';
import { doneCount, steps } from '@/lib/partnerWork';
import { COUNTRIES } from '@/lib/shieldScreen';

type Tier = { code: string; name: string };
type Act = (fn: () => Promise<unknown>, done?: string) => Promise<boolean>;
type Call = <T>(name: string, params?: Record<string, unknown>) => Promise<T>;
const ALL = { search: '', status: '', kind: '', country: '', tier: '' };
const STATUS: Record<string, string> = { active: 'Active', vetting: 'Waiting', applied: 'Waiting', paused: 'Paused', dormant: 'Quiet', rejected: 'Turned down', terminated: 'Ended' };

// Every partner, 50 at a time, however many there are
export default function PartnerList({ tiers, act, call }: { tiers: Tier[]; act: Act; call: Call }) {
  const [filter, setFilter] = useState(ALL);
  const [page, setPage] = useState(1);
  const [data, setData] = useState<PartnerPage | null>(null);
  const [error, setError] = useState('');
  const [picked, setPicked] = useState<string[]>([]);
  const [country, setCountry] = useState<Record<string, string>>({});
  const latest = useRef(0);
  const load = useCallback(async () => {
    const mine = ++latest.current;   // a slow answer to an old search must not replace a newer one
    try {
      const next = await call<PartnerPage>('admin_partners', { p: { ...filter, page } });
      if (mine === latest.current) { setData(next); setError(''); }
    } catch (e: any) { if (mine === latest.current) setError(e.message || 'Could not load the partners'); }
  }, [filter, page, call]);
  useEffect(() => { const t = setTimeout(load, 250); return () => clearTimeout(t); }, [load]);

  const change = (part: Partial<typeof ALL>) => { setFilter({ ...filter, ...part }); setPage(1); setPicked([]); };
  const go = (to: number) => { setPage(to); setPicked([]); };
  const run = async (fn: () => Promise<unknown>, done: string) => { if (await act(fn, done)) { await load(); return true; } return false; };
  const leads = async (on: boolean) => {
    const what = `${picked.length} partner${picked.length === 1 ? '' : 's'}`;
    if (!(await confirmDialog(on ? `Send leads to ${what}?` : `Stop leads for ${what}?`, { detail: on ? 'They see who to contact when they accept a lead. Only choose partners you trust with that.' : 'Leads they already accepted stay with them.', confirmLabel: on ? 'Send leads' : 'Stop leads' }))) return;
    if (await run(() => call('admin_bulk_status', { p_ids: picked, p_status: on ? 'leads_on' : 'leads_off' }), on ? 'They can get leads now' : 'They get no new leads')) setPicked([]);
  };
  const bulk = async (status: 'active' | 'paused') => {
    const what = `${picked.length} partner${picked.length === 1 ? '' : 's'}`;
    if (!(await confirmDialog(status === 'active' ? `Make ${what} active?` : `Pause ${what}? They get no new leads. Their customers and commission stay theirs.`, { confirmLabel: status === 'active' ? 'Make active' : 'Pause' }))) return;
    if (await run(() => call('admin_bulk_status', { p_ids: picked, p_status: status }), status === 'active' ? 'Made active' : 'Paused')) setPicked([]);
  };
  const pages = Math.max(Math.ceil((data?.total || 0) / PAGE), 1);
  const pick = (key: 'status' | 'kind' | 'country' | 'tier', label: string, all: string, options: [string, string][]) => (
    <label>{label}<select value={filter[key]} onChange={(e) => change({ [key]: e.target.value })}><option value="">{all}</option>{options.map(([v, t]) => <option key={v} value={v}>{t}</option>)}</select></label>
  );
  return (
    <section>
      <h2>Partners</h2>
      <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end', marginBottom: 12 }}>
        <label>Search<input type="search" placeholder="Company, person or email" value={filter.search} onChange={(e) => change({ search: e.target.value })} /></label>
        {pick('status', 'Status', 'All', [['active', 'Active'], ['vetting', 'Waiting'], ['dormant', 'Quiet'], ['paused', 'Paused'], ['rejected', 'Turned down']])}
        {pick('kind', 'Kind', 'All', Object.entries(KIND_SHORT))}
        {pick('country', 'Country', 'All', COUNTRIES.map((c) => [c.code, c.name]))}
        {pick('tier', 'Level', 'All', tiers.map((t) => [t.code, t.name]))}
        <button disabled={!picked.length} onClick={() => bulk('active')}>Make active {picked.length || ''}</button>
        <button disabled={!picked.length} onClick={() => bulk('paused')}>Pause {picked.length || ''}</button>
        <button disabled={!picked.length} onClick={() => leads(true)}>Send leads</button>
        <button disabled={!picked.length} onClick={() => leads(false)}>Stop leads</button>
      </div>
      <p className="muted">A partner gets leads after a customer of their own pays, or when you choose “Send leads”. They also need the agreement and the training.</p>
      {error && <p role="alert">{error}</p>}
      {!data ? !error && <p>Loading…</p> : <>
        <p className="muted" role="status">{data.total.toLocaleString()} partner{data.total === 1 ? '' : 's'}</p>
        <div style={{ overflowX: 'auto' }}><table>
          <thead><tr><th><input type="checkbox" aria-label="Choose all on this page" checked={data.partners.length > 0 && data.partners.every((d) => picked.includes(d.id))} onChange={(e) => setPicked(e.target.checked ? data.partners.map((d) => d.id) : [])} /></th>
            <th>Company</th><th>Kind</th><th>Status</th><th>Start</th><th>Countries</th><th>Level</th><th className="num">Open leads</th><th className="num">Paying customers</th><th className="num">Customers paid ($)</th></tr></thead>
          <tbody>
            {data.partners.length === 0 && <tr><td colSpan={10}>No partners match. Change the search or filters.</td></tr>}
            {data.partners.map((d) => {
              const next = steps(d.start).find((s) => !s.done);
              return (
                <tr key={d.id}>
                  <td><input type="checkbox" aria-label={`Choose ${d.company_name}`} checked={picked.includes(d.id)} onChange={(e) => setPicked(e.target.checked ? [...picked, d.id] : picked.filter((x) => x !== d.id))} /></td>
                  <td>{d.company_name}<br /><small className="muted">{d.email}</small></td><td>{KIND_SHORT[d.kind as Kind]}</td>
                  <td>{STATUS[d.status] || d.status}{d.held && <><br /><b>Held</b></>}</td>
                  <td>{doneCount(d.start)} of {steps(d.start).length}{next && <><br /><small className="muted">Next: {next.title}</small></>}</td>
                  <td>{d.countries.join(', ') || '—'}
                    <form style={{ display: 'flex', gap: 4 }} onSubmit={(e) => { e.preventDefault(); run(() => call('admin_add_territory', { p_distributor: d.id, p_country: country[d.id] || '', p_exclusive: false }), 'Country added').then((ok) => ok && setCountry({ ...country, [d.id]: '' })); }}>
                      <input required aria-label={`Add a country for ${d.company_name}`} placeholder="AE" maxLength={2} size={3} value={country[d.id] || ''} onChange={(e) => setCountry({ ...country, [d.id]: e.target.value.toUpperCase() })} /><button type="submit" className="small">Add</button></form></td>
                  <td><select aria-label={`Level for ${d.company_name}`} value={d.tier_locked ? d.tier : ''} onChange={(e) => run(() => call('admin_set_tier', { p_id: d.id, p_tier: e.target.value || null }), `Level saved for ${d.company_name}`)}>
                    <option value="">Automatic{d.tier_locked ? '' : ` (${tiers.find((t) => t.code === d.tier)?.name || d.tier})`}</option>{tiers.map((t) => <option key={t.code} value={t.code}>Agreed: {t.name}</option>)}</select></td>
                  <td className="num">{d.leads_ok ? d.open_leads : 'Not yet'}</td><td className="num">{d.customers}</td><td className="num">{money(d.won)}</td>
                </tr>);
            })}
          </tbody></table></div>
        {pages > 1 && <div style={{ display: 'flex', gap: 8, alignItems: 'center', marginTop: 12 }}>
          <button disabled={page <= 1} onClick={() => go(page - 1)}>Back</button><span>Page {page} of {pages.toLocaleString()}</span><button disabled={page >= pages} onClick={() => go(page + 1)}>Next</button></div>}
      </>}
    </section>
  );
}

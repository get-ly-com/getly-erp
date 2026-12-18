import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import { dayText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// One profile per person (8613). Joins an email contact, SMS/WhatsApp contact, CRM lead or contact, customer and
// identified website visitor into one person, by rules only. Source records are never changed.

export default function PeoplePage() {
  return <AppShell><PeopleApp /></AppShell>;
}

type Addr = { kind: string; value: string; source: string };
type Side = { id: string; name: string | null; company: string | null; links: Addr[] };
type Match = { id: number; reason: string; confidence: number; created_at: string; a: Side; b: Side };
type RunResult = { records: number; new_people: number; joined: number; possible: number; more: boolean };
type Overview = {
  enabled: boolean; last_run_at: string | null; last_result: RunResult | null;
  stats: { people: number; joined: number; links: number; possible: number };
  matches: Match[]; can_manage: boolean;
};
type Hit = { id: string; name: string | null; company: string | null; links: number; addresses: string | null };
type Link = { id: number; kind: string; value: string; label: string | null; source: string; confidence: number; pinned: boolean; linked_at: string };
type Event = { at: string; type: string; channel: string; title: string | null; detail: string | null; address: string | null };
type Profile = { person: { id: string; name: string | null; company: string | null }; links: Link[]; timeline: Event[]; can_manage: boolean };

const KIND: Record<string, string> = {
  email: 'Email', phone: 'Phone', crm_contact: 'CRM contact', crm_lead: 'CRM lead', visitor: 'Website visitor', customer: 'Customer'
};
const TYPE: Record<string, string> = {
  message: 'Message', click: 'Clicked', visit: 'Visited', lead: 'Lead', deal: 'Deal', invoice: 'Invoice'
};
const sideText = (s: Side) => [s.name || 'No name', s.company].filter(Boolean).join(', ');

function PeopleApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [hits, setHits] = useState<Hit[] | null>(null);
  const [profile, setProfile] = useState<Profile | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('marketing', 'people_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const openPerson = async (id: string) => {
    try { setProfile(await rpc<Profile>('marketing', 'person_profile', { p_identity: id })); }
    catch (err: any) { toast.error('Couldn’t open this person', { detail: err.message }); }
  };

  const search = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { setHits(await rpc<Hit[]>('marketing', 'people_search', { p_q: q })); }
      catch (err: any) { toast.error('Search failed', { detail: err.message }); }
    });
  };

  const toggle = async (on: boolean) => {
    if (!on && !(await confirmDialog('Turn off one profile per person? Contact limits go back to counting each address on its own.', { confirmLabel: 'Turn off' }))) return;
    run(async () => {
      try {
        const r = await rpc<RunResult>('marketing', 'people_save', { p_enabled: on });
        toast.success(on ? `Turned on: ${r.records} records checked, ${r.possible} possible same people to review` : 'Turned off');
        await load();
      } catch (err: any) { toast.error('Couldn’t save', { detail: err.message }); }
    });
  };

  const refreshNow = () => run(async () => {
    try {
      const r = await rpc<RunResult>('marketing', 'people_refresh_now');
      toast.success(`${r.records} new records checked${r.more ? ', more left for the next run' : ''}`);
      await load();
    } catch (err: any) { toast.error('Couldn’t check now', { detail: err.message }); }
  });

  const decide = (mt: Match, same: boolean) => run(async () => {
    try {
      await rpc('marketing', 'people_match_decide', { p_match: mt.id, p_same: same });
      toast.success(same ? 'Joined into one person' : 'Kept apart');
      await load();
    } catch (err: any) { toast.error('Couldn’t save', { detail: err.message }); }
  });

  const unlink = async (l: Link) => {
    if (!profile) return;
    if (!(await confirmDialog(`Take ${KIND[l.kind] ?? l.kind} ${l.label || l.value} out of this person? It becomes its own person and won’t be joined back automatically. The record itself isn’t changed.`, { confirmLabel: 'Not the same person' }))) return;
    run(async () => {
      try {
        await rpc('marketing', 'people_unlink', { p_link: l.id });
        toast.success('Taken out');
        await openPerson(profile.person.id);
        await load();
      } catch (err: any) { toast.error('Couldn’t take it out', { detail: err.message }); }
    });
  };

  const head = (
    <PageHead title="One profile per person" line="See one person’s emails, texts, WhatsApp, clicks, visits, leads, deals and invoices in one place, even when they use different addresses.">
      {data?.can_manage && data.enabled && <button className="ghost" disabled={busy} onClick={refreshNow}>Check now</button>}
    </PageHead>
  );

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="People didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={4} columns={4} /></div>;

  return (
    <div className="stack">
      <MarketingNav />
      {head}

      <section className="card">
        <label className={`check ${m.check}`}>
          <input type="checkbox" checked={data.enabled} disabled={!data.can_manage || busy} onChange={(e) => toggle(e.target.checked)} />
          Treat the same email, phone, CRM record and website visitor as one person
        </label>
        <p className="muted small">
          Matched only on the same email or the same phone number. Same name and company is shown below for you to check.
          When on, contact limits count every address of one person together. Nothing in your contacts, leads or customers is changed.
          {data.last_run_at && ` Last checked ${dayText(data.last_run_at)}.`}
          {!data.can_manage && ' Only a manager can change this.'}
        </p>
      </section>

      <div className="stats">
        <Stat label="People" value={data.stats.people.toString()} />
        <Stat label="Joined up" value={data.stats.joined.toString()} note="People found in more than one place" />
        <Stat label="Records linked" value={data.stats.links.toString()} />
        <Stat label="To review" value={data.stats.possible.toString()} tone={data.stats.possible ? 'warn' : undefined} note="Possible same person" />
      </div>

      <section className="card" aria-labelledby="pp-find">
        <h3 id="pp-find" className={m.title}>Find a person</h3>
        <form onSubmit={search} className="form-actions">
          <label className="sr-only" htmlFor="pp-q">Name, company, email or phone</label>
          <input id="pp-q" value={q} minLength={2} maxLength={100} placeholder="Name, company, email or phone" onChange={(e) => setQ(e.target.value)} />
          <button disabled={busy || q.trim().length < 2}>Search</button>
        </form>
        {hits && (hits.length === 0 ? (
          <EmptyState compact icon="search" title="No one found" line={data.enabled ? 'Try part of an email or phone number.' : 'Turn on one profile per person first.'} />
        ) : (
          <div className="table-wrap"><table>
            <caption className="sr-only">People found</caption>
            <thead><tr><th scope="col">Person</th><th scope="col" className={m.hideSm}>Email and phone</th><th scope="col" className="num">Records</th><th scope="col"><span className="sr-only">Open</span></th></tr></thead>
            <tbody>{hits.map((h) => (
              <tr key={h.id}>
                <td className="wrap"><strong>{h.name || 'No name'}</strong>{h.company && <div className="muted small">{h.company}</div>}</td>
                <td className={`wrap ${m.hideSm}`}>{h.addresses || <span className="muted">-</span>}</td>
                <td className="num">{h.links}</td>
                <td className="actions"><button className="ghost small" onClick={() => openPerson(h.id)}>Open</button></td>
              </tr>
            ))}</tbody>
          </table></div>
        ))}
      </section>

      <section className="card" aria-labelledby="pp-review">
        <h3 id="pp-review" className={m.title}>Possible same person</h3>
        {data.matches.length === 0 ? (
          <EmptyState compact icon="contact" title="Nothing to review" line="People with the same name at the same company show up here." />
        ) : (
          <ul className={m.attention}>
            {data.matches.map((mt) => (
              <li key={mt.id}>
                <span>
                  <strong>{sideText(mt.a)}</strong> ({mt.a.links.map((l) => l.value).join(', ') || 'no address'})
                  {' and '}<strong>{sideText(mt.b)}</strong> ({mt.b.links.map((l) => l.value).join(', ') || 'no address'})
                  <div className="muted small">{mt.reason}</div>
                </span>
                {data.can_manage && (
                  <span className="actions">
                    <button className="ghost small" disabled={busy} onClick={() => decide(mt, true)}>Same person</button>
                    <button className="ghost small" disabled={busy} onClick={() => decide(mt, false)}>Different people</button>
                  </span>
                )}
              </li>
            ))}
          </ul>
        )}
      </section>

      {profile && (
        <Modal title={profile.person.name || 'Person'} onClose={() => setProfile(null)}>
          <div className="stack">
            {profile.person.company && <p className="muted">{profile.person.company}</p>}
            <h4 className={m.title}>Found in</h4>
            <div className="table-wrap"><table>
              <caption className="sr-only">Records joined into this person</caption>
              <thead><tr><th scope="col">Type</th><th scope="col">Record</th><th scope="col" className={m.hideSm}>From</th>{profile.can_manage && <th scope="col"><span className="sr-only">Actions</span></th>}</tr></thead>
              <tbody>{profile.links.map((l) => (
                <tr key={l.id}>
                  <td>{KIND[l.kind] ?? l.kind}</td>
                  <td className="wrap">{l.label || l.value}{l.confidence < 100 && <div className="muted small">Joined by a manager</div>}</td>
                  <td className={m.hideSm}>{l.source}</td>
                  {profile.can_manage && (
                    <td className="actions">
                      {profile.links.length > 1 && <button className="ghost small" disabled={busy} onClick={() => unlink(l)}>Not this person</button>}
                    </td>
                  )}
                </tr>
              ))}</tbody>
            </table></div>

            <h4 className={m.title}>Timeline</h4>
            {profile.timeline.length === 0 ? (
              <EmptyState compact icon="analytics" title="Nothing yet" line="No messages, visits, leads, deals or invoices for this person." />
            ) : (
              <div className="table-wrap"><table>
                <caption className="sr-only">Everything this person did or received, newest first</caption>
                <thead><tr><th scope="col">When</th><th scope="col">What</th><th scope="col">Details</th></tr></thead>
                <tbody>{profile.timeline.map((ev, i) => (
                  <tr key={`${ev.type}-${ev.at}-${i}`}>
                    <td>{dayText(ev.at)}</td>
                    <td>{TYPE[ev.type] ?? ev.type} <span className="muted small">{ev.channel}</span></td>
                    <td className="wrap">{ev.title || '-'}{(ev.detail || ev.address) && <div className="muted small">{[ev.detail, ev.address].filter(Boolean).join(' · ')}</div>}</td>
                  </tr>
                ))}</tbody>
              </table></div>
            )}
          </div>
        </Modal>
      )}
    </div>
  );
}

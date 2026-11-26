import Link from 'next/link';
import Segmented from '@/components/ui/Segmented';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { Avatar } from '@/components/ProjectForms';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import {
  CONTRACTOR_STATUS, ContractorForm, CopyLink, ENGAGEMENT_STATUS, EngagementForm, Meter, ONBOARDING_STEPS, Pill, RISK_LEVEL,
  RateCardForm, Skills, nameOf, onboardingCount, portalUrl, rateText, useLookups
} from '@/components/WorkforceKit';
import WorkforceNav from '@/components/WorkforceNav';
import { formatDate, isUuid } from '@/lib/api';
import { rows, rpc, rpcMaybe } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import s from '@/styles/workforce.module.css';

export default function Contractors() {
  return <AppShell><ContractorsApp /></AppShell>;
}

const FILTERS = [
  { key: 'current', label: 'Current' },
  { key: 'onboarding', label: 'Onboarding to finish' },
  { key: 'risk', label: 'Medium or high risk' },
  { key: 'inactive', label: 'Inactive' },
  { key: 'all', label: 'All' }
];

const byContractor = (list: any[]) => {
  const map: Record<string, any> = {};
  for (const row of list) map[row.contractor_id] = row;
  return map;
};

function ContractorsApp() {
  const router = useRouter();
  const isManager = useAccount()?.isManager;
  const { vendors } = useLookups();
  const [contractors, setContractors] = useState<any[] | null>(null);
  const [onboarding, setOnboarding] = useState<Record<string, any>>({});
  const [risks, setRisks] = useState<Record<string, any>>({});
  const [links, setLinks] = useState<Record<string, any>>({});
  const [cards, setCards] = useState<any[]>([]);
  const [engagements, setEngagements] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [openId, setOpenId] = useState<string | null>(null);
  const [show, setShow] = useState('current');
  const [search, setSearch] = useState('');

  useEffect(() => {
    const { show: wanted, open } = router.query;
    if (typeof wanted === 'string' && FILTERS.some((item) => item.key === wanted)) setShow(wanted);
    if (isUuid(open)) setOpenId(open);
  }, [router.query.show, router.query.open]);

  const load = async () => {
    try {
      const [people, steps, checks, portal, rates, work] = await Promise.all([
        rows('workforce', 'contractors', (q) => q.order('full_name')),
        rows('workforce', 'onboarding'),
        rows('workforce', 'risk_checks'),
        rows('workforce', 'portal_links'),
        rows('workforce', 'rate_cards', (q) => q.order('created_at', { ascending: false })),
        rows('workforce', 'engagements', (q) => q.order('start_date', { ascending: false }))
      ]);
      setContractors(people);
      setOnboarding(byContractor(steps));
      setRisks(byContractor(checks));
      setLinks(byContractor(portal));
      setCards(rates);
      setEngagements(work);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const liveWork = (id: string) => engagements.filter((row) => row.contractor_id === id && ['planned', 'active'].includes(row.status));

  const passes = (row: any, key: string) => {
        if (key === 'current') return row.status !== 'inactive';
        if (key === 'onboarding') return row.status !== 'inactive' && onboardingCount(onboarding[row.id]) < ONBOARDING_STEPS.length;
        if (key === 'risk') return row.status !== 'inactive' && ['medium', 'high'].includes(risks[row.id]?.level);
        if (key === 'inactive') return row.status === 'inactive';
        return true;
  };
  const shown = useMemo(() => {
    const words = search.trim().toLowerCase();
    return (contractors || [])
      .filter((row) => passes(row, show))
      .filter((row) => !words || `${row.full_name} ${row.email} ${row.country} ${(row.skills || []).join(' ')}`.toLowerCase().includes(words));
  }, [contractors, show, search, onboarding, risks]);
  const total = (contractors || []).length;
  const current = (contractors || []).find((row) => row.id === openId) || null;

  return (
    <div className="stack">
      <WorkforceNav />
      <div className="page-head">
        <div>
          <h1>Contractors</h1>
          <p className="muted">Everyone who works for you without being on payroll: their paperwork, rates and work, in one place.</p>
        </div>
        {isManager && <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> New contractor</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} />

      <div className={s.toolbar}>
        <input type="search" aria-label="Search contractors" placeholder="Search by name, email or skill" value={search} onChange={(e) => setSearch(e.target.value)} />
        <Segmented label="Show contractors" value={show} onChange={setShow}
          options={FILTERS.map((item) => ({ value: item.key, label: `${item.label} ${(contractors || []).filter((row) => passes(row, item.key)).length}` }))} />
        {contractors && <span className={s.toolbarEnd} aria-live="polite">{shown.length} of {total}</span>}
      </div>

      {!contractors ? (error ? null : <SkeletonTable rows={4} columns={7} />) : total === 0 ? (
        <div className="card">
          <EmptyState icon="team" title="No contractors yet" line="Add someone you already work with, or hire from a job request and they are added for you."
            action={isManager ? { label: 'New contractor', onClick: () => setAdding(true) } : undefined}
            secondary={{ label: 'See job requests', href: '/dashboard/workforce/requests' }} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact tone={show === 'onboarding' || show === 'risk' ? 'done' : 'plain'} icon={show === 'onboarding' || show === 'risk' ? 'inbox' : 'search'}
          title={show === 'onboarding' ? 'Everyone is onboarded' : show === 'risk' ? 'No one looks like hidden staff' : 'Nothing matches'}
          line="Try another word or show everyone." action={{ label: 'Show all', onClick: () => { setShow('all'); setSearch(''); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr><th>Contractor</th><th>Works</th><th>Skills</th><th>Onboarding</th><th>Risk</th><th>Live work</th><th>Status</th></tr>
            </thead>
            <tbody>
              {shown.map((row) => {
                const done = onboardingCount(onboarding[row.id]);
                const live = liveWork(row.id);
                return (
                  <tr key={row.id} className={s.clickable} onClick={() => setOpenId(row.id)}>
                    <td className="wrap">
                      <span className={s.person}>
                        <Avatar name={row.full_name} size={30} />
                        <span className={s.name}>
                          <button type="button" className={`link ${s.nameButton}`} onClick={(e) => { e.stopPropagation(); setOpenId(row.id); }}>{row.full_name}</button>
                          <span className={s.sub}>{row.email || row.country || '—'}</span>
                        </span>
                      </span>
                    </td>
                    <td className="wrap">{row.kind === 'agency' ? <>Through {nameOf(vendors, row.vendor_id) || 'an agency'}</> : 'On their own'}</td>
                    <td className="wrap"><Skills skills={row.skills} max={3} /></td>
                    <td>{onboarding[row.id] || isManager ? <Meter value={done} total={ONBOARDING_STEPS.length} label={`${row.full_name} onboarding`} left={`${done} of ${ONBOARDING_STEPS.length}`} right={done === ONBOARDING_STEPS.length ? 'Done' : ''} /> : <span className="muted">—</span>}</td>
                    <td>{risks[row.id] ? <Pill map={RISK_LEVEL} status={risks[row.id].level} /> : <span className="muted">Not checked</span>}</td>
                    <td>{live.length ? live.length === 1 ? live[0].title : `${live.length} engagements` : <span className="muted">—</span>}</td>
                    <td><Pill map={CONTRACTOR_STATUS} status={row.status} /></td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      <ContractorDrawer
        contractor={current}
        onboarding={current ? onboarding[current.id] : null}
        risk={current ? risks[current.id] : null}
        link={current ? links[current.id] : null}
        cards={current ? cards.filter((row) => row.contractor_id === current.id) : []}
        engagements={current ? engagements.filter((row) => row.contractor_id === current.id) : []}
        agency={current ? nameOf(vendors, current.vendor_id) : ''}
        isManager={!!isManager}
        onClose={() => setOpenId(null)}
        onChanged={load}
      />

      {adding && <ContractorForm onClose={() => setAdding(false)} onSaved={async (id) => { await load(); setOpenId(id); }} />}
    </div>
  );
}

function ContractorDrawer({ contractor, onboarding, risk, link, cards, engagements, agency, isManager, onClose, onChanged }: {
  contractor: any; onboarding: any; risk: any; link: any; cards: any[]; engagements: any[]; agency: string; isManager: boolean;
  onClose: () => void; onChanged: () => Promise<void>;
}) {
  const router = useRouter();
  const [editing, setEditing] = useState(false);
  const [engaging, setEngaging] = useState(false);
  const [rating, setRating] = useState(false);
  const { busy, run } = useSubmit();
  // Keep the last contractor drawn while the drawer slides out
  const [shown, setShown] = useState<any>(contractor);
  useEffect(() => { if (contractor) setShown(contractor); }, [contractor]);
  const person = contractor || shown;

  const retire = (card: any) => run(async () => {
    try {
      await rpc('workforce', 'retire_rate_card', { p_card: card.id });
      toast.success('Rate retired', { detail: `${card.role} · ${rateText(card.rate, card.currency, card.unit)}` });
      await onChanged();
    } catch (err: any) {
      toast.error('Could not retire the rate', { detail: err.message });
    }
  });

  const makeLink = () => run(async () => {
    try {
      await rpc('workforce', 'new_portal_link', { p_contractor: person.id });
      toast.success(link ? 'New portal link made' : 'Portal link ready', { detail: link ? 'The old link stops working' : `Send it to ${person.full_name}` });
      await onChanged();
    } catch (err: any) {
      toast.error('Could not make the link', { detail: err.message });
    }
  });

  const removeLink = () => run(async () => {
    try {
      await rpc('workforce', 'remove_portal_link', { p_contractor: person.id });
      toast.success('Portal link turned off', { detail: person.full_name });
      await onChanged();
    } catch (err: any) {
      toast.error('Could not turn off the link', { detail: err.message });
    }
  });

  return (
    <>
      <Drawer open={!!contractor} title={person?.full_name || ''} onClose={onClose}
        subtitle={person ? <span style={{ display: 'inline-flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}><Pill map={CONTRACTOR_STATUS} status={person.status} />{person.kind === 'agency' ? `Through ${agency || 'an agency'}` : 'On their own'}</span> : null}
        footer={isManager && person ? (
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <button type="button" className="primary" onClick={() => setEngaging(true)}><Icon name="plus" size={16} /> New engagement</button>
            <button type="button" onClick={() => setEditing(true)}>Edit</button>
          </div>
        ) : undefined}>
        {person && (
          <div>
            <dl className={s.facts2}>
              <div><dt>Email</dt><dd>{person.email ? <a href={`mailto:${person.email}`}>{person.email}</a> : '—'}</dd></div>
              <div><dt>Phone</dt><dd>{person.phone || '—'}</dd></div>
              <div><dt>Country</dt><dd>{person.country || '—'}</dd></div>
              <div><dt>Added</dt><dd>{formatDate(person.created_at)}</dd></div>
            </dl>
            {person.skills?.length > 0 && <div style={{ marginTop: 12 }}><Skills skills={person.skills} max={30} /></div>}
            {person.notes && <p className={s.prose} style={{ marginTop: 12 }}>{person.notes}</p>}

            {isManager && <Onboarding key={`o-${person.id}`} contractor={person} row={onboarding} onChanged={onChanged} />}
            {isManager && <RiskCheck key={`r-${person.id}-${risk?.assessed_at || ''}`} contractor={person} row={risk} onChanged={onChanged} />}

            <div className={s.drawerSection}>
              <div className={s.sectionHead}>
                <h3>Rates</h3>
                {isManager && <button type="button" onClick={() => setRating(true)}><Icon name="plus" size={14} /> Add rate</button>}
              </div>
              {cards.filter((card) => card.is_active).length === 0 ? <p className="muted" style={{ margin: 0 }}>No agreed rate yet.</p> : (
                <div className="table-wrap">
                  <table>
                    <tbody>
                      {cards.filter((card) => card.is_active).map((card) => (
                        <tr key={card.id}>
                          <td className="wrap">{card.role}</td>
                          <td className="num">{rateText(card.rate, card.currency, card.unit)}</td>
                          <td><div className="row-actions">{isManager && <button type="button" disabled={busy} onClick={() => retire(card)}>Retire</button>}</div></td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </div>

            <div className={s.drawerSection}>
              <h3>Engagements</h3>
              {engagements.length === 0 ? <p className="muted" style={{ margin: 0 }}>No work set up yet.</p> : engagements.map((row) => (
                <Link key={row.id} href={`/dashboard/workforce/engagements/${row.id}`} className={s.item} style={{ padding: '10px 0' }}>
                  <span className={s.dot}><Icon name="projects" size={16} /></span>
                  <span className={s.name}>
                    <span className={s.itemTitle}>{row.title}</span>
                    <span className={s.itemSub}>{formatDate(row.start_date)} – {formatDate(row.end_date)}</span>
                  </span>
                  <Pill map={ENGAGEMENT_STATUS} status={row.status} />
                </Link>
              ))}
            </div>

            {isManager && (
              <div className={s.drawerSection}>
                <h3>Contractor portal</h3>
                <p className="muted" style={{ margin: 0 }}>A private link where {person.full_name.split(' ')[0]} logs hours each week and hands in milestones. No sign-in needed.</p>
                {link ? (
                  <>
                    <CopyLink url={portalUrl(link.token)} label={`Portal link for ${person.full_name}`} />
                    <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                      <button type="button" disabled={busy} onClick={makeLink}>Make a new link</button>
                      <button type="button" className="danger" disabled={busy} onClick={removeLink}>Turn off</button>
                    </div>
                  </>
                ) : (
                  <div><button type="button" disabled={busy || person.status === 'inactive'} onClick={makeLink}>Make portal link</button></div>
                )}
              </div>
            )}
          </div>
        )}
      </Drawer>

      {editing && person && <ContractorForm contractor={person} onClose={() => setEditing(false)} onSaved={onChanged} />}
      {engaging && person && <EngagementForm contractorId={person.id} onClose={() => setEngaging(false)} onSaved={(id) => router.push(`/dashboard/workforce/engagements/${id}`)} />}
      {rating && person && <RateCardForm contractorId={person.id} onClose={() => setRating(false)} onSaved={onChanged} />}
    </>
  );
}

function Onboarding({ contractor, row, onChanged }: { contractor: any; row: any; onChanged: () => Promise<void> }) {
  const [bank, setBank] = useState(row?.bank_details || '');
  const { busy, run } = useSubmit();
  const done = onboardingCount(row);

  const save = (data: Record<string, unknown>, message: string) => run(async () => {
    try {
      await rpc('workforce', 'save_onboarding', { p_contractor: contractor.id, p_data: data });
      toast.success(message, { detail: contractor.full_name });
      await onChanged();
    } catch (err: any) {
      toast.error('Could not save', { detail: err.message });
    }
  });

  return (
    <div className={s.drawerSection}>
      <div className={s.sectionHead}>
        <h3>Onboarding</h3>
        <span className="muted">{done} of {ONBOARDING_STEPS.length} done</span>
      </div>
      <Meter value={done} total={ONBOARDING_STEPS.length} label="Onboarding progress" />
      <div className={s.steps}>
        {ONBOARDING_STEPS.filter((step) => step.key !== 'bank_details').map((step) => {
          const checked = row?.[step.key] === true;
          return (
            <label key={step.key} className={`${s.step} ${checked ? s.isDone : ''}`}>
              <input type="checkbox" checked={checked} disabled={busy}
                onChange={(e) => save({ [step.key]: e.target.checked }, e.target.checked ? `${step.label}` : `${step.label} unticked`)} />
              <span>{step.label}</span>
            </label>
          );
        })}
      </div>
      <form onSubmit={(e) => { e.preventDefault(); save({ bank_details: bank.trim() }, 'Bank details saved'); }}>
        <label>Bank details <span className="muted">(where to pay them)</span>
          <div className={s.linkBox}>
            <input maxLength={1000} placeholder="e.g. Account ending 4421, on file with payroll" value={bank} onChange={(e) => setBank(e.target.value)} />
            <button disabled={busy || bank.trim() === (row?.bank_details || '')}>Save</button>
          </div>
        </label>
      </form>
      {contractor.status === 'onboarding' && done === ONBOARDING_STEPS.length && (
        <p className="muted" style={{ margin: 0 }}>All done. They turn active as soon as an engagement for them is active.</p>
      )}
    </div>
  );
}

let questions: Promise<any[]> | null = null;

function RiskCheck({ contractor, row, onChanged }: { contractor: any; row: any; onChanged: () => Promise<void> }) {
  const [list, setList] = useState<any[]>([]);
  const [answers, setAnswers] = useState<Record<string, boolean>>(row?.answers || {});
  const [open, setOpen] = useState(!row);
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!questions) questions = rpcMaybe<any[]>('workforce', 'risk_questions', {}, false).then((q) => q || []).catch(() => { questions = null; return []; });
    questions.then(setList);
  }, []);

  const score = list.reduce((sum, q) => sum + (answers[q.key] ? Number(q.weight) : 0), 0);
  const level = score >= 9 ? 'high' : score >= 5 ? 'medium' : 'low';

  const save = () => run(async () => {
    try {
      const saved = await rpc('workforce', 'save_risk_check', { p_contractor: contractor.id, p_answers: answers });
      const words: Record<string, string> = { low: 'Low risk', medium: 'Medium risk: keep an eye on it', high: 'High risk: they may count as an employee' };
      if (saved.level === 'high') toast.error('Risk check saved', { detail: words.high });
      else toast.success('Risk check saved', { detail: words[saved.level] || '' });
      setOpen(false);
      await onChanged();
    } catch (err: any) {
      toast.error('Could not save the check', { detail: err.message });
    }
  });

  return (
    <div className={s.drawerSection}>
      <div className={s.sectionHead}>
        <h3>Employee risk check</h3>
        {row && <Pill map={RISK_LEVEL} status={row.level} />}
      </div>
      <p className="muted" style={{ margin: 0 }}>
        {row ? `Checked ${formatDate(row.assessed_at)}, score ${row.score}. ` : ''}
        Tick what is true. The more that is, the more they look like an employee in the eyes of tax and labour rules.
      </p>
      {open ? (
        <>
          <div>
            {list.map((q) => (
              <label key={q.key} className={s.question}>
                <input type="checkbox" checked={!!answers[q.key]} onChange={(e) => setAnswers((current) => ({ ...current, [q.key]: e.target.checked }))} />
                <span>{q.text}</span>
                <span className={s.weight}>{Number(q.weight) > 1 ? 'Counts double' : ''}</span>
              </label>
            ))}
          </div>
          <div className={s.score}>
            <span>Score {score}</span>
            <Pill map={RISK_LEVEL} status={level} />
            <span style={{ flex: 1 }} />
            {row && <button type="button" onClick={() => { setAnswers(row.answers || {}); setOpen(false); }}>Cancel</button>}
            <button type="button" className="primary" disabled={busy || !list.length} onClick={save}>Save check</button>
          </div>
        </>
      ) : (
        <div><button type="button" onClick={() => setOpen(true)}>Check again</button></div>
      )}
    </div>
  );
}

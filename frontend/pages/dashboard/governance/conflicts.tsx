import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { GovPage, Loading, Pill, Stat, Tabs, confirmDelete, day, todayIso, useRpc, when, openRow, ListFilter, hasText } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Conflicts() {
  return <AppShell><ConflictsApp /></AppShell>;
}

type Counterparty = { counterparty_type: 'customer' | 'supplier' | 'other'; counterparty_id: string | null; counterparty_name: string };
type Decl = Counterparty & {
  id: string; owner_id: string | null; employee_id: string | null; person: string; mine: boolean; kind: string; description: string;
  declared_on: string; decision: string; mitigation: string; decided_by: string | null; decided_at: string | null; review_on: string | null;
  recorded_by: string | null; updated_at: string;
};
type Gift = Counterparty & {
  id: string; direction: 'given' | 'received'; owner_id: string | null; employee_id: string | null; person: string; mine: boolean;
  description: string; value: number; currency: string; base_value: number | null; occurred_on: string; public_official: boolean;
  needs_approval: boolean; status: string; decision_note: string; decided_by: string | null; decided_at: string | null; recorded_by: string | null;
};
type StaffRow = { employee_id: string | null; user_id: string | null; name: string; email: string | null; is_me: boolean; confirmed_at: string | null; method: string | null; declared: boolean };
type Data = { can_manage: boolean; year: number; threshold: number; base_currency: string; declarations: Decl[]; gifts: Gift[]; staff: StaffRow[] };
type Party = { id: string; name: string };
type Parties = { customers: Party[]; suppliers: Party[] };
type Tab = 'declarations' | 'gifts';

const KIND: Record<string, string> = {
  financial: 'Financial interest', relationship: 'Family or personal relationship', outside_role: 'Outside job or directorship', other: 'Other'
};
const DECISION: Record<string, { label: string; tone: 'good' | 'warn' | 'bad' | 'info' | 'muted' }> = {
  pending: { label: 'Waiting for a decision', tone: 'warn' },
  no_action: { label: 'No action needed', tone: 'good' },
  managed: { label: 'Managed with steps', tone: 'info' },
  not_allowed: { label: 'Not allowed', tone: 'bad' }
};
const GIFT_STATUS: Record<string, { label: string; tone: 'good' | 'warn' | 'bad' | 'info' | 'muted' }> = {
  not_needed: { label: 'Under threshold', tone: 'muted' },
  pending: { label: 'Waiting for approval', tone: 'warn' },
  approved: { label: 'Approved', tone: 'good' },
  declined: { label: 'Declined', tone: 'bad' }
};
const PARTY_TYPE: Record<string, string> = { customer: 'Customer', supplier: 'Supplier', other: 'Someone else' };
const TITLE = 'Conflicts and gifts';
const LINE = 'Declare interests that could affect your judgement, and record gifts and hospitality given or received. Managers review each one.';

const amount = (v: number | string | null | undefined, currency: string) => {
  try {
    return new Intl.NumberFormat('en-US', { style: 'currency', currency, maximumFractionDigits: 2 }).format(Number(v) || 0);
  } catch {
    return `${(Number(v) || 0).toLocaleString('en-US', { maximumFractionDigits: 2 })} ${currency}`;
  }
};
const personKey = (p: { employee_id: string | null; user_id?: string | null; owner_id?: string | null }) => `${p.employee_id || ''}|${p.user_id ?? p.owner_id ?? ''}`;
const splitKey = (k: string) => { const [e, u] = k.split('|'); return { employee_id: e || null, user_id: u || null }; };

function ConflictsApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<Data>('conflicts_register');
  const [parties, setParties] = useState<Parties>({ customers: [], suppliers: [] });
  const [tab, setTab] = useState<Tab>('declarations');
  const [openDecl, setOpenDecl] = useState<string | null>(null);
  const [openGift, setOpenGift] = useState<string | null>(null);
  const [editDecl, setEditDecl] = useState<Decl | 'new' | null>(null);
  const [editGift, setEditGift] = useState<Gift | 'new' | null>(null);
  const [threshold, setThreshold] = useState(false);

  useEffect(() => {
    if (router.query.tab === 'gifts') setTab('gifts');
  }, [router.query.tab]);
  useEffect(() => {
    // Read through row level security, so people only see the customers and suppliers they are allowed to
    const active = (q: any) => q.eq('is_active', true).order('name').limit(2000);
    Promise.all([
      rows<Party>('accounting', 'customers', active).catch(() => [] as Party[]),
      rows<Party>('accounting', 'vendors', active).catch(() => [] as Party[])
    ]).then(([customers, suppliers]) => setParties({ customers, suppliers }));
  }, []);

  const changeTab = (t: Tab) => {
    setTab(t);
    router.replace({ pathname: '/dashboard/governance/conflicts', query: t === 'gifts' ? { tab: 'gifts' } : {} }, undefined, { shallow: true });
  };

  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const decl = data.declarations.find((d) => d.id === openDecl) || null;
  const gift = data.gifts.find((x) => x.id === openGift) || null;

  return (
    <GovPage title={TITLE} line={LINE} actions={<>
      {data.can_manage && <button onClick={() => setThreshold(true)}>Gift threshold</button>}
      {canEdit && (tab === 'declarations'
        ? <button className="primary" onClick={() => setEditDecl('new')}>Declare an interest</button>
        : <button className="primary" onClick={() => setEditGift('new')}>Record a gift</button>)}
    </>}>
      <Tabs<Tab> value={tab} onChange={changeTab} options={[
        { id: 'declarations', label: `Conflicts of interest (${data.declarations.length})` },
        { id: 'gifts', label: `Gifts and hospitality (${data.gifts.length})` }
      ]} />

      {tab === 'declarations'
        ? <Declarations data={data} canEdit={canEdit} onOpen={setOpenDecl} onNew={() => setEditDecl('new')} onChanged={reload} />
        : <Gifts data={data} canEdit={canEdit} onOpen={setOpenGift} onNew={() => setEditGift('new')} />}

      <Drawer open={!!decl} title={decl ? `${decl.person}: ${KIND[decl.kind]}` : ''} subtitle={decl ? `${decl.counterparty_name} · declared ${day(decl.declared_on)}` : ''} width={620}
        onClose={() => setOpenDecl(null)}
        footer={decl && canEdit && (data.can_manage || (decl.mine && decl.decision === 'pending')) ? <button onClick={() => setEditDecl(decl)}>Edit</button> : undefined}>
        {decl && <DeclDetail d={decl} canManage={data.can_manage} onChanged={reload} />}
      </Drawer>

      <Drawer open={!!gift} title={gift ? `${gift.direction === 'given' ? 'Given to' : 'Received from'} ${gift.counterparty_name}` : ''}
        subtitle={gift ? `${gift.person} · ${day(gift.occurred_on)} · ${amount(gift.value, gift.currency)}` : ''} width={620}
        onClose={() => setOpenGift(null)}
        footer={gift && canEdit && (data.can_manage || (gift.mine && (gift.status === 'pending' || gift.status === 'not_needed'))) ? <button onClick={() => setEditGift(gift)}>Edit</button> : undefined}>
        {gift && <GiftDetail x={gift} data={data} onChanged={reload} />}
      </Drawer>

      {editDecl && <DeclForm d={editDecl === 'new' ? null : editDecl} data={data} parties={parties} onClose={() => setEditDecl(null)}
        onSaved={(id) => { setEditDecl(null); reload(); setOpenDecl(id); }} onDeleted={() => { setEditDecl(null); setOpenDecl(null); reload(); }} />}
      {editGift && <GiftForm x={editGift === 'new' ? null : editGift} data={data} parties={parties} onClose={() => setEditGift(null)}
        onSaved={(id) => { setEditGift(null); reload(); setOpenGift(id); }} onDeleted={() => { setEditGift(null); setOpenGift(null); reload(); }} />}
      {threshold && <ThresholdForm data={data} onClose={() => setThreshold(false)} onSaved={() => { setThreshold(false); reload(); }} />}
    </GovPage>
  );
}

// ============================================================ conflicts of interest
type DView = 'all' | 'pending' | 'managed' | 'review';

function Declarations({ data, canEdit, onOpen, onNew, onChanged }: { data: Data; canEdit: boolean; onOpen: (id: string) => void; onNew: () => void; onChanged: () => void }) {
  const [q, setQ] = useState('');
  const [view, setView] = useState<DView>('all');
  const { busy, run } = useSubmit();
  const list = data.declarations;
  const pending = list.filter((d) => d.decision === 'pending');
  const managed = list.filter((d) => d.decision === 'managed');
  const reviewDue = list.filter((d) => d.decision !== 'pending' && d.decision !== 'no_action' && d.review_on && d.review_on <= todayIso());
  const confirmed = data.staff.filter((s) => s.confirmed_at);
  const me = data.staff.find((s) => s.is_me);
  const matching = list.filter((d) => hasText(q, d.person, d.counterparty_name, d.description, KIND[d.kind]));
  const inView = (d: Decl, v: DView) => v === 'all' || (v === 'pending' ? d.decision === 'pending' : v === 'managed' ? d.decision === 'managed' : reviewDue.includes(d));
  const shown = matching.filter((d) => inView(d, view));
  const viewCount = (v: DView) => matching.filter((d) => inView(d, v)).length;

  const confirm = (s?: StaffRow) => run(async () => {
    try {
      await rpc('grc', 'confirm_coi_year', { p_employee: s?.employee_id || null, p_user: s?.user_id || null });
      toast.success(s && !s.is_me ? `Confirmation recorded for ${s.name}` : `Thanks, your ${data.year} confirmation is done`);
      onChanged();
    } catch (err: any) { toast.error('Couldn’t record it', { detail: err.message }); }
  });
  const undo = () => run(async () => {
    try { await rpc('grc', 'undo_coi_confirmation', { p_employee: null, p_user: null }); toast.success('Confirmation removed'); onChanged(); } catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
  });

  return (
    <>
      <div className="stats">
        <Stat label="Waiting for a decision" value={pending.length} tone={pending.length ? 'warn' : 'good'} note={data.can_manage ? 'Open one to decide' : 'A manager reviews each one'} />
        <Stat label="Managed with steps" value={managed.length} note={`${list.filter((d) => d.decision === 'not_allowed').length} not allowed`} />
        <Stat label="Review due" value={reviewDue.length} tone={reviewDue.length ? 'warn' : 'good'} note="Check the steps still work" />
        {data.can_manage
          ? <Stat label={`Confirmed for ${data.year}`} value={data.staff.length ? `${Math.round((confirmed.length / data.staff.length) * 100)}%` : '-'}
              tone={data.staff.length && confirmed.length === data.staff.length ? 'good' : data.staff.length ? 'warn' : undefined} note={`${confirmed.length} of ${data.staff.length} people`} />
          : <Stat label={`Your ${data.year} confirmation`} value={me?.confirmed_at ? 'Done' : 'Not yet'} tone={me?.confirmed_at ? 'good' : 'warn'} note={me?.confirmed_at ? day(me.confirmed_at) : 'Confirm below'} />}
      </div>

      {me && canEdit && (
        <div className="card">
          {me.confirmed_at ? (
            <div className={g.actions} style={{ justifyContent: 'space-between' }}>
              <span>You confirmed for {data.year} on {day(me.confirmed_at)}{me.method === 'recorded' ? ', recorded by a manager' : ''}. Declare anything new as it comes up.</span>
              {me.method === 'self' && <button className="small" disabled={busy} onClick={undo}>Undo</button>}
            </div>
          ) : (
            <div className={g.actions} style={{ justifyContent: 'space-between' }}>
              <span>Once a year, confirm you have nothing {me.declared ? 'else ' : ''}to declare. If you do, declare it first.</span>
              <button className="primary always" disabled={busy} onClick={() => confirm()}>I have nothing {me.declared ? 'else ' : ''}to declare for {data.year}</button>
            </div>
          )}
        </div>
      )}

      <div className="card table-wrap">
        {list.length === 0 ? (
          <EmptyState icon="docs" title="No declarations yet" line="Declare a shareholding in a supplier, a relative at a customer, or a second job, so a manager can decide what to do." action={canEdit ? { label: 'Declare an interest', onClick: onNew } : undefined} />
        ) : (
          <>
          <ListFilter<DView> q={q} onQ={setQ} placeholder="Search by person, party or text" value={view} onChange={setView} shown={shown.length} noun="declarations"
            options={[{ value: 'all', label: `All (${viewCount('all')})` }, { value: 'pending', label: `Waiting (${viewCount('pending')})` }, { value: 'managed', label: `Managed (${viewCount('managed')})` }, { value: 'review', label: `Review due (${viewCount('review')})` }]} />
          {shown.length === 0 ? <EmptyState compact icon="docs" title="No declarations match" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); } }} /> : (
          <table>
            <thead><tr><th>Person</th><th>Interest</th><th>With</th><th>Declared</th><th>Review</th><th>Decision</th></tr></thead>
            <tbody>
              {shown.map((d) => (
                <tr key={d.id} {...openRow(() => onOpen(d.id))}>
                  <td><strong>{d.person}</strong>{d.mine && <div className="muted small">You</div>}</td>
                  <td className="wrap">{KIND[d.kind]}<div className="muted small">{d.description.length > 90 ? `${d.description.slice(0, 90)}...` : d.description}</div></td>
                  <td className="wrap">{d.counterparty_name}<div className="muted small">{PARTY_TYPE[d.counterparty_type]}</div></td>
                  <td>{day(d.declared_on)}</td>
                  <td>{d.review_on ? <span className={d.review_on <= todayIso() && d.decision !== 'no_action' ? g.bad : ''}>{day(d.review_on)}</span> : '-'}</td>
                  <td><Pill tone={DECISION[d.decision].tone}>{DECISION[d.decision].label}</Pill></td>
                </tr>
              ))}
            </tbody>
          </table>
          )}
          </>
        )}
      </div>

      {data.can_manage && data.staff.length > 0 && (
        <details className="card">
          <summary><strong>Yearly confirmations for {data.year}</strong> <span className="muted small">{confirmed.length} of {data.staff.length} done</span></summary>
          <ul className={g.list}>
            {data.staff.map((s) => (
              <li key={personKey(s)}>
                <div className={g.grow}><strong>{s.name}{s.is_me ? ' (you)' : ''}</strong>
                  <span className="muted small">{s.confirmed_at ? `${s.method === 'recorded' ? 'Recorded by a manager' : 'Confirmed in the app'}, ${day(s.confirmed_at)}` : s.declared ? `Declared something in ${data.year}` : 'Not confirmed'}</span>
                </div>
                {s.confirmed_at ? <Pill tone="good">Confirmed</Pill> : <button className="small" disabled={busy} onClick={() => confirm(s)}>{s.is_me ? 'Confirm' : 'Record confirmation'}</button>}
              </li>
            ))}
          </ul>
          <span className="muted small">Use Record confirmation for staff who confirmed on paper or don’t have a login.</span>
        </details>
      )}
    </>
  );
}

function DeclDetail({ d, canManage, onChanged }: { d: Decl; canManage: boolean; onChanged: () => void }) {
  const [decision, setDecision] = useState(d.decision === 'pending' ? 'no_action' : d.decision);
  const [steps, setSteps] = useState(d.mitigation);
  const [review, setReview] = useState(d.review_on || '');
  const { busy, run } = useSubmit();
  useEffect(() => { setDecision(d.decision === 'pending' ? 'no_action' : d.decision); setSteps(d.mitigation); setReview(d.review_on || ''); }, [d.id, d.decision, d.mitigation, d.review_on]);

  const save = (e: FormEvent, value = decision) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'review_coi_declaration', { p_id: d.id, p_decision: value, p_mitigation: steps, p_review_on: review || null });
        toast.success(value === 'pending' ? 'Decision cleared' : `Marked ${DECISION[value].label.toLowerCase()}`);
        onChanged();
      } catch (err: any) { toast.error('Couldn’t save the decision', { detail: err.message }); }
    });
  };

  return (
    <div>
      <div className={g.section}>
        <h4>What was declared<Pill tone={DECISION[d.decision].tone}>{DECISION[d.decision].label}</Pill></h4>
        <p className={g.text}>{d.description}</p>
        <dl className={g.kv}>
          <div><dt>Kind</dt><dd>{KIND[d.kind]}</dd></div>
          <div><dt>Other party</dt><dd>{d.counterparty_name} ({PARTY_TYPE[d.counterparty_type].toLowerCase()})</dd></div>
          <div><dt>Declared on</dt><dd>{day(d.declared_on)}</dd></div>
          {d.recorded_by && <div><dt>Recorded by</dt><dd>{d.recorded_by}</dd></div>}
        </dl>
      </div>
      {d.decision !== 'pending' && (
        <div className={g.section}>
          <h4>Decision</h4>
          <span className="muted small">{d.decided_by ? `${d.decided_by}, ` : ''}{when(d.decided_at)}{d.review_on ? `. Review by ${day(d.review_on)}` : ''}</span>
          {d.mitigation && <p className={g.text}>{d.mitigation}</p>}
        </div>
      )}
      {canManage && (
        <div className={g.section}>
          <h4>{d.decision === 'pending' ? 'Decide' : 'Change the decision'}</h4>
          <form onSubmit={(e) => save(e)} className={g.fields}>
            <label>Decision
              <select value={decision} onChange={(e) => setDecision(e.target.value)}>
                <option value="no_action">No action needed</option>
                <option value="managed">Managed with steps</option>
                <option value="not_allowed">Not allowed</option>
              </select>
            </label>
            {decision !== 'no_action' && (
              <label>{decision === 'managed' ? 'Steps that manage it' : 'What happens next'}
                <textarea required={decision === 'managed'} maxLength={4000} value={steps} onChange={(e) => setSteps(e.target.value)}
                  placeholder={decision === 'managed' ? 'For example: does not approve orders or invoices for this supplier; a second person signs off' : 'For example: give up the directorship within 30 days'} />
              </label>
            )}
            <label>Review by<input type="date" value={review} onChange={(e) => setReview(e.target.value)} /></label>
            {decision === 'managed' && !review && <span className="muted small">Leave it empty to review in a year.</span>}
            <div className="form-actions">
              {d.decision !== 'pending' && <button type="button" disabled={busy} onClick={(e) => save(e as unknown as FormEvent, 'pending')} style={{ marginRight: 'auto' }}>Clear decision</button>}
              <button className="primary" disabled={busy}>Save decision</button>
            </div>
          </form>
        </div>
      )}
    </div>
  );
}

// ============================================================ shared form parts
function PersonPick({ data, value, onChange }: { data: Data; value: string; onChange: (v: string) => void }) {
  if (!data.can_manage) return null;
  return (
    <label>Person
      <select value={value} onChange={(e) => onChange(e.target.value)}>
        <option value="">Me</option>
        {data.staff.filter((s) => !s.is_me).map((s) => <option key={personKey(s)} value={personKey(s)}>{s.name}</option>)}
      </select>
    </label>
  );
}

function PartyPick({ value, onChange, parties }: { value: Counterparty; onChange: (v: Counterparty) => void; parties: Parties }) {
  const list = value.counterparty_type === 'customer' ? parties.customers : value.counterparty_type === 'supplier' ? parties.suppliers : [];
  const known = !value.counterparty_id || list.some((p) => p.id === value.counterparty_id);
  return (
    <div className="form-grid">
      <label>Other party is
        <select value={value.counterparty_type} onChange={(e) => onChange({ counterparty_type: e.target.value as Counterparty['counterparty_type'], counterparty_id: null, counterparty_name: value.counterparty_type === 'other' ? value.counterparty_name : '' })}>
          <option value="customer">A customer</option>
          <option value="supplier">A supplier</option>
          <option value="other">Someone else</option>
        </select>
      </label>
      {value.counterparty_type === 'other' ? (
        <label>Name<input required maxLength={200} value={value.counterparty_name} onChange={(e) => onChange({ ...value, counterparty_name: e.target.value })} placeholder="Company or person" /></label>
      ) : (
        <label>{value.counterparty_type === 'customer' ? 'Customer' : 'Supplier'}
          <select required value={value.counterparty_id || ''} onChange={(e) => onChange({ ...value, counterparty_id: e.target.value || null })}>
            <option value="">Choose</option>
            {!known && <option value={value.counterparty_id || ''}>{value.counterparty_name}</option>}
            {list.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
          </select>
          {list.length === 0 && <span className="muted small">None you can see. Choose Someone else and type the name.</span>}
        </label>
      )}
    </div>
  );
}

const startParty = (r: Counterparty | null): Counterparty =>
  r ? { counterparty_type: r.counterparty_type, counterparty_id: r.counterparty_id, counterparty_name: r.counterparty_name } : { counterparty_type: 'supplier', counterparty_id: null, counterparty_name: '' };

function DeclForm({ d, data, parties, onClose, onSaved, onDeleted }: { d: Decl | null; data: Data; parties: Parties; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void }) {
  const [person, setPerson] = useState('');
  const [kind, setKind] = useState(d?.kind || 'financial');
  const [party, setParty] = useState<Counterparty>(startParty(d));
  const [description, setDescription] = useState(d?.description || '');
  const [declaredOn, setDeclaredOn] = useState(d?.declared_on || todayIso());
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const canDelete = d && (data.can_manage || (d.mine && d.decision === 'pending'));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('grc', 'save_coi_declaration', { p_id: d?.id || null, p_data: { ...splitKey(person), kind, ...party, description, declared_on: declaredOn } });
        toast.success(d ? 'Saved' : 'Declared', { detail: d ? undefined : 'A manager will review it.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!d || !confirmDelete('this declaration')) return;
    run(async () => {
      try { await rpc('grc', 'delete_coi_record', { p_kind: 'declaration', p_id: d.id }); toast.success('Declaration deleted'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={d ? 'Edit declaration' : 'Declare an interest'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          {!d && <PersonPick data={data} value={person} onChange={setPerson} />}
          <label>Kind of interest<select value={kind} onChange={(e) => setKind(e.target.value)}>{Object.entries(KIND).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Declared on<input type="date" required max={todayIso()} value={declaredOn} onChange={(e) => setDeclaredOn(e.target.value)} /></label>
        </div>
        <PartyPick value={party} onChange={setParty} parties={parties} />
        <label>Describe it<textarea required maxLength={4000} value={description} onChange={(e) => setDescription(e.target.value)}
          placeholder="For example: I own 5 percent of this supplier through a family company" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {canDelete && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{d ? 'Save' : 'Declare'}</button>
        </div>
      </form>
    </Modal>
  );
}

// ============================================================ gifts and hospitality
type GView = 'all' | 'waiting' | 'given' | 'received' | 'official';

function Gifts({ data, canEdit, onOpen, onNew }: { data: Data; canEdit: boolean; onOpen: (id: string) => void; onNew: () => void }) {
  const [q, setQ] = useState('');
  const [view, setView] = useState<GView>('all');
  const list = data.gifts;
  const year = String(data.year);
  const thisYear = list.filter((x) => x.occurred_on.startsWith(year) && x.status !== 'declined');
  const total = (dir: 'given' | 'received') => thisYear.filter((x) => x.direction === dir).reduce((a, x) => a + (Number(x.base_value) || 0), 0);
  const waiting = list.filter((x) => x.status === 'pending');
  const officials = list.filter((x) => x.public_official);
  const matching = list.filter((x) => hasText(q, x.person, x.counterparty_name, x.description, x.currency));
  const inView = (x: Gift, v: GView) => v === 'all' || (v === 'waiting' ? x.status === 'pending' : v === 'official' ? x.public_official : x.direction === v);
  const shown = matching.filter((x) => inView(x, view));
  const viewCount = (v: GView) => matching.filter((x) => inView(x, v)).length;

  return (
    <>
      <div className="stats">
        <Stat label="Waiting for approval" value={waiting.length} tone={waiting.length ? 'warn' : 'good'} note={`Above ${amount(data.threshold, data.base_currency)}, or a public official`} />
        <Stat label={`Received in ${data.year}`} value={amount(total('received'), data.base_currency)} note={`${thisYear.filter((x) => x.direction === 'received').length} recorded`} />
        <Stat label={`Given in ${data.year}`} value={amount(total('given'), data.base_currency)} note={`${thisYear.filter((x) => x.direction === 'given').length} recorded`} />
        <Stat label="Public officials" value={officials.length} tone={officials.some((x) => x.status === 'pending') ? 'warn' : undefined} note="Always need approval" />
      </div>

      <div className="card table-wrap">
        {list.length === 0 ? (
          <EmptyState icon="docs" title="No gifts recorded yet" line="Record gifts, meals, tickets and trips you give or receive through work. Small ones are logged; bigger ones go to a manager." action={canEdit ? { label: 'Record a gift', onClick: onNew } : undefined} />
        ) : (
          <>
          <ListFilter<GView> q={q} onQ={setQ} placeholder="Search by person, party or text" value={view} onChange={setView} shown={shown.length} noun="gifts"
            options={[{ value: 'all', label: `All (${viewCount('all')})` }, { value: 'waiting', label: `Waiting (${viewCount('waiting')})` }, { value: 'received', label: `Received (${viewCount('received')})` }, { value: 'given', label: `Given (${viewCount('given')})` }, { value: 'official', label: `Officials (${viewCount('official')})` }]} />
          {shown.length === 0 ? <EmptyState compact icon="docs" title="No gifts match" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); } }} /> : (
          <table>
            <thead><tr><th>Date</th><th>Person</th><th>Gift</th><th>With</th><th className="num">Value</th><th>Status</th></tr></thead>
            <tbody>
              {shown.map((x) => (
                <tr key={x.id} {...openRow(() => onOpen(x.id))}>
                  <td>{day(x.occurred_on)}</td>
                  <td><strong>{x.person}</strong>{x.mine && <div className="muted small">You</div>}</td>
                  <td className="wrap">{x.direction === 'given' ? 'Given' : 'Received'}: {x.description.length > 70 ? `${x.description.slice(0, 70)}...` : x.description}</td>
                  <td className="wrap">{x.counterparty_name}<div className="muted small">{PARTY_TYPE[x.counterparty_type]}{x.public_official ? ' · public official' : ''}</div></td>
                  <td className="num">{amount(x.value, x.currency)}{x.currency !== data.base_currency && <div className="muted small">{x.base_value === null ? 'No rate' : amount(x.base_value, data.base_currency)}</div>}</td>
                  <td><Pill tone={GIFT_STATUS[x.status].tone}>{GIFT_STATUS[x.status].label}</Pill></td>
                </tr>
              ))}
            </tbody>
          </table>
          )}
          </>
        )}
      </div>
    </>
  );
}

function GiftDetail({ x, data, onChanged }: { x: Gift; data: Data; onChanged: () => void }) {
  const [note, setNote] = useState(x.decision_note);
  const { busy, run } = useSubmit();
  useEffect(() => { setNote(x.decision_note); }, [x.id, x.decision_note]);
  const decide = (value: 'approved' | 'declined' | 'pending') => run(async () => {
    try {
      await rpc('grc', 'decide_gift', { p_id: x.id, p_decision: value, p_note: note });
      toast.success(value === 'pending' ? 'Decision cleared' : value === 'approved' ? 'Approved' : 'Declined');
      onChanged();
    } catch (err: any) { toast.error('Couldn’t save the decision', { detail: err.message }); }
  });
  const why = x.public_official ? 'A public official is involved, so it needs approval at any value.'
    : x.base_value === null ? `There is no ${x.currency} exchange rate for this date, so a manager checks it.`
    : x.needs_approval ? `It is above the ${amount(data.threshold, data.base_currency)} threshold.` : `It is under the ${amount(data.threshold, data.base_currency)} threshold, so it is just logged.`;

  return (
    <div>
      <div className={g.section}>
        <h4>Details<Pill tone={GIFT_STATUS[x.status].tone}>{GIFT_STATUS[x.status].label}</Pill></h4>
        <p className={g.text}>{x.description}</p>
        <dl className={g.kv}>
          <div><dt>{x.direction === 'given' ? 'Given by' : 'Received by'}</dt><dd>{x.person}</dd></div>
          <div><dt>{x.direction === 'given' ? 'Given to' : 'From'}</dt><dd>{x.counterparty_name} ({PARTY_TYPE[x.counterparty_type].toLowerCase()})</dd></div>
          <div><dt>Value</dt><dd>{amount(x.value, x.currency)}{x.currency !== data.base_currency && x.base_value !== null ? ` (${amount(x.base_value, data.base_currency)})` : ''}</dd></div>
          <div><dt>Date</dt><dd>{day(x.occurred_on)}</dd></div>
          <div><dt>Public official</dt><dd>{x.public_official ? 'Yes' : 'No'}</dd></div>
          {x.recorded_by && <div><dt>Recorded by</dt><dd>{x.recorded_by}</dd></div>}
        </dl>
        <span className="muted small">{why}</span>
      </div>
      {(x.status === 'approved' || x.status === 'declined') && (
        <div className={g.section}>
          <h4>Decision</h4>
          <span className="muted small">{x.decided_by ? `${x.decided_by}, ` : ''}{when(x.decided_at)}</span>
          {x.decision_note && <p className={g.text}>{x.decision_note}</p>}
        </div>
      )}
      {data.can_manage && x.needs_approval && (
        <div className={g.section}>
          <h4>{x.status === 'pending' ? 'Approve or decline' : 'Change the decision'}</h4>
          <label className={g.fields}>Note<textarea maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Needed to decline, for example: return the tickets with a thank-you note" /></label>
          <div className="form-actions">
            {x.status !== 'pending' && <button type="button" disabled={busy} onClick={() => decide('pending')} style={{ marginRight: 'auto' }}>Clear decision</button>}
            <button type="button" className="danger" disabled={busy} onClick={() => decide('declined')}>Decline</button>
            <button type="button" className="primary" disabled={busy} onClick={() => decide('approved')}>Approve</button>
          </div>
        </div>
      )}
    </div>
  );
}

function GiftForm({ x, data, parties, onClose, onSaved, onDeleted }: { x: Gift | null; data: Data; parties: Parties; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void }) {
  const [person, setPerson] = useState('');
  const [direction, setDirection] = useState<'given' | 'received'>(x?.direction || 'received');
  const [party, setParty] = useState<Counterparty>(startParty(x));
  const [description, setDescription] = useState(x?.description || '');
  const [value, setValue] = useState(x ? String(x.value) : '');
  const [currency, setCurrency] = useState(x?.currency || data.base_currency);
  const [occurredOn, setOccurredOn] = useState(x?.occurred_on || todayIso());
  const [official, setOfficial] = useState(x?.public_official || false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const canDelete = x && (data.can_manage || (x.mine && (x.status === 'pending' || x.status === 'not_needed')));
  const over = currency === data.base_currency && Number(value) > Number(data.threshold);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const r = await rpc<{ id: string; status: string }>('grc', 'save_gift', {
          p_id: x?.id || null,
          p_data: { ...(x ? {} : splitKey(person)), direction, ...party, description, value, currency, occurred_on: occurredOn, public_official: official }
        });
        toast.success(x ? 'Saved' : 'Recorded', { detail: r.status === 'pending' ? 'It needs a manager’s approval.' : r.status === 'not_needed' ? 'Under the threshold, so no approval is needed.' : undefined });
        onSaved(r.id);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!x || !confirmDelete('this gift record')) return;
    run(async () => {
      try { await rpc('grc', 'delete_coi_record', { p_kind: 'gift', p_id: x.id }); toast.success('Gift record deleted'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={x ? 'Edit gift or hospitality' : 'Record a gift or hospitality'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          {!x && <PersonPick data={data} value={person} onChange={setPerson} />}
          <label>Given or received<select value={direction} onChange={(e) => setDirection(e.target.value as 'given' | 'received')}><option value="received">Received</option><option value="given">Given</option></select></label>
          <label>Date<input type="date" required max={todayIso()} value={occurredOn} onChange={(e) => setOccurredOn(e.target.value)} /></label>
        </div>
        <PartyPick value={party} onChange={setParty} parties={parties} />
        <label>What it was<textarea required maxLength={2000} value={description} onChange={(e) => setDescription(e.target.value)} placeholder="For example: two tickets to the final, with dinner" /></label>
        <div className="form-grid">
          <label>Value<input required type="number" inputMode="decimal" min={0} step="0.01" value={value} onChange={(e) => setValue(e.target.value)} placeholder="Best estimate" /></label>
          <label>Currency<input required maxLength={3} pattern="[A-Za-z]{3}" value={currency} onChange={(e) => setCurrency(e.target.value.toUpperCase())} /></label>
        </div>
        <label className={g.check}><input type="checkbox" checked={official} onChange={(e) => setOfficial(e.target.checked)} /> A public official is involved (government, customs, regulator, state-owned company)</label>
        <span className="muted small">
          {official ? 'Gifts involving public officials always need a manager’s approval.'
            : over ? `This is above the ${amount(data.threshold, data.base_currency)} threshold, so a manager will approve or decline it.`
            : `Above ${amount(data.threshold, data.base_currency)} needs a manager’s approval. Other currencies are converted with your exchange rates.`}
        </span>
        {x && (x.status === 'approved' || x.status === 'declined') && <span className="muted small">Changing the value, currency, direction or official flag sends it back for a new decision.</span>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {canDelete && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{x ? 'Save' : 'Record'}</button>
        </div>
      </form>
    </Modal>
  );
}

function ThresholdForm({ data, onClose, onSaved }: { data: Data; onClose: () => void; onSaved: () => void }) {
  const [value, setValue] = useState(String(Number(data.threshold)));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'save_coi_settings', { p_threshold: Number(value) });
        toast.success('Threshold saved', { detail: 'Gifts still waiting were checked again against it.' });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Gift threshold" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Approval needed above ({data.base_currency})<input required type="number" inputMode="decimal" min={0} step="0.01" value={value} onChange={(e) => setValue(e.target.value)} /></label>
        <span className="muted small">Gifts and hospitality worth more than this, given or received, go to a manager. Public officials always do. Decided gifts keep their decision.</span>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
      </form>
    </Modal>
  );
}

import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { GovPage, ListFilter, Loading, Person, PersonSelect, Pill, Stat, confirmDelete, day, dueText, hasText, openRow, todayIso, useRpc } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// A recorded check: staff look the name up on the official lists, then record what they found here.
// Nothing is sent to an outside screening service.
export default function Screening() {
  return <AppShell><ScreeningApp /></AppShell>;
}

type Result = 'clear' | 'potential_match' | 'confirmed_match';
type Decision = 'pending' | 'approved' | 'false_positive' | 'rejected' | 'escalated';
type Check = {
  id: string; subject_type: 'customer' | 'supplier' | 'person'; customer_id: string | null; vendor_id: string | null;
  subject_name: string; country: string; lists: string[]; local_list: string; screened_on: string; screened_by_id: string | null; screened_by: string | null;
  result: Result; match_details: string; decision: Decision; decision_note: string; reviewed_by_id: string | null; reviewed_by: string | null;
  reviewed_on: string | null; kyc_level: 'simplified' | 'standard' | 'enhanced'; pep: boolean; documents: string[]; documents_note: string;
  rescreen_on: string; is_latest: boolean; updated_at: string;
};
type Party = { id: string; name: string };
type Data = {
  screenings: Check[]; customers: Party[]; suppliers: Party[]; watchlists: { list_name: string; names: number }[]; people: Person[]; can_manage: boolean;
  stats: { due_rescreen: number; due_soon: number; open_potential: number; open_confirmed: number; parties: number };
};
type Hit = { list_name: string; name: string; country: string | null; score: number };

const LISTS: Record<string, string> = { un: 'UN Security Council', ofac_sdn: 'OFAC SDN (US)', eu: 'EU consolidated', uk_hmt: 'UK HMT (OFSI)', local: 'Local list' };
const SHORT: Record<string, string> = { un: 'UN', ofac_sdn: 'OFAC', eu: 'EU', uk_hmt: 'UK HMT', local: 'Local' };
const SUBJECT: Record<string, string> = { customer: 'Customer', supplier: 'Supplier', person: 'Person' };
const RESULT: Record<Result, { label: string; tone: 'good' | 'warn' | 'bad' }> = {
  clear: { label: 'Clear', tone: 'good' }, potential_match: { label: 'Potential match', tone: 'warn' }, confirmed_match: { label: 'Confirmed match', tone: 'bad' }
};
const DECISION: Record<Decision, { label: string; tone: 'good' | 'warn' | 'bad' | 'info' | 'muted' }> = {
  pending: { label: 'Waiting for review', tone: 'warn' }, approved: { label: 'Approved', tone: 'good' },
  false_positive: { label: 'Not the same party', tone: 'good' }, rejected: { label: 'Do not deal', tone: 'bad' }, escalated: { label: 'Escalated', tone: 'info' }
};
const KYC: Record<string, string> = { simplified: 'Simplified', standard: 'Standard', enhanced: 'Enhanced' };
const DOCS: Record<string, string> = {
  id_document: 'ID or passport', proof_of_address: 'Proof of address', company_registration: 'Company registration',
  ownership: 'Owners and directors', source_of_funds: 'Source of funds', tax_certificate: 'Tax certificate', bank_reference: 'Bank reference', other: 'Other'
};
// Decisions allowed for each result, as the database enforces them
const ALLOWED: Record<Result, Decision[]> = {
  clear: ['approved', 'pending'], potential_match: ['pending', 'false_positive', 'escalated', 'rejected'], confirmed_match: ['pending', 'rejected', 'escalated']
};
const partyKey = (c: Pick<Check, 'subject_type' | 'customer_id' | 'vendor_id' | 'subject_name'>) =>
  c.customer_id ? `c:${c.customer_id}` : c.vendor_id ? `v:${c.vendor_id}` : `${c.subject_type}:${c.subject_name.trim().replace(/\s+/g, ' ').toLowerCase()}`;
const plusYear = (iso: string) => {
  const d = new Date(`${iso}T00:00:00`);
  d.setFullYear(d.getFullYear() + 1);
  return d.toISOString().slice(0, 10);
};
const isDue = (c: Check) => c.is_latest && c.decision !== 'rejected' && c.rescreen_on <= todayIso();

type View = 'current' | 'due' | 'open' | 'history';
const TITLE = 'Sanctions and KYC screening';
const LINE = 'Check customers, suppliers and people against the sanctions lists before you deal with them, record what you found and who decided, and screen again each year.';

function ScreeningApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<Data>('screenings');
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('current');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<{ check: Check | null; from?: Check } | null>(null);

  useEffect(() => {
    if (typeof router.query.id === 'string') setOpenId(router.query.id);
  }, [router.query.id]);

  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const matching = data.screenings.filter((c) => hasText(q, c.subject_name, c.country, SUBJECT[c.subject_type], c.match_details, c.local_list, ...c.lists.map((l) => SHORT[l])));
  const inView = (c: Check, v: View) => v === 'history' || (v === 'current' ? c.is_latest : v === 'due' ? isDue(c) : c.result !== 'clear' && c.decision === 'pending');
  const shown = matching.filter((c) => inView(c, view));
  const count = (v: View) => matching.filter((c) => inView(c, v)).length;
  const open = data.screenings.find((c) => c.id === openId) || null;
  const history = open ? data.screenings.filter((c) => c.id !== open.id && partyKey(c) === partyKey(open)) : [];

  return (
    <GovPage title={TITLE} line={LINE} actions={canEdit ? <button className="primary" onClick={() => setEditing({ check: null })}>Screen someone</button> : undefined}>
      <div className="stats">
        <Stat label="Due for rescreen" value={data.stats.due_rescreen} tone={data.stats.due_rescreen ? 'warn' : 'good'}
          note={data.stats.due_soon ? `${data.stats.due_soon} more in the next 30 days` : 'Each party is screened again after 12 months'} />
        <Stat label="Open potential matches" value={data.stats.open_potential} tone={data.stats.open_potential ? 'warn' : 'good'}
          note={data.stats.open_confirmed ? `${data.stats.open_confirmed} confirmed ${data.stats.open_confirmed === 1 ? 'match needs' : 'matches need'} a decision` : 'Waiting for an owner or admin to decide'} />
        <Stat label="Parties screened" value={data.stats.parties} note={`${data.screenings.length} ${data.screenings.length === 1 ? 'check' : 'checks'} on record`} />
      </div>

      <p className="muted small" style={{ margin: 0 }}>
        Get-ly doesn’t look names up for you. Search the official lists, then record which lists you checked and what you found.
        {data.watchlists.length > 0 && <> Lists you loaded on the <Link href="/dashboard/accounting/bank-compliance">compliance page</Link> are checked as you type a name.</>}
      </p>

      <div className="card table-wrap">
        {data.screenings.length === 0 ? (
          <EmptyState icon="check" title="No checks recorded yet" line="Screen new customers and suppliers before the first order or payment, and anyone in a high-risk country."
            action={canEdit ? { label: 'Screen someone', onClick: () => setEditing({ check: null }) } : undefined} />
        ) : (
          <>
            <ListFilter<View> q={q} onQ={setQ} placeholder="Search names" value={view} onChange={setView} shown={shown.length} noun="checks"
              options={[{ value: 'current', label: `Latest (${count('current')})` }, { value: 'due', label: `Due (${count('due')})` }, { value: 'open', label: `Needs a decision (${count('open')})` }, { value: 'history', label: `All checks (${count('history')})` }]} />
            {shown.length === 0 ? <EmptyState compact icon="search" title="No checks match" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('current'); } }} /> : (
              <table>
                <thead><tr><th>Name</th><th>Lists</th><th>Screened</th><th>Result</th><th>Decision</th><th>KYC</th><th>Rescreen</th></tr></thead>
                <tbody>
                  {shown.map((c) => (
                    <tr key={c.id} {...openRow(() => setOpenId(c.id))}>
                      <td className="wrap"><strong>{c.subject_name}</strong><div className="muted small">{SUBJECT[c.subject_type]}{c.country ? ` · ${c.country}` : ''}{c.pep ? ' · politically exposed' : ''}</div></td>
                      <td className="wrap small">{c.lists.map((l) => SHORT[l]).join(', ')}</td>
                      <td>{day(c.screened_on)}</td>
                      <td><Pill tone={RESULT[c.result].tone}>{RESULT[c.result].label}</Pill></td>
                      <td><Pill tone={DECISION[c.decision].tone}>{DECISION[c.decision].label}</Pill></td>
                      <td>{KYC[c.kyc_level]}</td>
                      <td>{!c.is_latest ? <span className="muted small">Rescreened</span> : c.decision === 'rejected' ? <span className="muted small">Not needed</span>
                        : <span className={isDue(c) ? g.bad : ''}>{day(c.rescreen_on)}</span>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </>
        )}
      </div>

      <Drawer open={!!open} title={open?.subject_name || ''} subtitle={open ? `${SUBJECT[open.subject_type]} · screened ${day(open.screened_on)}` : ''} width={640}
        onClose={() => { setOpenId(null); if (router.query.id) router.replace('/dashboard/governance/screening', undefined, { shallow: true }); }}
        footer={open && canEdit ? <><button onClick={() => setEditing({ check: null, from: open })}>Screen again</button><button onClick={() => setEditing({ check: open })}>Edit</button></> : undefined}>
        {open && <CheckDetail check={open} history={history} canManage={data.can_manage} onChanged={reload} onOpen={setOpenId} />}
      </Drawer>

      {editing && <CheckForm check={editing.check} from={editing.from} data={data} onClose={() => setEditing(null)}
        onSaved={(id) => { setEditing(null); reload(); setOpenId(id); }} onDeleted={() => { setEditing(null); setOpenId(null); reload(); }} />}
    </GovPage>
  );
}

function CheckDetail({ check, history, canManage, onChanged, onOpen }: { check: Check; history: Check[]; canManage: boolean; onChanged: () => void; onOpen: (id: string) => void }) {
  const [note, setNote] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => { setNote(''); }, [check.id]);
  const decide = (decision: Decision) => {
    if (!note.trim()) { toast.error('Add a note first', { detail: 'Say why you decided this, for example a different date of birth.' }); return; }
    run(async () => {
      try {
        await rpc('grc', 'decide_screening', { p_id: check.id, p_decision: decision, p_note: note });
        toast.success(`Recorded: ${DECISION[decision].label.toLowerCase()}`);
        onChanged();
      } catch (err: any) { toast.error('Couldn’t record the decision', { detail: err.message }); }
    });
  };
  const waiting = check.result !== 'clear' && check.decision === 'pending';

  return (
    <div>
      {waiting && (
        <div className={g.section}>
          <p className="notice" style={{ margin: 0 }}>
            {check.result === 'confirmed_match'
              ? 'This is a confirmed match. Don’t take orders, make payments or deliver until it is decided. Most sanctions rules also require a report to the authority.'
              : 'This name looks like a list entry. Compare date of birth, nationality and address before deciding.'}
          </p>
          {canManage ? (
            <div className={g.fields}>
              <label>Decision note<textarea maxLength={4000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="What you compared and why you decided" /></label>
              <div className={g.actions}>
                {check.result === 'potential_match' && <button className="small" disabled={busy} onClick={() => decide('false_positive')}>Not the same party</button>}
                <button className="small" disabled={busy} onClick={() => decide('escalated')}>Escalate</button>
                <button className="small danger" disabled={busy} onClick={() => decide('rejected')}>Do not deal</button>
              </div>
            </div>
          ) : <span className="muted small">An owner or admin records the decision.</span>}
        </div>
      )}
      <div className={g.section}>
        <dl className={g.kv}>
          <div><dt>Type</dt><dd>{SUBJECT[check.subject_type]}{check.customer_id || check.vendor_id ? ' (linked record)' : ''}</dd></div>
          <div><dt>Country</dt><dd>{check.country || '-'}</dd></div>
          <div><dt>Lists checked</dt><dd>{check.lists.map((l) => l === 'local' && check.local_list ? check.local_list : LISTS[l]).join(', ')}</dd></div>
          <div><dt>Screened</dt><dd>{day(check.screened_on)}{check.screened_by ? ` by ${check.screened_by}` : ''}</dd></div>
          <div><dt>Result</dt><dd>{RESULT[check.result].label}</dd></div>
          <div><dt>Decision</dt><dd>{DECISION[check.decision].label}</dd></div>
          <div><dt>Reviewed</dt><dd>{check.reviewed_on ? `${day(check.reviewed_on)}${check.reviewed_by ? ` by ${check.reviewed_by}` : ''}` : '-'}</dd></div>
          <div><dt>Screen again</dt><dd className={isDue(check) ? g.bad : ''}>{check.decision === 'rejected' ? 'Not needed' : `${day(check.rescreen_on)} (${dueText(check.rescreen_on).toLowerCase()})`}</dd></div>
        </dl>
      </div>
      {(check.match_details || check.decision_note) && (
        <div className={g.section}>
          {check.match_details && <><h4>Match found</h4><pre className={g.doc}>{check.match_details}</pre></>}
          {check.decision_note && <><h4>Decision note</h4><pre className={g.doc}>{check.decision_note}</pre></>}
        </div>
      )}
      <div className={g.section}>
        <h4>Know your customer<span className="muted small">{KYC[check.kyc_level]}</span></h4>
        <dl className={g.kv}>
          <div><dt>Politically exposed person</dt><dd>{check.pep ? 'Yes' : 'No'}</dd></div>
          <div><dt>Documents checked</dt><dd>{check.documents.length ? check.documents.map((d) => DOCS[d]).join(', ') : 'None recorded'}</dd></div>
        </dl>
        {check.documents_note && <span className="muted small">{check.documents_note}</span>}
      </div>
      {history.length > 0 && (
        <div className={g.section}>
          <h4>Other checks of this party<span className="muted small">{history.length}</span></h4>
          <ul className={g.list}>
            {history.map((h) => (
              <li key={h.id}>
                <div className={g.grow}><button type="button" className="link" onClick={() => onOpen(h.id)}>{day(h.screened_on)}</button><span className="muted small">{h.lists.map((l) => SHORT[l]).join(', ')}</span></div>
                <Pill tone={RESULT[h.result].tone}>{RESULT[h.result].label}</Pill>
              </li>
            ))}
          </ul>
        </div>
      )}
    </div>
  );
}

function CheckForm({ check, from, data, onClose, onSaved, onDeleted }: {
  check: Check | null; from?: Check; data: Data; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void;
}) {
  const base = check || from;
  const me = data.people.find((p) => p.is_me)?.id || '';
  const [form, setForm] = useState({
    subject_type: base?.subject_type || 'customer', customer_id: base?.customer_id || '', vendor_id: base?.vendor_id || '',
    subject_name: base?.subject_name || '', country: base?.country || '',
    lists: base?.lists || ['un', 'ofac_sdn', 'eu', 'uk_hmt'], local_list: base?.local_list || '',
    screened_on: check?.screened_on || todayIso(), result: (check?.result || 'clear') as Result, match_details: check?.match_details || '',
    decision: (check?.decision || 'approved') as Decision, decision_note: check?.decision_note || '', reviewed_by: check?.reviewed_by_id || me,
    kyc_level: base?.kyc_level || 'standard', pep: base?.pep || false, documents: base?.documents || [], documents_note: check?.documents_note || '',
    rescreen_on: check?.rescreen_on || ''
  });
  const [hits, setHits] = useState<Hit[] | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = <K extends keyof typeof form>(k: K, v: (typeof form)[K]) => setForm((now) => ({ ...now, [k]: v }));
  const toggle = (k: 'lists' | 'documents', v: string) => setForm((now) => ({ ...now, [k]: now[k].includes(v) ? now[k].filter((x) => x !== v) : [...now[k], v] }));

  const linked = form.subject_type === 'customer' ? data.customers.find((c) => c.id === form.customer_id)
    : form.subject_type === 'supplier' ? data.suppliers.find((s) => s.id === form.vendor_id) : undefined;
  const name = (linked?.name || form.subject_name).trim();

  // Compare the name with lists loaded on the bank compliance page, if any
  useEffect(() => {
    if (data.watchlists.length === 0 || name.length < 2) { setHits(null); return; }
    const t = setTimeout(() => {
      rpc<Hit[]>('grc', 'screening_watchlist', { p_name: name }).then(setHits).catch(() => setHits(null));
    }, 400);
    return () => clearTimeout(t);
  }, [name, data.watchlists.length]);

  // Keep the decision valid for the result. A match waits for an owner or admin unless they record it now.
  const choices = ALLOWED[form.result].filter((d) => data.can_manage || form.result === 'clear' || d === 'pending' || d === check?.decision);
  useEffect(() => {
    if (!choices.includes(form.decision)) set('decision', form.result === 'clear' ? 'approved' : 'pending');
    if (form.result === 'confirmed_match' || form.pep) set('kyc_level', 'enhanced');
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [form.result, form.pep]);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('grc', 'save_screening', {
          p_id: check?.id || null,
          p_data: { ...form, customer_id: form.subject_type === 'customer' ? form.customer_id : '', vendor_id: form.subject_type === 'supplier' ? form.vendor_id : '', subject_name: linked ? '' : form.subject_name }
        });
        toast.success(check ? 'Saved' : 'Check recorded', { detail: check ? undefined : form.result === 'clear' ? `Screen again by ${day(form.rescreen_on || plusYear(form.screened_on))}.` : 'An owner or admin needs to decide on the match.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!check || !confirmDelete(`the ${day(check.screened_on)} check of ${check.subject_name}`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_screening', { p_id: check.id }); toast.success('Check deleted'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={check ? 'Edit check' : from ? `Screen ${from.subject_name} again` : 'Screen someone'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Who<select value={form.subject_type} onChange={(e) => set('subject_type', e.target.value as Check['subject_type'])} disabled={!!from}>
            <option value="customer">Customer</option><option value="supplier">Supplier</option><option value="person">Person</option></select></label>
          {form.subject_type === 'customer' && (
            <label>Customer<select value={form.customer_id} onChange={(e) => set('customer_id', e.target.value)} disabled={!!from && !!from.customer_id}>
              <option value="">Not in your customers yet</option>{data.customers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
          )}
          {form.subject_type === 'supplier' && (
            <label>Supplier<select value={form.vendor_id} onChange={(e) => set('vendor_id', e.target.value)} disabled={!!from && !!from.vendor_id}>
              <option value="">Not in your suppliers yet</option>{data.suppliers.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
          )}
          {!linked && <label>Name screened<input required maxLength={200} value={form.subject_name} onChange={(e) => set('subject_name', e.target.value)} placeholder="Full legal name" /></label>}
          <label>Country<input maxLength={80} value={form.country} onChange={(e) => set('country', e.target.value)} placeholder="Nationality or where registered" /></label>
        </div>

        {hits && hits.length > 0 && (
          <div className="notice" role="status">
            <strong>Similar names in your loaded lists</strong>
            <ul style={{ margin: '4px 0 0', paddingLeft: 18 }}>{hits.slice(0, 5).map((h, i) => <li key={i}>{h.name} on {h.list_name}{h.country ? `, ${h.country}` : ''} ({h.score}% match)</li>)}</ul>
          </div>
        )}

        <fieldset style={{ border: 0, padding: 0, margin: 0 }}>
          <legend className="small" style={{ marginBottom: 6 }}>Lists checked</legend>
          <div className={g.checks}>
            {Object.entries(LISTS).map(([k, v]) => (
              <label key={k}><input type="checkbox" checked={form.lists.includes(k)} onChange={() => toggle('lists', k)} /> {v}</label>
            ))}
          </div>
        </fieldset>
        {form.lists.includes('local') && <label>Local list name<input required maxLength={200} value={form.local_list} onChange={(e) => set('local_list', e.target.value)} placeholder="For example: UAE local terrorist list" /></label>}

        <div className="form-grid">
          <label>Screened on<input type="date" required max={todayIso()} value={form.screened_on} onChange={(e) => set('screened_on', e.target.value)} /></label>
          <label>Result<select value={form.result} onChange={(e) => set('result', e.target.value as Result)}>
            <option value="clear">Clear, no match</option><option value="potential_match">Potential match</option><option value="confirmed_match">Confirmed match</option></select></label>
        </div>
        {form.result !== 'clear' && <label>Which list entry it matched<textarea required maxLength={4000} value={form.match_details} onChange={(e) => set('match_details', e.target.value)} placeholder="List, entry name and reference, and what matched" /></label>}

        <div className="form-grid">
          <label>Decision<select value={form.decision} onChange={(e) => set('decision', e.target.value as Decision)}>
            {choices.map((d) => <option key={d} value={d}>{DECISION[d].label}</option>)}</select></label>
          {form.decision !== 'pending' && <PersonSelect people={data.people} label="Reviewed by" allowNone={false} value={form.reviewed_by} onChange={(v) => set('reviewed_by', v)} />}
        </div>
        {form.result !== 'clear' && !data.can_manage && <span className="muted small" style={{ marginTop: -4 }}>An owner or admin decides on a match.</span>}
        {form.decision !== 'pending' && form.result !== 'clear' && <label>Decision note<textarea maxLength={4000} value={form.decision_note} onChange={(e) => set('decision_note', e.target.value)} /></label>}

        <div className="form-grid">
          <label>KYC level<select value={form.kyc_level} onChange={(e) => set('kyc_level', e.target.value as Check['kyc_level'])}>
            <option value="simplified" disabled={form.pep || form.result === 'confirmed_match'}>Simplified, low risk</option>
            <option value="standard" disabled={form.pep || form.result === 'confirmed_match'}>Standard</option>
            <option value="enhanced">Enhanced, high risk</option></select></label>
          <label>Screen again by<input type="date" min={form.screened_on} value={form.rescreen_on} onChange={(e) => set('rescreen_on', e.target.value)} />
            {!form.rescreen_on && <span className="muted small">{day(plusYear(form.screened_on))}, 12 months after the check</span>}</label>
        </div>
        <label className={g.check}><input type="checkbox" checked={form.pep} onChange={(e) => set('pep', e.target.checked)} /> Politically exposed person, or close to one</label>
        <fieldset style={{ border: 0, padding: 0, margin: 0 }}>
          <legend className="small" style={{ marginBottom: 6 }}>Documents checked</legend>
          <div className={g.checks}>
            {Object.entries(DOCS).map(([k, v]) => (
              <label key={k}><input type="checkbox" checked={form.documents.includes(k)} onChange={() => toggle('documents', k)} /> {v}</label>
            ))}
          </div>
        </fieldset>
        <label>Documents note<input maxLength={2000} value={form.documents_note} onChange={(e) => set('documents_note', e.target.value)} placeholder="Passport ending 4821, expires 2029" /></label>

        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {check && data.can_manage && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || form.lists.length === 0}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

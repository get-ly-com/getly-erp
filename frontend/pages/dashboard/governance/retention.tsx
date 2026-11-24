import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { GovPage, Loading, Person, PersonSelect, Pill, Stat, Tabs, confirmDelete, day, daysFrom, dueText, hasText, num, openRow, todayIso, useRpc, ListFilter } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Retention() {
  return <AppShell><RetentionApp /></AppShell>;
}

type Rule = {
  id: string; record_type: string; category: string; system_name: string; owner_id: string | null; owner: string | null;
  period_value: number; period_unit: 'months' | 'years'; trigger_event: string; legal_basis: string; end_action: string;
  personal_data: boolean; legal_hold: boolean; legal_hold_reason: string; jurisdiction: string | null; starter_key: string | null;
  last_reviewed_on: string | null; review_on: string | null; notes: string; updated_at: string;
  disposals: number | null; last_disposed_on: string | null;
};
type Disposal = {
  id: string; schedule_id: string | null; record_type: string; description: string; item_count: number | null; method: string;
  disposed_on: string; disposed_by_id: string | null; disposed_by: string | null; approved_by_id: string | null; approved_by: string | null;
  certificate_ref: string; notes: string; updated_at: string;
};
type Data = {
  schedule: Rule[]; disposals: Disposal[]; people: Person[]; can_manage: boolean;
  stats: { record_types: number; review_due: number; legal_hold: number; disposals_12m: number | null };
};

const CATEGORY: Record<string, string> = {
  people: 'People', finance: 'Finance', customers: 'Customers', legal: 'Legal and contracts', health_safety: 'Health and safety',
  security: 'Security', marketing: 'Marketing', it: 'IT and email', other: 'Other'
};
const TRIGGER: Record<string, string> = {
  created: 'When it is created', year_end: 'End of the financial or tax year', contract_end: 'When the contract ends',
  employee_leaves: 'When the employee leaves', last_contact: 'Last contact', case_closed: 'When the case or matter closes'
};
const TRIGGER_SHORT: Record<string, string> = {
  created: 'from creation', year_end: 'after year end', contract_end: 'after contract end', employee_leaves: 'after leaving',
  last_contact: 'after last contact', case_closed: 'after closure'
};
const ACTION: Record<string, { label: string; tone: 'good' | 'warn' | 'bad' | 'info' | 'muted' }> = {
  delete: { label: 'Delete', tone: 'bad' }, anonymise: { label: 'Anonymise', tone: 'info' },
  archive: { label: 'Archive', tone: 'muted' }, review: { label: 'Review', tone: 'warn' }
};
const METHOD: Record<string, string> = {
  secure_delete: 'Secure deletion', shredding: 'Shredding', anonymised: 'Anonymised', archived: 'Moved to archive',
  returned: 'Returned to owner', other: 'Other'
};
const JURISDICTION: Record<string, string> = { uk: 'United Kingdom', eu: 'EU general', us: 'US general', uae: 'United Arab Emirates', pk: 'Pakistan' };
const ADVICE = 'Starter values are a starting point to check with your adviser. They are not legal advice.';

type Tab = 'schedule' | 'log';
type View = 'all' | 'review' | 'hold' | 'personal';
const TITLE = 'Records retention';
const LINE = 'How long you keep each kind of record, from when, why, and what happens at the end. Log every disposal so you can show it was done.';

const period = (r: Rule) => `${r.period_value} ${r.period_value === 1 ? r.period_unit.slice(0, -1) : r.period_unit}`;
const reviewDue = (r: Rule) => !r.review_on || r.review_on <= todayIso();

function RetentionApp() {
  const router = useRouter();
  const { data, error, reload } = useRpc<Data>('retention');
  const [tab, setTab] = useState<Tab>('schedule');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<Rule | 'new' | null>(null);
  const [disposing, setDisposing] = useState<Disposal | { schedule_id: string } | 'new' | null>(null);
  const [starter, setStarter] = useState(false);
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('all');
  const [logQ, setLogQ] = useState('');

  useEffect(() => {
    if (typeof router.query.id === 'string') setOpenId(router.query.id);
  }, [router.query.id]);

  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const can = data.can_manage;
  const matching = data.schedule.filter((r) => hasText(q, r.record_type, r.system_name, r.owner, CATEGORY[r.category], r.legal_basis));
  const inView = (r: Rule, v: View) => v === 'all' || (v === 'review' ? reviewDue(r) : v === 'hold' ? r.legal_hold : r.personal_data);
  const shown = matching.filter((r) => inView(r, view));
  const viewCount = (v: View) => matching.filter((r) => inView(r, v)).length;
  const logShown = data.disposals.filter((d) => hasText(logQ, d.record_type, d.description, d.certificate_ref, d.disposed_by, d.approved_by, METHOD[d.method]));
  const current = data.schedule.find((r) => r.id === openId) || null;
  const s = data.stats;

  return (
    <GovPage title={TITLE} line={LINE} actions={can ? <>
      <button onClick={() => setStarter(true)}>Load starter schedule</button>
      {tab === 'log'
        ? <button className="primary" onClick={() => setDisposing('new')}>Log a disposal</button>
        : <button className="primary" onClick={() => setEditing('new')}>Add a record type</button>}
    </> : undefined}>
      <div className="stats">
        <Stat label="Record types covered" value={s.record_types} note={`${data.schedule.length} rows in the schedule`} />
        <Stat label="Due for review" value={s.review_due} tone={s.review_due ? 'warn' : 'good'} note="Each row is reviewed every 12 months" />
        <Stat label="On legal hold" value={s.legal_hold} tone={s.legal_hold ? 'warn' : undefined} note={s.legal_hold ? 'Don’t dispose of these' : 'No holds in place'} />
        <Stat label="Disposals in 12 months" value={s.disposals_12m ?? '-'} note={can ? 'Runs logged in the disposal log' : 'Managers keep the disposal log'} />
      </div>

      {can && <Tabs<Tab> value={tab} onChange={setTab} options={[{ id: 'schedule', label: `Schedule (${data.schedule.length})` }, { id: 'log', label: `Disposal log (${data.disposals.length})` }]} />}

      {tab === 'schedule' || !can ? (
        <div className="card table-wrap">
          {data.schedule.length === 0 ? (
            <EmptyState icon="docs" title="No retention schedule yet" line="Load a starter schedule for your country and adjust it, or add record types one by one."
              action={can ? { label: 'Load starter schedule', onClick: () => setStarter(true) } : undefined} />
          ) : (
            <>
            <ListFilter<View> q={q} onQ={setQ} placeholder="Search record types, systems or owners" value={view} onChange={setView} shown={shown.length} noun="record types"
              options={[{ value: 'all', label: `All (${viewCount('all')})` }, { value: 'review', label: `Review due (${viewCount('review')})` }, { value: 'hold', label: `Legal hold (${viewCount('hold')})` }, { value: 'personal', label: `Personal data (${viewCount('personal')})` }]} />
            {shown.length === 0 ? <EmptyState compact icon="docs" title="No record types match" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); } }} /> : (
            <table>
              <thead><tr><th>Record type</th><th>Where it lives</th><th>Keep for</th><th>At the end</th><th>Owner</th><th>Review</th></tr></thead>
              <tbody>
                {shown.map((r) => (
                  <tr key={r.id} {...openRow(() => setOpenId(r.id))}>
                    <td className="wrap"><strong>{r.record_type}</strong>
                      <div className="muted small">{CATEGORY[r.category]}{r.personal_data ? ' · personal data' : ''}</div>
                      {r.legal_hold && <div><Pill tone="warn">Legal hold</Pill></div>}
                    </td>
                    <td>{r.system_name || <span className="muted">Not set</span>}</td>
                    <td>{period(r)}<div className="muted small">{TRIGGER_SHORT[r.trigger_event]}</div></td>
                    <td><Pill tone={ACTION[r.end_action].tone}>{ACTION[r.end_action].label}</Pill></td>
                    <td>{r.owner || <span className="muted">No owner</span>}</td>
                    <td>{r.review_on ? <><span className={reviewDue(r) ? g.bad : ''}>{day(r.review_on)}</span>{reviewDue(r) && <div className="muted small">{dueText(r.review_on)}</div>}</> : <span className={g.bad}>Not set</span>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
            )}
            </>
          )}
        </div>
      ) : (
        <div className="card table-wrap">
          {data.disposals.length === 0 ? (
            <EmptyState icon="docs" title="No disposals logged yet" line="Each time records reach the end of their period and are deleted, shredded or anonymised, log it here with who approved it."
              action={{ label: 'Log a disposal', onClick: () => setDisposing('new') }} />
          ) : (
            <>
            <ListFilter<View> q={logQ} onQ={setLogQ} placeholder="Search disposals" shown={logShown.length} noun="disposals" />
            {logShown.length === 0 ? <EmptyState compact icon="docs" title="No disposals match" line="Try another search." action={{ label: 'Clear search', onClick: () => setLogQ('') }} /> : (
            <table>
              <thead><tr><th>Date</th><th>Record type</th><th>What</th><th>Method</th><th>Done by</th><th>Approved by</th><th>Reference</th></tr></thead>
              <tbody>
                {logShown.map((d) => (
                  <tr key={d.id} {...openRow(() => setDisposing(d))}>
                    <td>{day(d.disposed_on)}</td>
                    <td className="wrap"><strong>{d.record_type}</strong></td>
                    <td className="wrap">{d.description}{d.item_count !== null && <div className="muted small">{num(d.item_count)} items</div>}</td>
                    <td>{METHOD[d.method]}</td>
                    <td>{d.disposed_by || <span className="muted">-</span>}</td>
                    <td>{d.approved_by || <span className="muted">Not recorded</span>}</td>
                    <td>{d.certificate_ref || <span className="muted">-</span>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
            )}
            </>
          )}
        </div>
      )}

      <Drawer open={!!current} title={current?.record_type || ''} subtitle={current ? `${CATEGORY[current.category]} · keep ${period(current)} ${TRIGGER_SHORT[current.trigger_event]}` : ''} width={620}
        onClose={() => { setOpenId(null); if (router.query.id) router.replace('/dashboard/governance/retention', undefined, { shallow: true }); }}
        footer={current && can ? <button onClick={() => setEditing(current)}>Edit</button> : undefined}>
        {current && <RuleDetail rule={current} can={can} onChanged={reload} onDispose={() => setDisposing({ schedule_id: current.id })} />}
      </Drawer>

      {editing && <RuleForm rule={editing === 'new' ? null : editing} people={data.people} onClose={() => setEditing(null)}
        onSaved={(id) => { setEditing(null); reload(); setOpenId(id); }} onDeleted={() => { setEditing(null); setOpenId(null); reload(); }} />}
      {disposing && <DisposalForm initial={disposing} schedule={data.schedule} people={data.people} onClose={() => setDisposing(null)}
        onSaved={() => { setDisposing(null); setOpenId(null); setTab('log'); reload(); }} />}
      {starter && <StarterForm onClose={() => setStarter(false)} onDone={() => { setStarter(false); setTab('schedule'); reload(); }} />}
    </GovPage>
  );
}

function RuleDetail({ rule, can, onChanged, onDispose }: { rule: Rule; can: boolean; onChanged: () => void; onDispose: () => void }) {
  const { busy, run } = useSubmit();
  const review = () => run(async () => {
    try {
      const next = await rpc<string>('grc', 'review_retention_rule', { p_id: rule.id });
      toast.success('Marked as reviewed', { detail: `Next review ${day(next)}` });
      onChanged();
    } catch (err: any) { toast.error('Couldn’t mark it reviewed', { detail: err.message }); }
  });
  const d = daysFrom(rule.review_on);

  return (
    <div>
      {rule.legal_hold && (
        <div className={g.section}>
          <p className="notice" style={{ margin: 0 }}><strong>On legal hold.</strong> Don’t dispose of these records until the hold is lifted. {rule.legal_hold_reason}</p>
        </div>
      )}
      <div className={g.section}>
        <h4>Rule</h4>
        <dl className={g.kv}>
          <div><dt>Keep for</dt><dd>{period(rule)}</dd></div>
          <div><dt>Starts</dt><dd>{TRIGGER[rule.trigger_event]}</dd></div>
          <div><dt>At the end</dt><dd><Pill tone={ACTION[rule.end_action].tone}>{ACTION[rule.end_action].label}</Pill></dd></div>
          <div><dt>Where it lives</dt><dd>{rule.system_name || 'Not set'}</dd></div>
          <div><dt>Owner</dt><dd>{rule.owner || 'No owner'}</dd></div>
          <div><dt>Personal data</dt><dd>{rule.personal_data ? 'Yes' : 'No'}</dd></div>
          {rule.jurisdiction && <div><dt>Starter</dt><dd>{JURISDICTION[rule.jurisdiction]}</dd></div>}
        </dl>
      </div>
      <div className={g.section}>
        <h4>Legal basis or reason</h4>
        <span style={{ whiteSpace: 'pre-wrap' }}>{rule.legal_basis || <span className="muted">Not written yet</span>}</span>
        {rule.starter_key && <span className="muted small">{ADVICE}</span>}
      </div>
      {rule.notes && (
        <div className={g.section}>
          <h4>Notes</h4>
          <span className="small" style={{ whiteSpace: 'pre-wrap' }}>{rule.notes}</span>
        </div>
      )}
      <div className={g.section}>
        <h4>Review{reviewDue(rule) ? <Pill tone="warn">{d !== null && d < 0 ? dueText(rule.review_on) : 'Due'}</Pill> : <Pill tone="good">Up to date</Pill>}</h4>
        <span>Last reviewed {rule.last_reviewed_on ? day(rule.last_reviewed_on) : 'never'}. Next review {rule.review_on ? day(rule.review_on) : 'not set'}.</span>
        {can && <div><button className="small" disabled={busy} onClick={review}>Mark reviewed today</button></div>}
      </div>
      {can && (
        <div className={g.section}>
          <h4>Disposals<span className="muted small">{rule.disposals ?? 0} logged{rule.last_disposed_on ? `, last ${day(rule.last_disposed_on)}` : ''}</span></h4>
          {rule.legal_hold
            ? <span className="muted small">Lift the legal hold before you log a disposal.</span>
            : <div><button className="small" onClick={onDispose}>Log a disposal</button></div>}
        </div>
      )}
    </div>
  );
}

function RuleForm({ rule, people, onClose, onSaved, onDeleted }: { rule: Rule | null; people: Person[]; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void }) {
  const [form, setForm] = useState({
    record_type: rule?.record_type || '', category: rule?.category || 'people', system_name: rule?.system_name || '',
    owner_id: rule?.owner_id || people.find((p) => p.is_me)?.id || '', period_value: rule ? String(rule.period_value) : '',
    period_unit: rule?.period_unit || 'years', trigger_event: rule?.trigger_event || 'created', legal_basis: rule?.legal_basis || '',
    end_action: rule?.end_action || 'delete', personal_data: rule?.personal_data ?? true, legal_hold: rule?.legal_hold ?? false,
    legal_hold_reason: rule?.legal_hold_reason || '', last_reviewed_on: rule?.last_reviewed_on || '', review_on: rule?.review_on || '',
    notes: rule?.notes || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: any) => setForm((now) => ({ ...now, [k]: v }));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('grc', 'save_retention_rule', { p_id: rule?.id || null, p_data: form });
        toast.success(rule ? 'Saved' : 'Record type added', { detail: form.review_on ? undefined : 'Review set for 12 months from now.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!rule || !confirmDelete(`${rule.record_type} from the schedule. Its disposals stay in the log`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_retention', { p_kind: 'rule', p_id: rule.id }); toast.success('Removed from the schedule'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={rule ? 'Edit record type' : 'Add a record type'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Record type<input required maxLength={200} value={form.record_type} onChange={(e) => set('record_type', e.target.value)} placeholder="For example payroll records or CCTV footage" /></label>
        <div className="form-grid">
          <label>Area<select value={form.category} onChange={(e) => set('category', e.target.value)}>{Object.entries(CATEGORY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Where it lives<input maxLength={200} value={form.system_name} onChange={(e) => set('system_name', e.target.value)} placeholder="System, module or filing cabinet" /></label>
          <PersonSelect people={people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
          <label>Keep for<input required type="number" min={0} max={form.period_unit === 'years' ? 100 : 1200} step={1} inputMode="numeric" value={form.period_value} onChange={(e) => set('period_value', e.target.value)} /></label>
          <label>Unit<select value={form.period_unit} onChange={(e) => set('period_unit', e.target.value)}><option value="months">Months</option><option value="years">Years</option></select></label>
          <label>Period starts<select value={form.trigger_event} onChange={(e) => set('trigger_event', e.target.value)}>{Object.entries(TRIGGER).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>At the end<select value={form.end_action} onChange={(e) => set('end_action', e.target.value)}>{Object.entries(ACTION).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}</select></label>
          <label>Last reviewed<input type="date" max={todayIso()} value={form.last_reviewed_on} onChange={(e) => set('last_reviewed_on', e.target.value)} /></label>
          <label>Next review<input type="date" value={form.review_on} onChange={(e) => set('review_on', e.target.value)} /></label>
        </div>
        <label>Legal basis or reason<textarea maxLength={2000} value={form.legal_basis} onChange={(e) => set('legal_basis', e.target.value)} placeholder="For example HMRC rules, or needed to defend claims" /></label>
        <label className={g.check}><input type="checkbox" checked={form.personal_data} onChange={(e) => set('personal_data', e.target.checked)} /> Includes personal data</label>
        <label className={g.check}><input type="checkbox" checked={form.legal_hold} onChange={(e) => set('legal_hold', e.target.checked)} /> On legal hold (keep everything, don’t dispose)</label>
        {form.legal_hold && <label>Why it is on hold<input required maxLength={1000} value={form.legal_hold_reason} onChange={(e) => set('legal_hold_reason', e.target.value)} placeholder="For example a claim or an investigation" /></label>}
        <label>Notes<textarea maxLength={4000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        {!form.review_on && <p className="muted small" style={{ margin: 0 }}>Leave next review empty and we set it 12 months from the last review.</p>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {rule && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function DisposalForm({ initial, schedule, people, onClose, onSaved }: {
  initial: Disposal | { schedule_id: string } | 'new'; schedule: Rule[]; people: Person[]; onClose: () => void; onSaved: () => void;
}) {
  const existing = initial !== 'new' && 'id' in initial ? initial : null;
  const startRule = initial !== 'new' ? initial.schedule_id || '' : '';
  const [form, setForm] = useState({
    schedule_id: startRule, record_type: existing?.record_type || '', description: existing?.description || '',
    item_count: existing?.item_count !== null && existing?.item_count !== undefined ? String(existing.item_count) : '',
    method: existing?.method || 'secure_delete', disposed_on: existing?.disposed_on || todayIso(),
    disposed_by: existing?.disposed_by_id || people.find((p) => p.is_me)?.id || '', approved_by: existing?.approved_by_id || '',
    certificate_ref: existing?.certificate_ref || '', notes: existing?.notes || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const rule = schedule.find((r) => r.id === form.schedule_id);
  const choices = schedule.filter((r) => !r.legal_hold || r.id === form.schedule_id);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc<string>('grc', 'save_retention_disposal', { p_id: existing?.id || null, p_data: { ...form, record_type: rule ? '' : form.record_type } });
        toast.success(existing ? 'Saved' : 'Disposal logged');
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!existing || !confirmDelete('this disposal entry')) return;
    run(async () => {
      try { await rpc('grc', 'delete_retention', { p_kind: 'disposal', p_id: existing.id }); toast.success('Disposal entry deleted'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={existing ? 'Disposal entry' : 'Log a disposal'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Record type<select value={form.schedule_id} onChange={(e) => set('schedule_id', e.target.value)}>
            <option value="">Not in the schedule</option>
            {choices.map((r) => <option key={r.id} value={r.id}>{r.record_type}</option>)}
          </select></label>
          {!rule && <label>Record type name<input required maxLength={200} value={form.record_type} onChange={(e) => set('record_type', e.target.value)} /></label>}
          <label>Date<input type="date" required max={todayIso()} value={form.disposed_on} onChange={(e) => set('disposed_on', e.target.value)} /></label>
          <label>How many items<input type="number" min={0} step={1} inputMode="numeric" value={form.item_count} onChange={(e) => set('item_count', e.target.value)} placeholder="Files, boxes or records" /></label>
          <label>Method<select value={form.method} onChange={(e) => set('method', e.target.value)}>{Object.entries(METHOD).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <PersonSelect people={people} value={form.disposed_by} onChange={(v) => set('disposed_by', v)} label="Done by" />
          <PersonSelect people={people} value={form.approved_by} onChange={(v) => set('approved_by', v)} label="Approved by" />
          <label>Certificate or reference<input maxLength={200} value={form.certificate_ref} onChange={(e) => set('certificate_ref', e.target.value)} placeholder="For example a shredding certificate number" /></label>
        </div>
        {rule && <span className="muted small">Rule: keep {period(rule)} {TRIGGER_SHORT[rule.trigger_event]}, then {ACTION[rule.end_action].label.toLowerCase()}.</span>}
        <label>What was disposed of<textarea required maxLength={4000} value={form.description} onChange={(e) => set('description', e.target.value)} placeholder="For example payroll files for the 2017 to 2018 tax year" /></label>
        <label>Notes<textarea maxLength={4000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {existing && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{existing ? 'Save' : 'Log disposal'}</button>
        </div>
      </form>
    </Modal>
  );
}

function StarterForm({ onClose, onDone }: { onClose: () => void; onDone: () => void }) {
  const [jurisdiction, setJurisdiction] = useState('uk');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const n = await rpc<number>('grc', 'load_retention_starter', { p_jurisdiction: jurisdiction });
        if (n > 0) toast.success(`${n} record types added`, { detail: 'They are marked due for review so you check each one.' });
        else toast.success('Nothing new to add', { detail: 'The starter record types are already in your schedule.' });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Load starter schedule" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Jurisdiction<select value={jurisdiction} onChange={(e) => setJurisdiction(e.target.value)}>{Object.entries(JURISDICTION).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
        <span className="muted small">Adds 10 common record types, such as payroll, employee files, candidates’ CVs, invoices, contracts, CCTV, the accident book, marketing consent and email, with conservative periods for the place you pick. You can edit every row afterwards. Record types you already loaded are skipped.</span>
        <p className="notice" style={{ margin: 0 }}>{ADVICE} Rules change and differ by sector, so confirm each period before you rely on it.</p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Load schedule</button></div>
      </form>
    </Modal>
  );
}

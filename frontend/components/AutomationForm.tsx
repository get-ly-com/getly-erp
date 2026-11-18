import { FormEvent, useEffect, useState } from 'react';
import { useTeam } from '@/components/CrmForms';
import Modal from '@/components/Modal';
import { api } from '@/lib/api';
import { rpc } from '@/lib/db';

export const EVENTS = [
  { id: 'lead_created', name: 'A new lead arrives', filter: 'source' },
  { id: 'lead_hot', name: 'A lead turns Hot', filter: 'source' },
  { id: 'lead_idle', name: 'A lead goes quiet', filter: 'source', days: 'Quiet for this many days' },
  { id: 'deal_created', name: 'A new deal is added', filter: 'value' },
  { id: 'deal_stage', name: 'A deal enters a stage', filter: 'value', stage: true },
  { id: 'deal_won', name: 'A deal is won', filter: 'value' },
  { id: 'deal_lost', name: 'A deal is lost', filter: 'value' },
  { id: 'deal_idle', name: 'A deal goes quiet', filter: 'value', days: 'Quiet for this many days' },
  { id: 'deal_closing', name: 'A deal is close to its expected date', filter: 'value', days: 'Days before the date' },
  { id: 'quote_expiring', name: 'A sent quote is about to expire', filter: 'value', days: 'Days before it expires' }
] as { id: string; name: string; filter: string; days?: string; stage?: boolean }[];

export const eventFor = (id: string) => EVENTS.find((event) => event.id === id);

const newAction = (type: string) => ({ type, subject: '', message: '', due_days: 1, to: type === 'assign' ? '' : 'owner' });

const STARTERS = [
  { name: 'New web form lead', event: 'lead_created', source: 'Web form', actions: [{ ...newAction('alert'), message: 'New web form lead: {name}' }, { ...newAction('task'), subject: 'Call {name}' }] },
  { name: 'Hot lead alert', event: 'lead_hot', actions: [{ ...newAction('alert'), message: '{name} is now a Hot lead' }] },
  { name: 'Quiet deal', event: 'deal_idle', days: 14, actions: [{ ...newAction('task'), subject: 'Check in on {name}', due_days: 0 }] },
  { name: 'Deal closing soon', event: 'deal_closing', days: 7, actions: [{ ...newAction('alert'), message: '{name} is due to close soon' }] },
  { name: 'Quote expiring', event: 'quote_expiring', days: 3, actions: [{ ...newAction('task'), subject: 'Follow up on quote {name}', due_days: 0 }] },
  { name: 'Deal won', event: 'deal_won', actions: [{ ...newAction('alert'), message: '{name} was won', to: 'managers' }] }
];

// What a condition can check, for each kind of record the rule runs on
type FieldType = 'text' | 'number' | 'date' | 'tags';
export const CONDITION_FIELDS: Record<string, { id: string; name: string; type: FieldType }[]> = {
  lead: [
    { id: 'name', name: 'Name', type: 'text' }, { id: 'email', name: 'Email', type: 'text' }, { id: 'phone', name: 'Phone', type: 'text' },
    { id: 'company_name', name: 'Company', type: 'text' }, { id: 'job_title', name: 'Job title', type: 'text' },
    { id: 'source', name: 'Source', type: 'text' }, { id: 'campaign', name: 'Campaign', type: 'text' },
    { id: 'status', name: 'Status', type: 'text' }, { id: 'score', name: 'Score', type: 'number' }, { id: 'tags', name: 'Tags', type: 'tags' }
  ],
  deal: [
    { id: 'title', name: 'Title', type: 'text' }, { id: 'value', name: 'Value', type: 'number' }, { id: 'stage', name: 'Stage', type: 'text' },
    { id: 'status', name: 'Status (open, won, lost)', type: 'text' }, { id: 'source', name: 'Source', type: 'text' },
    { id: 'forecast_category', name: 'Forecast category', type: 'text' }, { id: 'expected_close', name: 'Expected close', type: 'date' },
    { id: 'tags', name: 'Tags', type: 'tags' }
  ],
  quote: [
    { id: 'quote_number', name: 'Quote number', type: 'text' }, { id: 'status', name: 'Status', type: 'text' },
    { id: 'total', name: 'Total', type: 'number' }, { id: 'subtotal', name: 'Subtotal', type: 'number' }, { id: 'valid_until', name: 'Valid until', type: 'date' }
  ]
};
const TEXT_OPS = [['equals', 'is'], ['not_equals', 'is not'], ['contains', 'contains'], ['not_contains', 'does not contain'], ['starts_with', 'starts with'], ['ends_with', 'ends with']];
const NUMBER_OPS = [['equals', 'is'], ['not_equals', 'is not'], ['gt', 'is more than'], ['gte', 'is at least'], ['lt', 'is less than'], ['lte', 'is at most']];
const DATE_OPS = [['equals', 'is'], ['gt', 'is after'], ['lt', 'is before']];
const TAG_OPS = [['equals', 'has tag'], ['not_equals', 'does not have tag'], ['contains', 'has a tag containing']];
const EMPTY_OPS = [['is_empty', 'is empty'], ['not_empty', 'is not empty']];
const opsFor = (type: FieldType) => [...({ text: TEXT_OPS, number: NUMBER_OPS, date: DATE_OPS, tags: TAG_OPS }[type]), ...EMPTY_OPS];
export const kindOf = (event: string) => (event.startsWith('lead_') ? 'lead' : event === 'quote_expiring' ? 'quote' : 'deal');
const newCondition = (kind: string) => ({ field: CONDITION_FIELDS[kind][0].id, op: 'equals', value: '' });
const newGroup = (kind: string) => ({ match: 'all', rules: [newCondition(kind)] });

// Same checks as the server makes before a number reaches the database
const toNumber = (value: unknown, message: string) => {
  if (value === '' || value === null || value === undefined) return null;
  const parsed = Number(value);
  if (!Number.isFinite(parsed)) throw new Error(message);
  return parsed;
};

export const blankRule = { name: '', event: 'lead_created', stage_id: '', days: 7, source: '', min_value: '', actions: [newAction('task')] };

export function Starters({ onChoose }: { onChoose: (rule: any) => void }) {
  return (
    <div className="starters">
      {STARTERS.map((starter) => (
        <button key={starter.name} onClick={() => onChoose({ ...blankRule, ...starter })}>{starter.name}</button>
      ))}
    </div>
  );
}

export default function AutomationForm({ initial, onClose, onSaved }: { initial: any; onClose: () => void; onSaved: () => void }) {
  const members = useTeam();
  const workers = members.filter(({ role }) => role !== 'viewer');
  const [rule, setRule] = useState<any>({
    ...initial,
    stage_id: initial.stage_id || '',
    days: initial.days ?? 7,
    source: initial.source || '',
    min_value: initial.min_value ?? '',
    actions: initial.actions.map((action: any) => ({ ...newAction(action.type), ...action })),
    conditions: initial.conditions || null,
    else_actions: (initial.else_actions || []).map((action: any) => ({ ...newAction(action.type), ...action }))
  });
  const [pipelines, setPipelines] = useState<any[]>([]);
  const [error, setError] = useState('');
  const event = eventFor(rule.event);
  const set = (field: string, value: unknown) => setRule({ ...rule, [field]: value });

  useEffect(() => {
    api.get('/api/crm/pipelines').then(setPipelines).catch(() => setPipelines([]));
  }, []);

  const kind = kindOf(rule.event);
  const fields = CONDITION_FIELDS[kind];
  const conditions = rule.conditions;
  const setConditions = (next: any) => setRule((current: any) => ({ ...current, conditions: next }));
  const setGroup = (gi: number, next: any) => setConditions({ ...conditions, groups: conditions.groups.map((g: any, i: number) => (i === gi ? next : g)) });
  const setCondition = (gi: number, ri: number, patch: any) => {
    const group = conditions.groups[gi];
    setGroup(gi, { ...group, rules: group.rules.map((r: any, i: number) => (i === ri ? { ...r, ...patch } : r)) });
  };
  const removeCondition = (gi: number, ri: number) => {
    const group = conditions.groups[gi];
    const rules = group.rules.filter((_: any, i: number) => i !== ri);
    const groups = rules.length ? conditions.groups.map((g: any, i: number) => (i === gi ? { ...group, rules } : g)) : conditions.groups.filter((_: any, i: number) => i !== gi);
    setConditions(groups.length ? { ...conditions, groups } : null);
  };

  // Changing the trigger can change the kind of record, so conditions that no longer fit are cleared
  const changeEvent = (next: string) => setRule((current: any) => ({
    ...current, event: next,
    conditions: kindOf(next) === kindOf(current.event) ? current.conditions : null,
    else_actions: kindOf(next) === kindOf(current.event) ? current.else_actions : []
  }));

  const submit = async (submitted: FormEvent) => {
    submitted.preventDefault();
    try {
      const hasConditions = Boolean(conditions?.groups?.some((g: any) => g.rules.length));
      await rpc('crm', 'save_automation_flow', {
        p_rule: rule.id || null,
        p_name: rule.name,
        p_event: rule.event,
        p_stage: rule.stage_id || null,
        p_days: toNumber(rule.days, 'Enter a valid number'),
        p_source: rule.source || null,
        p_min_value: toNumber(rule.min_value, 'Enter a valid deal value'),
        p_actions: rule.actions,
        p_conditions: hasConditions ? conditions : null,
        p_else_actions: hasConditions ? rule.else_actions : []
      });
      onSaved();
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  };

  return (
    <Modal title={rule.id ? `Edit ${rule.name}` : 'New rule'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={80} value={rule.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>When
            <select value={rule.event} onChange={(e) => changeEvent(e.target.value)}>
              {EVENTS.map(({ id, name }) => <option key={id} value={id}>{name}</option>)}
            </select>
          </label>
          {event?.stage && (
            <label>Stage
              <select required value={rule.stage_id} onChange={(e) => set('stage_id', e.target.value)}>
                <option value="">Choose a stage</option>
                {pipelines.map((pipeline) => (
                  <optgroup key={pipeline.id} label={pipeline.name}>
                    {pipeline.stages.map((stage: any) => <option key={stage.id} value={stage.id}>{stage.name}</option>)}
                  </optgroup>
                ))}
              </select>
            </label>
          )}
          {event?.days && <label>{event.days}<input required type="number" min="1" max="365" value={rule.days} onChange={(e) => set('days', e.target.value)} /></label>}
          {event?.filter === 'source' && <label>Only from this source<input maxLength={100} placeholder="Any source" value={rule.source} onChange={(e) => set('source', e.target.value)} /></label>}
          {event?.filter === 'value' && <label>Only if the value is at least<input type="number" min="0" step="0.01" placeholder="Any value" value={rule.min_value} onChange={(e) => set('min_value', e.target.value)} /></label>}
        </div>
        {event?.days && <p className="muted">This is checked every hour. It also applies to records that already match, once each.</p>}

        <h2 style={{ marginTop: 16 }}>Only if</h2>
        {!conditions && (
          <>
            <p className="muted">No conditions: the rule runs every time. Add conditions to filter records, or to do something different when they don't match.</p>
            <div><button type="button" onClick={() => setConditions({ match: 'all', groups: [newGroup(kind)] })}>Add condition</button></div>
          </>
        )}
        {conditions && (
          <div className="stack">
            {conditions.groups.length > 1 && (
              <label className="check">Run when
                <select value={conditions.match} onChange={(e) => setConditions({ ...conditions, match: e.target.value })} style={{ marginLeft: 8 }}>
                  <option value="all">every group matches (AND)</option>
                  <option value="any">any group matches (OR)</option>
                </select>
              </label>
            )}
            {conditions.groups.map((group: any, gi: number) => (
              <div className="card stack" key={gi}>
                {group.rules.length > 1 && (
                  <label className="check">In this group, match
                    <select value={group.match} onChange={(e) => setGroup(gi, { ...group, match: e.target.value })} style={{ marginLeft: 8 }}>
                      <option value="all">all of these (AND)</option>
                      <option value="any">any of these (OR)</option>
                    </select>
                  </label>
                )}
                {group.rules.map((cond: any, ri: number) => {
                  const field = fields.find((f) => f.id === cond.field) || fields[0];
                  const noValue = cond.op === 'is_empty' || cond.op === 'not_empty';
                  return (
                    <div className="rule-action" key={ri}>
                      <label>Field
                        <select value={field.id} onChange={(e) => {
                          const next = fields.find((f) => f.id === e.target.value) || fields[0];
                          const ok = opsFor(next.type).some(([id]) => id === cond.op);
                          setCondition(gi, ri, { field: next.id, op: ok ? cond.op : 'equals' });
                        }}>
                          {fields.map((f) => <option key={f.id} value={f.id}>{f.name}</option>)}
                        </select>
                      </label>
                      <label>Check
                        <select value={cond.op} onChange={(e) => setCondition(gi, ri, { op: e.target.value })}>
                          {opsFor(field.type).map(([id, name]) => <option key={id} value={id}>{name}</option>)}
                        </select>
                      </label>
                      {!noValue && (
                        <label>Value
                          <input required maxLength={200} type={field.type === 'number' ? 'number' : field.type === 'date' ? 'date' : 'text'} step="any"
                            value={cond.value} onChange={(e) => setCondition(gi, ri, { value: e.target.value })} />
                        </label>
                      )}
                      <div className="row-actions">
                        <button type="button" aria-label="Remove condition" onClick={() => removeCondition(gi, ri)}>×</button>
                      </div>
                    </div>
                  );
                })}
                {group.rules.length < 10 && <div><button type="button" onClick={() => setGroup(gi, { ...group, rules: [...group.rules, newCondition(kind)] })}>Add condition to this group</button></div>}
              </div>
            ))}
            <div className="row-actions">
              {conditions.groups.length < 5 && <button type="button" onClick={() => setConditions({ ...conditions, groups: [...conditions.groups, newGroup(kind)] })}>Add group</button>}
              <button type="button" onClick={() => setRule((current: any) => ({ ...current, conditions: null, else_actions: [] }))}>Remove all conditions</button>
            </div>
            <p className="muted">Text is matched without caring about capitals. Dates look like 2026-12-31.</p>
          </div>
        )}

        <h2 style={{ marginTop: 16 }}>{conditions ? 'Then, when it matches' : 'Then'}</h2>
        <p className="muted">Write {'{name}'} to put in the name of the lead, deal or quote.</p>
        <ActionList actions={rule.actions} min={1} event={rule.event} members={members} workers={workers}
          onChange={(next) => setRule((current: any) => ({ ...current, actions: next }))} />

        {conditions && (
          <>
            <h2 style={{ marginTop: 16 }}>Otherwise</h2>
            <p className="muted">What to do when the conditions don't match. Leave empty to do nothing.</p>
            <ActionList actions={rule.else_actions} min={0} event={rule.event} members={members} workers={workers}
              onChange={(next) => setRule((current: any) => ({ ...current, else_actions: next }))} />
          </>
        )}

        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary">Save rule</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function ActionList({ actions, min, event, members, workers, onChange }: {
  actions: any[]; min: number; event: string; members: any[]; workers: any[]; onChange: (next: any[]) => void;
}) {
  const setAction = (index: number, field: string, value: unknown) =>
    onChange(actions.map((action: any, i: number) => {
      if (i !== index) return action;
      return field === 'type' ? newAction(value as string) : { ...action, [field]: value };
    }));
  return (
    <>
      {actions.map((action: any, index: number) => (
        <div className="rule-action" key={index}>
          <label>Do this
            <select value={action.type} onChange={(e) => setAction(index, 'type', e.target.value)}>
              <option value="task">Create a task</option>
              <option value="alert">Send an alert</option>
              {event !== 'quote_expiring' && <option value="assign">Assign it to</option>}
            </select>
          </label>
          {action.type === 'task' && <label>Task<input required maxLength={200} value={action.subject} onChange={(e) => setAction(index, 'subject', e.target.value)} /></label>}
          {action.type === 'task' && <label>Due in days<input required type="number" min="0" max="365" value={action.due_days} onChange={(e) => setAction(index, 'due_days', e.target.value)} /></label>}
          {action.type === 'alert' && <label>Message<input required maxLength={200} value={action.message} onChange={(e) => setAction(index, 'message', e.target.value)} /></label>}
          <label>{action.type === 'assign' ? 'Person' : 'For'}
            <select required value={action.to} onChange={(e) => setAction(index, 'to', e.target.value)}>
              {action.type === 'assign' && <option value="">Choose a person</option>}
              {action.type !== 'assign' && <option value="owner">Whoever owns it</option>}
              {action.type === 'alert' && <option value="managers">Owners and admins</option>}
              {(action.type === 'alert' ? members : workers).map((member: any) => <option key={member.user_id} value={member.user_id}>{member.email}</option>)}
            </select>
          </label>
          <div className="row-actions">
            <button type="button" aria-label="Remove action" disabled={actions.length <= min} onClick={() => onChange(actions.filter((_: any, i: number) => i !== index))}>×</button>
          </div>
        </div>
      ))}
      {actions.length < 5 && <div><button type="button" onClick={() => onChange([...actions, newAction('task')])}>Add action</button></div>}
    </>
  );
}

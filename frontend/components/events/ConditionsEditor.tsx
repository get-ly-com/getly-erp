import Icon from '@/components/Icon';
import { CONDITION_OPS, Condition, ConditionOp } from './types';

const MAX_CONDITIONS = 10;

// "Only send when …" rows. Field names are the record's own fields (total, status, email) or previous.status.
export default function ConditionsEditor({ match, conditions, fields, onChange }: {
  match: 'all' | 'any';
  conditions: Condition[];
  fields: string[];
  onChange: (match: 'all' | 'any', conditions: Condition[]) => void;
}) {
  const setRow = (index: number, patch: Partial<Condition>) =>
    onChange(match, conditions.map((row, i) => (i === index ? { ...row, ...patch } : row)));
  const removeRow = (index: number) => onChange(match, conditions.filter((_, i) => i !== index));
  const addRow = () => onChange(match, [...conditions, { field: fields[0] || '', op: 'equals', value: '' }]);

  return (
    <div className="stack" style={{ gap: 8 }}>
      {conditions.length > 1 && (
        <label>Send when
          <select value={match} onChange={(e) => onChange(e.target.value as 'all' | 'any', conditions)}>
            <option value="all">all of these are true</option>
            <option value="any">any of these is true</option>
          </select>
        </label>
      )}
      <datalist id="event-fields">{fields.map((f) => <option key={f} value={f} />)}</datalist>
      {conditions.map((row, index) => {
        const op = CONDITION_OPS.find((o) => o.op === row.op);
        return (
          <div key={index} className="form-grid" style={{ gridTemplateColumns: '1fr 1fr 1fr auto', alignItems: 'end' }}>
            <label>Field
              <input list="event-fields" value={row.field} aria-label={`Field ${index + 1}`}
                onChange={(e) => setRow(index, { field: e.target.value.trim().toLowerCase() })} placeholder="total" />
            </label>
            <label>Rule
              <select value={row.op} aria-label={`Rule ${index + 1}`} onChange={(e) => setRow(index, { op: e.target.value as ConditionOp })}>
                {CONDITION_OPS.map((o) => <option key={o.op} value={o.op}>{o.label}</option>)}
              </select>
            </label>
            <label>Value
              <input value={row.value} disabled={!op?.needsValue} aria-label={`Value ${index + 1}`}
                inputMode={row.op === 'greater_than' || row.op === 'less_than' ? 'decimal' : undefined}
                onChange={(e) => setRow(index, { value: e.target.value })} />
            </label>
            <button type="button" aria-label={`Remove condition ${index + 1}`} onClick={() => removeRow(index)}><Icon name="x" size={14} /></button>
          </div>
        );
      })}
      {conditions.length < MAX_CONDITIONS && (
        <button type="button" onClick={addRow} style={{ alignSelf: 'flex-start' }}><Icon name="plus" size={14} />Add a condition</button>
      )}
      {conditions.length === 0 && <p className="muted small">No conditions: every matching event is sent.</p>}
    </div>
  );
}

import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// Custom fields an owner set up in Setup > Custom fields, on a record's create / edit form.
//   const custom = useRecordFields('customer', form.id);
//   <RecordFieldInputs custom={custom} />           inside the form
//   await custom.save(savedId);                     after the record itself is saved
// Values live in core.record_field_values. If none are set up, nothing renders and save does nothing.
// CRM leads, contacts, companies and deals use their own custom fields (components/CustomFields.tsx).

export type RecordEntity = 'customer' | 'vendor' | 'item' | 'employee';

export type RecordField = { id: string; label: string; kind: 'text' | 'number' | 'date' | 'yes_no' | 'choice'; choices: string[]; required: boolean; help?: string | null };

export type RecordFieldsState = {
  fields: RecordField[];
  values: Record<string, string>;
  setValue: (fieldId: string, value: string) => void;
  save: (recordId: string | number | null | undefined) => Promise<void>;
};

export function useRecordFields(entity: RecordEntity, recordId?: string | number | null): RecordFieldsState {
  const [fields, setFields] = useState<RecordField[]>([]);
  const [values, setValues] = useState<Record<string, string>>({});

  useEffect(() => {
    let live = true;
    rpc('core', 'record_fields_list', { p_entity: entity })
      .then((d: any) => { if (live) setFields(d?.fields || []); })
      .catch(() => { if (live) setFields([]); });
    return () => { live = false; };
  }, [entity]);

  useEffect(() => {
    let live = true;
    if (recordId === null || recordId === undefined || recordId === '') { setValues({}); return; }
    rpc('core', 'record_field_values_get', { p_entity: entity, p_record: String(recordId) })
      .then((d: any) => { if (live) setValues(d || {}); })
      .catch(() => undefined);
    return () => { live = false; };
  }, [entity, recordId]);

  const setValue = (fieldId: string, value: string) => setValues((old) => ({ ...old, [fieldId]: value }));

  const save = async (id: string | number | null | undefined) => {
    if (!fields.length || id === null || id === undefined || id === '') return;
    const body: Record<string, string> = {};
    for (const f of fields) body[f.id] = f.kind === 'yes_no' ? (values[f.id] === 'true' ? 'true' : 'false') : (values[f.id] ?? '');
    await rpc('core', 'record_field_values_save', { p_entity: entity, p_record: String(id), p_values: body });
  };

  return { fields, values, setValue, save };
}

export function RecordFieldInputs({ custom }: { custom: RecordFieldsState }) {
  const { fields, values, setValue } = custom;
  if (!fields.length) return null;
  return (
    <div className="form-grid" style={{ marginTop: 12 }}>
      {fields.map((f) => {
        const value = values[f.id] ?? '';
        const hint = f.help ? <span className="muted"> {f.help}</span> : null;
        if (f.kind === 'yes_no') {
          return <label className="check" key={f.id}><input type="checkbox" checked={value === 'true'} onChange={(e) => setValue(f.id, e.target.checked ? 'true' : 'false')} />{f.label}{hint}</label>;
        }
        if (f.kind === 'choice') {
          // A choice removed in setup still shows, so saving doesn't silently change the record
          const choices = !value || f.choices.includes(value) ? f.choices : [value, ...f.choices];
          return (
            <label key={f.id}>{f.label}{hint}
              <select required={f.required} value={value} onChange={(e) => setValue(f.id, e.target.value)}>
                <option value="">None</option>
                {choices.map((c) => <option key={c} value={c}>{c}</option>)}
              </select>
            </label>
          );
        }
        return (
          <label key={f.id}>{f.label}{hint}
            <input
              required={f.required}
              type={f.kind === 'text' ? 'text' : f.kind}
              step={f.kind === 'number' ? 'any' : undefined}
              maxLength={f.kind === 'text' ? 2000 : undefined}
              value={value}
              onChange={(e) => setValue(f.id, e.target.value)}
            />
          </label>
        );
      })}
    </div>
  );
}

// Custom fields marked "Show in list" in Setup > Custom fields, as extra list columns. One call per list:
//   const listFields = useListFields('customer', rows.map((r) => r.id));
//   <ListFieldHeads list={listFields} />            inside the header row
//   <ListFieldCells list={listFields} id={row.id} /> inside each row
export type ListFieldsState = { fields: { id: string; label: string; kind: RecordField['kind'] }[]; values: Record<string, Record<string, string>> };

export function useListFields(entity: RecordEntity, ids: (string | number)[]): ListFieldsState {
  const [state, setState] = useState<ListFieldsState>({ fields: [], values: {} });
  const key = ids.map(String).join(',');
  useEffect(() => {
    let live = true;
    rpc('core', 'record_field_list_values', { p_entity: entity, p_records: key ? key.split(',') : [] })
      .then((d: any) => { if (live) setState({ fields: d?.fields || [], values: d?.values || {} }); })
      .catch(() => { if (live) setState({ fields: [], values: {} }); });
    return () => { live = false; };
  }, [entity, key]);
  return state;
}

const listValue = (kind: RecordField['kind'], v: string | undefined) => {
  if (v === undefined || v === '') return <span className="muted">—</span>;
  if (kind === 'yes_no') return v === 'true' ? 'Yes' : 'No';
  if (kind === 'date') { const d = new Date(`${v}T00:00:00`); return Number.isNaN(d.getTime()) ? v : d.toLocaleDateString(); }
  return v;
};

export function ListFieldHeads({ list }: { list: ListFieldsState }) {
  return <>{list.fields.map((f) => <th key={f.id} className={f.kind === 'number' ? 'num' : undefined}>{f.label}</th>)}</>;
}

export function ListFieldCells({ list, id }: { list: ListFieldsState; id: string | number }) {
  const row = list.values[String(id)] || {};
  return <>{list.fields.map((f) => <td key={f.id} className={f.kind === 'number' ? 'num' : 'wrap'}>{listValue(f.kind, row[f.id])}</td>)}</>;
}

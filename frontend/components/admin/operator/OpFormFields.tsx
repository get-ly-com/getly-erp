import { SelectField, TextField } from '@/components/admin/FormFields';
import { ACTION_LABEL, FeatureName, OpAction, OpForm } from '@/lib/platformOperator';
import a from '@/styles/access.module.css';

// What to do and for whom. Filled in from the typed words, and always open to change before the preview.
export default function OpFormFields({ form, errors, features, onChange }: {
  form: OpForm; errors: Record<string, string>; features: FeatureName[]; onChange: (patch: Partial<OpForm>) => void;
}) {
  return (
    <div className="stack">
      <div className={a.row}>
        <SelectField id="op-action" label="What to do" value={form.action} onChange={(v) => onChange({ action: v as OpAction })}
          options={(Object.keys(ACTION_LABEL) as OpAction[]).map((k) => ({ value: k, label: ACTION_LABEL[k] }))} />
        {form.action === 'trial_extend' && <TextField id="op-days" label="Extra days" value={form.days} error={errors.days} onChange={(v) => onChange({ days: v })} />}
        {form.action === 'space_set' && <TextField id="op-gb" label="Size in GB" value={form.gb} error={errors.gb} onChange={(v) => onChange({ gb: v })} />}
        {form.action === 'feature_set' && (
          <>
            <SelectField id="op-feature" label="Feature" value={form.feature} error={errors.feature} onChange={(v) => onChange({ feature: v })}
              options={[{ value: '', label: 'Choose' }, ...features.map((f) => ({ value: f.key, label: f.title }))]} />
            <SelectField id="op-on" label="Switch it" value={form.on ? 'on' : 'off'} onChange={(v) => onChange({ on: v === 'on' })} options={[{ value: 'on', label: 'On' }, { value: 'off', label: 'Off' }]} />
          </>
        )}
      </div>
      <div className={a.row}>
        <SelectField id="op-env" label="Companies" value={form.env} onChange={(v) => onChange({ env: v === 'test' ? 'test' : 'live' })} options={[{ value: 'live', label: 'Live' }, { value: 'test', label: 'Test' }]} />
        <TextField id="op-country" label="Country code" value={form.country} error={errors.country} placeholder="AE" onChange={(v) => onChange({ country: v.trim().toUpperCase(), all: false })} />
        <TextField id="op-trade" label="Trade" value={form.trade} placeholder="cleaning" onChange={(v) => onChange({ trade: v, all: false })} />
        <SelectField id="op-plan" label="Plan" value={form.plan} onChange={(v) => onChange({ plan: v, all: false })} options={[{ value: '', label: 'Any' }, { value: 'free', label: 'Free' }, { value: 'paid', label: 'Paid' }]} />
        <TextField id="op-name" label="Name contains" value={form.name} onChange={(v) => onChange({ name: v, all: false })} />
      </div>
      <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
        <input id="op-who" type="checkbox" checked={form.all} aria-describedby={errors.who ? 'op-who-note' : undefined}
          onChange={(e) => onChange(e.target.checked ? { all: true, country: '', trade: '', plan: '', name: '' } : { all: false })} />
        All {form.env} companies
      </label>
      {errors.who && <span id="op-who-note" role="alert" className="small" style={{ color: 'var(--danger)' }}>{errors.who}</span>}
    </div>
  );
}

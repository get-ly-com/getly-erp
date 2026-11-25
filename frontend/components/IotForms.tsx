import { FormEvent, useEffect, useMemo, useState } from 'react';
import Icon from '@/components/Icon';
import { KIND_HINTS, KIND_LABELS, metricLabel, ruleSentence } from '@/components/IotKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/iot.module.css';

// The device form, the rule builder and the one-time key window, shared by the Devices pages.

const blank = (value: any) => (value === null || value === undefined ? '' : String(value));

const OFFLINE_CHOICES = [
  [5, '5 minutes'], [15, '15 minutes'], [30, '30 minutes'], [60, '1 hour'], [120, '2 hours'],
  [240, '4 hours'], [720, '12 hours'], [1440, '1 day']
] as const;

// New device, or a change to one. "device" is a device from overview or device_detail.
// A new device comes back with its key, which the caller shows once with <KeyModal>.
export function DeviceForm({ device, locations, equipment, onClose, onSaved }: {
  device?: any;
  locations: any[];
  equipment?: any[] | null;
  onClose: () => void;
  onSaved: (result: any) => void;
}) {
  const [form, setForm] = useState({
    name: blank(device?.name),
    kind: device?.kind || 'sensor',
    location_id: blank(device?.location_id),
    location_text: blank(device?.location_text),
    equipment_id: blank(device?.equipment_id),
    offline_after_minutes: String(device?.offline_after_minutes || 15),
    notes: blank(device?.notes)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));
  const offlineChoices = OFFLINE_CHOICES.some(([value]) => String(value) === form.offline_after_minutes)
    ? OFFLINE_CHOICES : [...OFFLINE_CHOICES, [Number(form.offline_after_minutes), `${form.offline_after_minutes} minutes`] as const];

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const data = {
          name: form.name,
          kind: form.kind,
          location_id: form.location_id || null,
          location_text: form.location_text,
          equipment_id: form.equipment_id || null,
          offline_after_minutes: Number(form.offline_after_minutes),
          notes: form.notes
        };
        const result = await rpc('iot', 'save_device', { p_device: device?.id || null, p_data: data });
        toast.success(device ? 'Device saved' : 'Device added', { detail: form.name });
        onSaved({ ...result, name: form.name });
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={device ? 'Edit device' : 'Add device'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Name
            <input required autoFocus maxLength={80} placeholder="Walk-in fridge" value={form.name} onChange={(e) => set('name', e.target.value)} />
          </label>
          <fieldset className={s.kindPicker} style={{ gridColumn: '1 / -1' }}>
            <legend>What is it?</legend>
            {Object.entries(KIND_LABELS).map(([value, label]) => (
              <label key={value} className={s.kindOption}>
                <input type="radio" name="kind" value={value} checked={form.kind === value} onChange={() => set('kind', value)} />
                <span><strong>{label}</strong><small>{KIND_HINTS[value]}</small></span>
              </label>
            ))}
          </fieldset>
          <label>Site
            <select value={form.location_id} onChange={(e) => set('location_id', e.target.value)}>
              <option value="">No site</option>
              {locations.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
            </select>
          </label>
          <label>Where exactly
            <input maxLength={120} placeholder="Cold store, aisle 1" value={form.location_text} onChange={(e) => set('location_text', e.target.value)} />
          </label>
          <label>Call it offline after
            <select value={form.offline_after_minutes} onChange={(e) => set('offline_after_minutes', e.target.value)}>
              {offlineChoices.map(([value, label]) => <option key={value} value={value}>{label} with no data</option>)}
            </select>
          </label>
          {equipment && equipment.length > 0 && (
            <label>Equipment
              <select value={form.equipment_id} onChange={(e) => set('equipment_id', e.target.value)}>
                <option value="">Not linked</option>
                {equipment.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
              </select>
            </label>
          )}
          <label style={{ gridColumn: '1 / -1' }}>Notes
            <textarea rows={2} maxLength={500} value={form.notes} onChange={(e) => set('notes', e.target.value)} />
          </label>
        </div>
        {!device && <p className="muted">You get a device key next. Put it in the device so its readings land here.</p>}
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy} className="primary">{device ? 'Save' : 'Add device'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// Shown once, right after a key is made. The key lives only in this window's memory:
// the database keeps a fingerprint, so closing this is the last time anyone sees it.
export function KeyModal({ deviceName, secret, onClose }: { deviceName: string; secret: string; onClose: () => void }) {
  const [copied, setCopied] = useState('');
  const base = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/$/, '');
  const sample = `curl -X POST ${base || 'https://<your-project>.supabase.co'}/rest/v1/rpc/ingest \\
  -H "apikey: <public anon key>" \\
  -H "Content-Type: application/json" \\
  -H "Content-Profile: iot" \\
  -d '{"p_key": "${secret}", "p_readings": [{"metric": "temperature", "value": 4.2, "unit": "°C"}]}'`;

  const copy = async (text: string, what: string) => {
    try {
      await navigator.clipboard.writeText(text);
      setCopied(what);
      toast.success(what === 'key' ? 'Key copied' : 'Example copied');
    } catch {
      toast.error('Could not copy', { detail: 'Select the text and copy it by hand.' });
    }
  };

  return (
    <Modal title="Your device key" onClose={onClose}>
      <p className="muted" style={{ marginTop: 0 }}>
        This is the only time you will see the key for <strong>{deviceName}</strong>. Copy it into the device now.
        If it gets lost, make a new one from the device page.
      </p>
      <div className={s.keyBox}>
        <input readOnly aria-label="Device key" value={secret} onFocus={(e) => e.currentTarget.select()} />
        <button type="button" className="primary" onClick={() => copy(secret, 'key')}>
          <Icon name={copied === 'key' ? 'check' : 'copy'} size={16} /> {copied === 'key' ? 'Copied' : 'Copy'}
        </button>
      </div>
      <details className={s.howTo}>
        <summary>How a device sends readings</summary>
        <p className="muted">Send up to 100 readings at a time, at most 60 times a minute. Leave out <code>ts</code> to use the time it arrives.</p>
        <pre className="code-block">{sample}</pre>
        <button type="button" className="small" onClick={() => copy(sample, 'sample')}>
          <Icon name={copied === 'sample' ? 'check' : 'copy'} size={14} /> Copy example
        </button>
      </details>
      <div className="form-actions">
        <button type="button" className="primary" onClick={onClose}>I saved the key</button>
      </div>
    </Modal>
  );
}

// The rule builder. Reads as a sentence: "When Walk-in fridge temperature goes above 5 °C for 10 minutes".
const GEO_KINDS = ['geofence_exit', 'geofence_enter', 'speed'];

export function RuleForm({ rule, devices, deviceId, maintenanceReady, geofences = [], fieldReady, onClose, onSaved }: {
  rule?: any;
  devices: any[];
  deviceId?: string;
  maintenanceReady?: boolean;
  geofences?: any[];
  fieldReady?: boolean;
  onClose: () => void;
  onSaved: () => void;
}) {
  const active = devices.filter((d) => d.active || d.id === rule?.device_id);
  const [form, setForm] = useState({
    name: blank(rule?.name),
    device_id: rule?.device_id || deviceId || active[0]?.id || '',
    kind: rule?.kind || 'threshold',
    metric: blank(rule?.metric),
    op: rule?.op || 'above',
    threshold: blank(rule?.threshold),
    for_minutes: blank(rule?.for_minutes ?? 10),
    offline_minutes: blank(rule?.offline_minutes ?? 60),
    notify: rule ? rule.notify !== false : true,
    create_task: !!rule?.create_task,
    create_maintenance: !!rule?.create_maintenance,
    create_field_job: !!rule?.create_field_job,
    geofence_id: rule?.geofence_id || geofences[0]?.id || '',
    speed_limit: blank(rule?.speed_limit ?? 90),
    enabled: rule ? rule.enabled !== false : true
  });
  const [named, setNamed] = useState(!!rule);
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));

  const device = active.find((d) => d.id === form.device_id);
  const metrics: any[] = device?.metrics || [];
  const unit = metrics.find((m) => m.metric === form.metric)?.unit || null;

  // Start with the device's first metric so the common case is two clicks
  useEffect(() => {
    if (form.kind === 'threshold' && !form.metric && metrics.length) set('metric', metrics[0].metric);
  }, [form.device_id, form.kind]);

  const suggested = useMemo(() => {
    if (!device) return '';
    if (form.kind === 'offline') return `${device.name} stopped reporting`;
    const fence = geofences.find((g) => g.id === form.geofence_id);
    if (form.kind === 'geofence_exit') return fence ? `${device.name} left ${fence.name}` : '';
    if (form.kind === 'geofence_enter') return fence ? `${device.name} entered ${fence.name}` : '';
    if (form.kind === 'speed') return `${device.name} over ${form.speed_limit || '…'} km/h`;
    if (!form.metric) return '';
    return `${device.name} ${metricLabel(form.metric).toLowerCase()} too ${form.op === 'below' ? 'low' : 'high'}`;
  }, [device, form.kind, form.metric, form.op, form.geofence_id, form.speed_limit]);
  useEffect(() => {
    if (!named) set('name', suggested.slice(0, 80));
  }, [suggested]);

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const data: Record<string, unknown> = {
          name: form.name,
          device_id: form.device_id,
          kind: form.kind,
          notify: form.notify,
          create_task: form.create_task,
          create_maintenance: form.create_maintenance,
          create_field_job: form.create_field_job,
          enabled: form.enabled
        };
        if (GEO_KINDS.includes(form.kind)) {
          if (form.kind === 'speed') {
            if (!Number.isFinite(Number(form.speed_limit)) || Number(form.speed_limit) <= 0) throw new Error('Enter the speed limit in km/h');
            data.speed_limit = Number(form.speed_limit);
          } else {
            if (!form.geofence_id) throw new Error('Add an area on the Map page first');
            data.geofence_id = form.geofence_id;
          }
          await rpc('iot', 'save_geo_rule', { p_rule: rule?.id || null, p_data: data });
        } else if (form.kind === 'threshold') {
          if (form.threshold.trim() === '' || !Number.isFinite(Number(form.threshold))) throw new Error('Enter the limit as a number');
          Object.assign(data, { metric: form.metric, op: form.op, threshold: Number(form.threshold), for_minutes: Number(form.for_minutes || 0) });
        } else {
          Object.assign(data, { offline_minutes: Number(form.offline_minutes) });
        }
        if (!GEO_KINDS.includes(form.kind)) {
          const saved = await rpc<any>('iot', 'save_rule', { p_rule: rule?.id || null, p_data: data });
          if (form.create_field_job || rule?.create_field_job) {
            await rpc('iot', 'set_rule_field_job', { p_rule: saved?.id || rule?.id, p_on: form.create_field_job });
          }
        }
        toast.success(rule ? 'Rule saved' : 'Rule added', {
          detail: rule ? 'Any open alert from the old version was closed.' : 'It is checked every minute.'
        });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const preview = ruleSentence({ ...form, threshold: form.threshold === '' ? '…' : form.threshold,
    geofence_name: geofences.find((g) => g.id === form.geofence_id)?.name }, unit);

  return (
    <Modal title={rule ? 'Edit rule' : 'New rule'} onClose={onClose}>
      <form onSubmit={submit}>
        {active.length === 0 ? (
          <p className="muted">Add a device first. A rule watches one device.</p>
        ) : (
          <>
            <div className={s.builder}>
              <span className={s.builderWord}>When</span>
              <label className={s.builderField}><span className="sr-only">Device</span>
                <select aria-label="Device" value={form.device_id} onChange={(e) => { set('device_id', e.target.value); set('metric', ''); }}>
                  {active.map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}
                </select>
              </label>
              <div className={s.segmented} role="group" aria-label="Watch">
                <button type="button" aria-pressed={form.kind === 'threshold'} onClick={() => set('kind', 'threshold')}>A reading</button>
                <button type="button" aria-pressed={form.kind === 'offline'} onClick={() => set('kind', 'offline')}>Goes quiet</button>
                <button type="button" aria-pressed={form.kind === 'geofence_exit'} onClick={() => set('kind', 'geofence_exit')}>Leaves an area</button>
                <button type="button" aria-pressed={form.kind === 'geofence_enter'} onClick={() => set('kind', 'geofence_enter')}>Enters an area</button>
                <button type="button" aria-pressed={form.kind === 'speed'} onClick={() => set('kind', 'speed')}>Over speed</button>
              </div>
            </div>

            {form.kind === 'geofence_exit' || form.kind === 'geofence_enter' ? (
              geofences.length ? (
                <div className={s.builder}>
                  <span className={s.builderWord}>{form.kind === 'geofence_exit' ? 'leaves' : 'enters'}</span>
                  <label className={s.builderField}><span className="sr-only">Area</span>
                    <select aria-label="Area" value={form.geofence_id} onChange={(e) => set('geofence_id', e.target.value)}>
                      {geofences.map((g) => <option key={g.id} value={g.id}>{g.name}</option>)}
                    </select>
                  </label>
                </div>
              ) : (
                <p className="muted" style={{ marginTop: 6 }}>No areas yet. Draw one on the <a href="/dashboard/iot/map">Map</a> page first, like your depot or a customer site.</p>
              )
            ) : form.kind === 'speed' ? (
              <div className={s.builder}>
                <span className={s.builderWord}>goes faster than</span>
                <label className={`${s.builderField} ${s.builderNumber}`}><span className="sr-only">Speed limit</span>
                  <input aria-label="Speed limit" type="number" min={1} max={2000} step="any" required value={form.speed_limit} onChange={(e) => set('speed_limit', e.target.value)} />
                  <span className={s.unit}>km/h</span>
                </label>
              </div>
            ) : form.kind === 'threshold' ? (
              <div className={s.builder}>
                <label className={s.builderField}><span className="sr-only">Metric</span>
                  <input aria-label="Metric" list="iot-metrics" required maxLength={40} placeholder="temperature" value={form.metric}
                    onChange={(e) => set('metric', e.target.value.toLowerCase())} />
                  <datalist id="iot-metrics">
                    {metrics.map((m) => <option key={m.metric} value={m.metric}>{metricLabel(m.metric)}</option>)}
                  </datalist>
                </label>
                <span className={s.builderWord}>goes</span>
                <div className={s.segmented} role="group" aria-label="Direction">
                  <button type="button" aria-pressed={form.op === 'above'} onClick={() => set('op', 'above')}>Above</button>
                  <button type="button" aria-pressed={form.op === 'below'} onClick={() => set('op', 'below')}>Below</button>
                </div>
                <label className={`${s.builderField} ${s.builderNumber}`}><span className="sr-only">Limit</span>
                  <input aria-label="Limit" type="number" step="any" required value={form.threshold} onChange={(e) => set('threshold', e.target.value)} />
                  {unit && <span className={s.unit}>{unit}</span>}
                </label>
                <span className={s.builderWord}>for</span>
                <label className={`${s.builderField} ${s.builderNumber}`}><span className="sr-only">Minutes</span>
                  <input aria-label="For how many minutes" type="number" min={0} max={1440} step={1} value={form.for_minutes} onChange={(e) => set('for_minutes', e.target.value)} />
                  <span className={s.unit}>min</span>
                </label>
              </div>
            ) : (
              <div className={s.builder}>
                <span className={s.builderWord}>sends nothing for</span>
                <label className={`${s.builderField} ${s.builderNumber}`}><span className="sr-only">Minutes</span>
                  <input aria-label="Minutes with no data" type="number" min={1} max={10080} step={1} required value={form.offline_minutes} onChange={(e) => set('offline_minutes', e.target.value)} />
                  <span className={s.unit}>min</span>
                </label>
              </div>
            )}
            {GEO_KINDS.includes(form.kind) && (
              <p className="muted" style={{ marginTop: 6 }}>The device sends its position as readings named lat and lng{form.kind === 'speed' ? ', and speed in km/h' : ''}. Checked as each one arrives.</p>
            )}
            {form.kind === 'threshold' && metrics.length === 0 && (
              <p className="muted" style={{ marginTop: 6 }}>This device has not sent anything yet. Type the metric name it will send, like temperature.</p>
            )}

            <p className={s.preview}><Icon name="bell" size={14} /> Alert when {device?.name}: {preview.charAt(0).toLowerCase() + preview.slice(1)}</p>

            <div className="form-grid">
              <label style={{ gridColumn: '1 / -1' }}>Rule name
                <input required maxLength={80} value={form.name} onChange={(e) => { setNamed(true); set('name', e.target.value); }} />
              </label>
            </div>
            <label className="check"><input type="checkbox" checked={form.notify} onChange={(e) => set('notify', e.target.checked)} /> Notify owners and admins in the app</label>
            <label className="check"><input type="checkbox" checked={form.create_task} onChange={(e) => set('create_task', e.target.checked)} /> Add a follow-up task in CRM</label>
            {maintenanceReady && (
              <label className="check"><input type="checkbox" checked={form.create_maintenance} onChange={(e) => set('create_maintenance', e.target.checked)} /> Ask for maintenance on the linked equipment</label>
            )}
            {fieldReady && (
              <label className="check"><input type="checkbox" checked={form.create_field_job} onChange={(e) => set('create_field_job', e.target.checked)} /> Create a field service job to send someone out</label>
            )}
            {rule && <label className="check"><input type="checkbox" checked={form.enabled} onChange={(e) => set('enabled', e.target.checked)} /> Rule is on</label>}
          </>
        )}
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy || active.length === 0} className="primary">{rule ? 'Save rule' : 'Add rule'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

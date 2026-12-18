import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { normaliseSettings, parsePresets, TipSettings } from '@/lib/tips';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Tip buttons on the till and table bills (migration 7100). Owners and admins change them.
export default function TipSettingsCard() {
  const [settings, setSettings] = useState<TipSettings | null>(null);
  const [presetText, setPresetText] = useState('');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();

  const show = (raw: any) => {
    const next = normaliseSettings(raw);
    setSettings(next);
    setPresetText(next.presets.join(', '));
  };
  useEffect(() => { rpc('commerce', 'tip_settings_get').then(show).catch((err: any) => setProblem(err.message)); }, []);

  if (!settings) return problem ? <ErrorNotice message={problem} /> : null;
  const canEdit = Boolean(settings.can_edit);

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setProblem('');
      const parsed = parsePresets(presetText);
      if (parsed.error) { setProblem(parsed.error); return; }
      try {
        show(await rpc('commerce', 'tip_settings_set', { p_enabled: settings.enabled, p_presets: parsed.presets, p_on_pre_tax: settings.on_pre_tax }));
        toast.success(settings.enabled ? 'Tip buttons are on' : 'Tip buttons are off');
      } catch (err: any) { setProblem(err.message); }
    });
  };

  return (
    <form onSubmit={save} className="stack" id="tips">
      <fieldset disabled={!canEdit} style={{ border: 0, padding: 0, margin: 0 }}>
        <section className="card">
          <h3 className={s.title}>Tips</h3>
          <div className="form-grid">
            <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}>
              <input type="checkbox" checked={settings.enabled} onChange={(e) => setSettings({ ...settings, enabled: e.target.checked })} />
              Ask for a tip at the till and on table bills
            </label>
            <label>Tip buttons (%)
              <input value={presetText} onChange={(e) => setPresetText(e.target.value)} placeholder="10, 15, 20" inputMode="decimal" />
              <span className="muted small">Up to 4, separated by commas. Custom and No tip are always there.</span>
            </label>
            <label>Work the tip out on
              <select value={settings.on_pre_tax ? 'pre' : 'post'} onChange={(e) => setSettings({ ...settings, on_pre_tax: e.target.value === 'pre' })}>
                <option value="pre">The bill before tax</option>
                <option value="post">The bill with tax</option>
              </select>
            </label>
            <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>
              Tips are kept for your team and never counted as sales. Each shift report shows cash and card tips.
            </p>
          </div>
        </section>
      </fieldset>
      <ErrorNotice message={problem} />
      {canEdit && <div className="form-actions"><button className="primary" disabled={busy}>Save tips</button></div>}
    </form>
  );
}

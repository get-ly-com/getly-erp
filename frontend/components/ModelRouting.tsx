import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Settings → AI → Model routing (migration 3000). Which model each AI feature uses, what each model can do,
// and the company's policy: allowed ways of reaching a model and a "keep data inside" switch.
// Hides itself until the migration is applied (the status RPC errors).

type Task = 'reasoning' | 'fast' | 'vision' | 'speech' | 'code';
type Route = { allowed: boolean; route: string; reason?: string; model?: string; task: string; note?: string | null; price?: { input: number; output: number } };
type Model = { model: string; label: string; provider: string; tasks: Task[]; connected: boolean; note: string | null; priced: boolean; input: number | null; output: number | null; getly_input: number | null; getly_output: number | null };
type Feature = { feature: string; label: string; default_task: Task; task: Task; model: string | null; custom: boolean; route: Route };
type Status = {
  can_manage: boolean; mode: 'off' | 'own_key' | 'getly';
  policy: { allowed_channels: string[]; local_only: boolean; self_hosted_url: string | null; self_hosted_model: string | null; self_hosted_set: boolean; updated_at: string | null };
  models: Model[]; features: Feature[];
};

const TASKS: Record<Task, string> = {
  fast: 'Quick task or sorting', reasoning: 'Reasoning and writing', vision: 'Reading images', speech: 'Speech', code: 'Code'
};
const REFUSED: Record<string, string> = {
  off: 'Rules only: AI is off',
  local_only: 'Rules only: data kept inside',
  channel_blocked: 'Rules only: this way of reaching a model is not allowed',
  no_model: 'Rules only: no connected model does this task',
  model_unfit: 'Rules only: the chosen model can’t do this task'
};
const usd = (v: number | null) => (v == null ? '—' : `$${Number(v).toFixed(2)}`);

export default function ModelRouting() {
  const [s, setS] = useState<Status | null>(null);
  const [hidden, setHidden] = useState(false);
  const [channels, setChannels] = useState<string[]>([]);
  const [localOnly, setLocalOnly] = useState(false);
  const [url, setUrl] = useState('');
  const [selfModel, setSelfModel] = useState('');
  const busy = useSubmit();

  const load = useCallback(async () => {
    try {
      const r = await rpc<Status>('core', 'ai_routing_status');
      setS(r);
      setChannels(r.policy.allowed_channels);
      setLocalOnly(r.policy.local_only);
      setUrl(r.policy.self_hosted_url || '');
      setSelfModel(r.policy.self_hosted_model || '');
    } catch { setHidden(true); }
  }, []);
  useEffect(() => { load(); }, [load]);

  if (hidden || !s) return null;
  const manage = s.can_manage;
  const toggle = (c: string) => setChannels((x) => (x.includes(c) ? x.filter((y) => y !== c) : [...x, c]));
  const changed = localOnly !== s.policy.local_only || url !== (s.policy.self_hosted_url || '') || selfModel !== (s.policy.self_hosted_model || '')
    || [...channels].sort().join() !== [...s.policy.allowed_channels].sort().join();

  const savePolicy = () => busy.run(async () => {
    try {
      await rpc('core', 'ai_routing_save', { p_data: { allowed_channels: channels, local_only: localOnly, self_hosted_url: url, self_hosted_model: selfModel } });
      toast.success('Model routing saved');
      await load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  const setFeature = (f: Feature, task: Task | null, model: string | null) => busy.run(async () => {
    try {
      await rpc('core', 'ai_routing_set_feature', { p_feature: f.feature, p_task: task, p_model: model });
      await load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  const fits = (task: Task) => s.models.filter((m) => m.connected && m.priced && m.tasks.includes(task));

  return (
    <Card title="Model routing" aside={<span className="muted small">Which model each feature uses</span>}>
      <div style={{ display: 'grid', gap: 16 }}>
        <p className="muted small" style={{ margin: 0 }}>
          With nothing changed here, every feature uses {s.models[0]?.label || 'Claude Haiku 5.5'}, as before. ErpJoy AI always uses Claude Haiku 5.5;
          with your own Anthropic key you can choose a different model for a feature. When a feature can’t get a model under these rules, it uses its rules instead.
        </p>

        <fieldset disabled={!manage || busy.busy} style={{ border: 0, padding: 0, margin: 0, display: 'grid', gap: 10 }}>
          <b className="small">Policy</b>
          <label className="small" style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
            <input type="checkbox" checked={channels.includes('getly')} onChange={() => toggle('getly')} />
            <span>Allow ErpJoy AI <span className="muted">(data goes to Anthropic through ErpJoy’s account)</span></span>
          </label>
          <label className="small" style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
            <input type="checkbox" checked={channels.includes('own_key')} onChange={() => toggle('own_key')} />
            <span>Allow our own Anthropic key <span className="muted">(data goes to Anthropic under your own contract with them)</span></span>
          </label>
          <label className="small" style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
            <input type="checkbox" checked={localOnly} onChange={(e) => setLocalOnly(e.target.checked)} />
            <span><b>Never send our data outside</b><br /><span className="muted">Every AI feature uses its rules. No data goes to any outside AI provider.</span></span>
          </label>
          <div style={{ display: 'grid', gap: 6, maxWidth: 560 }}>
            <span className="small"><b>Self-hosted model</b> (OpenAI-compatible endpoint you run)</span>
            <span className="badge" style={{ justifySelf: 'start' }}>Not connected</span>
            <span className="muted small">You can save the address now. ErpJoy can’t call self-hosted endpoints yet, so saving it does not turn any feature on.</span>
            {manage && (
              <>
                <input type="url" placeholder="https://llm.yourcompany.com/v1" value={url} onChange={(e) => setUrl(e.target.value)} />
                <input type="text" placeholder="Model name on that endpoint" value={selfModel} onChange={(e) => setSelfModel(e.target.value)} />
              </>
            )}
            {!manage && s.policy.self_hosted_set && <span className="small">An endpoint is saved.</span>}
          </div>
          {manage ? <div><button type="button" className="btn" disabled={!changed || busy.busy} onClick={savePolicy}>{busy.busy ? 'Saving…' : 'Save policy'}</button></div>
            : <p className="muted small" style={{ margin: 0 }}>Only the owner or an admin can change this.</p>}
        </fieldset>

        <div>
          <b className="small">Features</b>
          <div className="table-wrap" style={{ overflowX: 'auto', width: 0, minWidth: '100%', marginTop: 6 }}><table>
            <thead><tr><th>Feature</th><th>Kind of task</th><th>Model (own key only)</th><th>Right now</th></tr></thead>
            <tbody>{s.features.map((f) => (
              <tr key={f.feature}>
                <td>{f.label}</td>
                <td>
                  <select aria-label={`Task for ${f.label}`} disabled={!manage || busy.busy} value={f.task}
                    onChange={(e) => { const t = e.target.value as Task; setFeature(f, t === f.default_task && !f.model ? null : t, f.model && fits(t).some((m) => m.model === f.model) ? f.model : null); }}>
                    {(Object.keys(TASKS) as Task[]).map((t) => <option key={t} value={t}>{TASKS[t]}{t === f.default_task ? ' (default)' : ''}</option>)}
                  </select>
                </td>
                <td>
                  <select aria-label={`Model for ${f.label}`} disabled={!manage || busy.busy} value={f.model || ''}
                    onChange={(e) => setFeature(f, f.task, e.target.value || null)}>
                    <option value="">Automatic</option>
                    {fits(f.task).map((m) => <option key={m.model} value={m.model}>{m.label}</option>)}
                  </select>
                </td>
                <td className="small">
                  {f.route.allowed ? <><b>{f.route.model}</b><span className="muted"> via {f.route.route === 'getly' ? 'ErpJoy AI' : 'your key'}</span>{f.route.note && <span className="muted" style={{ display: 'block' }}>{f.route.note}</span>}</>
                    : <span className="muted">{REFUSED[f.route.reason || ''] || 'Rules only'}</span>}
                </td>
              </tr>
            ))}</tbody>
          </table></div>
        </div>

        <div>
          <b className="small">Models</b>
          <div className="table-wrap" style={{ overflowX: 'auto', width: 0, minWidth: '100%', marginTop: 6 }}><table>
            <thead><tr><th>Model</th><th>Can do</th><th className="num">Your key, per million tokens in / out</th><th className="num">ErpJoy AI, per million in / out</th><th>Status</th></tr></thead>
            <tbody>
              {s.models.map((m) => (
                <tr key={m.model}>
                  <td>{m.label}<span className="muted small" style={{ display: 'block' }}>{m.note}</span></td>
                  <td className="small">{m.tasks.map((t) => TASKS[t]).join(', ')}</td>
                  <td className="num">{usd(m.input)} / {usd(m.output)}</td>
                  <td className="num">{m.getly_input == null ? 'Not offered' : `${usd(m.getly_input)} / ${usd(m.getly_output)}`}</td>
                  <td className="small">{m.connected && m.priced ? 'Connected' : 'Not connected'}</td>
                </tr>
              ))}
              <tr>
                <td>Self-hosted model<span className="muted small" style={{ display: 'block' }}>Data stays on servers you run</span></td>
                <td className="small">Depends on your model</td><td className="num">—</td><td className="num">Not offered</td>
                <td className="small">Not connected</td>
              </tr>
            </tbody>
          </table></div>
          <p className="muted small" style={{ marginTop: 8 }}>No connected model handles speech. Prices are Anthropic’s list prices; with your own key Anthropic bills you directly.</p>
        </div>
      </div>
    </Card>
  );
}

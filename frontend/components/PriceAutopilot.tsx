import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Price autopilot with a leash (5450): the owner sets how far prices may move on their own; every morning
// the suggested prices inside the leash are applied, the rest wait for a person, and each change can be
// undone in one tap. Owners and admins see it; only an owner changes the leash. Hides until 5450 is applied.

type Mode = 'off' | 'suggest' | 'auto';
type Leash = { mode: Mode; max_step_pct: number; cooldown_days: number; max_items: number; set_at: string | null; set_by: string | null };
type PlanItem = { item_id: string; name: string; old_price: number; new_price: number; suggested: number; step_pct: number; why: string; hold_reason: string | null };
type LogRow = { id: string; at: string; item: string; status: 'applied' | 'undone'; old_price: number; new_price: number; why: string; undone_at: string | null };
type View = { is_owner: boolean; leash: Leash; plan: { currency: string; items: PlanItem[]; to_apply: number }; log: LogRow[] };

const MODES: { value: Mode; label: string; line: string }[] = [
  { value: 'off', label: 'Off', line: 'Nothing changes on its own.' },
  { value: 'suggest', label: 'Show me', line: 'Each morning it lists what it would change. You apply by hand.' },
  { value: 'auto', label: 'On a leash', line: 'Each morning it applies the changes inside your limits and tells you.' }
];
const day = (iso: string) => new Date(iso).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });

export default function PriceAutopilot() {
  const [v, setV] = useState<View | null>(null);
  const [form, setForm] = useState<Leash | null>(null);
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => {
    rpc<View>('analytics', 'price_autopilot_view').then((x) => { setV(x); setForm(x.leash); }).catch(() => setV(null));
  }, []);
  useEffect(load, [load]);

  if (!v || !form) return null;
  const cur = v.plan.currency;
  const changed = JSON.stringify(form) !== JSON.stringify(v.leash);

  const save = async () => {
    setBusy(true);
    try {
      const x = await rpc<View>('analytics', 'price_leash_set', {
        p_mode: form.mode, p_max_step_pct: Number(form.max_step_pct), p_cooldown_days: Number(form.cooldown_days), p_max_items: Number(form.max_items)
      });
      setV(x); setForm(x.leash);
      toast.success(form.mode === 'auto' ? 'Autopilot is on. It runs every morning at 06:30 UTC.' : 'Saved');
    } catch (err: any) {
      toast.error('Not saved', { detail: err.message });
    } finally { setBusy(false); }
  };
  const undo = async (r: LogRow) => {
    setBusy(true);
    try {
      await rpc('analytics', 'price_autopilot_undo', { p_log: r.id });
      toast.success(`${r.item} is back to ${money(r.old_price, cur)}`);
      load();
    } catch (err: any) {
      toast.error('Not undone', { detail: err.message });
    } finally { setBusy(false); }
  };
  const num = (k: 'max_step_pct' | 'cooldown_days' | 'max_items', min: number, max: number, label: string, unit: string) => (
    <label className="stack" style={{ gap: 4 }}>
      <span className="small">{label}</span>
      <span><input type="number" min={min} max={max} value={form[k]} disabled={!v.is_owner || busy} style={{ width: 90 }}
        onChange={(e) => setForm({ ...form, [k]: e.target.value === '' ? min : Number(e.target.value) })} /> {unit}</span>
    </label>
  );

  return (
    <div id="autopilot">
      <Card title={<><NewTag />Price autopilot</>} aside={<span className="muted small">{v.leash.set_at ? `set by ${v.leash.set_by} on ${day(v.leash.set_at)}` : 'not set up'}</span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          Let suggested prices apply themselves, within limits you set. Every change is logged with its reason and can be undone in one tap.
        </p>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          {MODES.map((m) => (
            <label key={m.value} className="card" style={{ flex: '1 1 180px', cursor: v.is_owner ? 'pointer' : 'default', borderColor: form.mode === m.value ? 'var(--accent)' : undefined }}>
              <input type="radio" name="price-mode" checked={form.mode === m.value} disabled={!v.is_owner || busy} onChange={() => setForm({ ...form, mode: m.value })} />{' '}
              <b>{m.label}</b><div className="muted small">{m.line}</div>
            </label>
          ))}
        </div>
        {form.mode !== 'off' && (
          <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap', marginTop: 12 }}>
            {num('max_step_pct', 1, 15, 'Biggest rise in one step', '%')}
            {num('cooldown_days', 30, 365, 'Leave an item alone after a change for', 'days')}
            {num('max_items', 1, 100, 'Most items changed in one morning', 'items')}
          </div>
        )}
        {v.is_owner ? (changed && <p><button type="button" className="button primary" disabled={busy} onClick={save}>Save</button></p>)
          : <p className="muted small">Only an owner can change these limits.</p>}

        <h4>If it ran now</h4>
        {v.plan.items.length === 0 ? <p className="muted">No price needs to move right now.</p> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Item</th><th className="num">Now</th><th className="num">New</th><th>Why</th><th>Held back</th></tr></thead>
            <tbody>{v.plan.items.slice(0, 20).map((x) => (
              <tr key={x.item_id}>
                <td>{x.name}</td>
                <td className="num">{money(x.old_price, cur)}</td>
                <td className="num"><b>{money(x.new_price, cur)}</b> <span className="muted small">+{x.step_pct}%{x.new_price < x.suggested ? `, advisor says ${money(x.suggested, cur)}` : ''}</span></td>
                <td className="small">{x.why}</td>
                <td className="small">{x.hold_reason ? <span className="muted">{x.hold_reason}</span> : <span style={{ color: 'var(--good)' }}>Would apply</span>}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}

        {v.log.length > 0 && (
          <>
            <h4>What it changed (last 60 days)</h4>
            <div className="table-wrap"><table>
              <thead><tr><th>Day</th><th>Item</th><th className="num">From</th><th className="num">To</th><th>Why</th><th /></tr></thead>
              <tbody>{v.log.map((r) => (
                <tr key={r.id}>
                  <td className="small">{day(r.at)}</td>
                  <td>{r.item}</td>
                  <td className="num">{money(r.old_price, cur)}</td>
                  <td className="num">{money(r.new_price, cur)}</td>
                  <td className="small">{r.why}</td>
                  <td>{r.status === 'undone'
                    ? <span className="muted small">Undone {r.undone_at ? day(r.undone_at) : ''}</span>
                    : <button type="button" className="button small ghost" disabled={busy} onClick={() => undo(r)}>Undo</button>}</td>
                </tr>
              ))}</tbody>
            </table></div>
          </>
        )}
      </Card>
    </div>
  );
}

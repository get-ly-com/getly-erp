import { type FormEvent, useEffect, useState } from 'react';
import type { ScaleSettings } from '@/lib/partnerScale';

// The rules that let the network run without you
export default function PartnerRules({ settings, onSave }: { settings: ScaleSettings; onSave: (s: ScaleSettings) => Promise<boolean> }) {
  const [s, setS] = useState(settings);
  useEffect(() => setS(settings), [settings]);
  const number = (key: 'auto_approve_daily' | 'min_payout' | 'payout_wait_days', label: string, max: number) => (
    <label>{label}<input type="number" required min={0} max={max} value={s[key]} onChange={(e) => setS({ ...s, [key]: Number(e.target.value) })} /></label>
  );
  return (
    <section>
      <h2>Rules for joining and paying</h2>
      <form onSubmit={(e: FormEvent) => { e.preventDefault(); onSave(s); }} style={{ display: 'grid', gap: 10, maxWidth: 460 }}>
        <label style={{ display: 'flex', gap: 8 }}><input type="checkbox" style={{ width: 'auto' }} checked={s.auto_approve} onChange={(e) => setS({ ...s, auto_approve: e.target.checked })} /> Approve normal applications automatically</label>
        {number('auto_approve_daily', 'At most this many a day', 10000)}
        {number('min_payout', 'Smallest payout, in dollars, euros or pounds', 1000)}
        {number('payout_wait_days', 'Days to wait after payout details change', 30)}
        <p className="muted">The partner agreement mentions the smallest payout. If you change it here, change it there too.</p>
        <div><button type="submit">Save</button></div>
      </form>
    </section>
  );
}

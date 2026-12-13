import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { Card } from '@/components/PlanningKit';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Owner switches that let AI staff finish low-risk follow-ups on their own
// (planning.follow_ups_list / save_follow_up, migration 4913). Off until switched on;
// each has a daily cap, and a run bigger than the cap waits for a person.

type FollowUpAgent = 'receipt_chase' | 'docchase' | 'bookings' | 'quotes' | 'stale_deal' | 'chase';
type FollowUp = {
  agent: FollowUpAgent; on: boolean; daily_cap: number | null; duty_on: boolean;
  responsible: string | null; done_today: number; held: string | null;
};

const DEFAULT_CAP = 20;
const MAX_CAP = 200;

const GROUPS: { title: string; line: string; agents: FollowUpAgent[] }[] = [
  { title: 'Reminders to your team', line: 'Adds a to-do for the person who has to act. Nothing leaves the company.', agents: ['receipt_chase', 'docchase', 'bookings'] },
  { title: 'Follow-ups to customers', line: 'Emails the customer from your messaging hub, after checking the quote or deal is still open and quiet.', agents: ['quotes', 'stale_deal'] },
  { title: 'Supplier chasing', line: 'Emails the supplier about a late or at-risk order, once every few days at most.', agents: ['chase'] }
];

const TEXT: Record<FollowUpAgent, { name: string; does: string }> = {
  receipt_chase: { name: 'Missing receipts', does: 'Asks the card holder for the receipt.' },
  docchase: { name: 'Unsigned documents', does: 'Reminds the person whose signature is missing.' },
  bookings: { name: 'Booking follow-ups', does: 'Reminds the team about bookings that need a call or confirmation.' },
  quotes: { name: 'Cold quotes', does: 'Follows up sent quotes with no answer; draft quotes become a to-do to send.' },
  stale_deal: { name: 'Quiet deals', does: 'Emails the contact and adds a to-do for the deal owner.' },
  chase: { name: 'Late deliveries', does: 'Asks the supplier for a delivery date and records the chase on the order.' }
};

export default function FollowUpSwitches() {
  const [rows, setRows] = useState<FollowUp[] | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(() => {
    setError('');
    return rpc<FollowUp[]>('planning', 'follow_ups_list').then(setRows, (err: any) => setError(err?.message || 'Something went wrong'));
  }, []);
  useEffect(() => { load(); }, [load]);

  return (
    <div id="follow-ups"><Card title="Let AI staff finish follow-ups" aside="Owners only">
      <p className="muted small" style={{ marginTop: 0 }}>
        Switched on, the AI staff member does these each morning without waiting for you, up to the daily number you set.
        A bigger run waits for you as usual. Everything they do shows under Done for you, and payment reminders are on
        the <Link href="/dashboard/brain/agents">Agents</Link> page.
      </p>
      {error && <ErrorNotice message={error} />}
      {!rows && !error && <Skeleton height={120} />}
      {rows && (
        <div className="stack" style={{ gap: 18 }}>
          {GROUPS.map((g) => (
            <div key={g.title}>
              <strong>{g.title}</strong>
              <p className="muted small" style={{ margin: '2px 0 8px' }}>{g.line}</p>
              <div className="stack" style={{ gap: 10 }}>
                {g.agents.map((a) => {
                  const row = rows.find((r) => r.agent === a);
                  return row ? <FollowUpRow key={a} row={row} onSaved={load} /> : null;
                })}
              </div>
            </div>
          ))}
        </div>
      )}
    </Card></div>
  );
}

function FollowUpRow({ row, onSaved }: { row: FollowUp; onSaved: () => void }) {
  const [on, setOn] = useState(row.on);
  const [cap, setCap] = useState(String(row.daily_cap ?? DEFAULT_CAP));
  const busy = useSubmit();
  const text = TEXT[row.agent];
  const savedCap = String(row.daily_cap ?? DEFAULT_CAP);
  const changed = on !== row.on || (on && cap !== savedCap);

  const save = () => busy.run(async () => {
    const n = Number(cap.trim());
    if (on && (!Number.isInteger(n) || n < 1 || n > MAX_CAP)) { toast.error(`Enter a daily number from 1 to ${MAX_CAP}`); return; }
    try {
      await rpc('planning', 'save_follow_up', { p_agent: row.agent, p_on: on, p_daily_cap: on ? n : null });
      toast.success(on ? `${text.name}: done on its own, up to ${n} a day` : `${text.name}: back to preparing for a person`);
      onSaved();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  const id = `follow-${row.agent}`;
  const status = [
    row.on && row.done_today > 0 ? `${row.done_today} done today` : null,
    row.on && row.responsible ? `Responsible: ${row.responsible}` : null,
    !row.duty_on ? 'This duty is switched off, so it does nothing yet' : null,
    row.on && row.held ? row.held : null
  ].filter(Boolean).join(' · ');

  return (
    <div style={{ display: 'flex', gap: 12, alignItems: 'flex-start', flexWrap: 'wrap' }}>
      <label style={{ display: 'flex', gap: 8, alignItems: 'center', minWidth: 180 }}>
        <input type="checkbox" checked={on} disabled={!row.duty_on && !row.on} onChange={(e) => setOn(e.target.checked)} />
        <strong>{text.name}</strong>
      </label>
      <span className="muted small" style={{ flex: '1 1 260px' }}>
        {text.does}{status && <><br />{status}</>}
      </span>
      <span style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
        <label htmlFor={id} className="small">Up to</label>
        <input id={id} inputMode="numeric" style={{ width: 70 }} value={cap} disabled={!on} onChange={(e) => setCap(e.target.value)} />
        <span className="muted small">a day</span>
        <button className="small" disabled={busy.busy || !changed} onClick={save}>Save</button>
      </span>
    </div>
  );
}

import { useState } from 'react';
import { toast } from '@/components/Toast';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { errorText } from '@/components/admin/AdminKit';
import { OwnerOnly } from '@/components/admin/RoleArea';
import { ShieldCompany, WHY, limitProblem, shieldApi } from '@/lib/abuseShield';
import { lifecycleApi } from '@/lib/companyLifecycle';
import { formatDate } from '@/lib/api';
import { num } from '@/lib/platformAdmin';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';

type Ask = { kind: 'pause' | 'limit' | 'close'; company: ShieldCompany };

export default function ShieldCompanies({ rows, onChanged }: { rows: ShieldCompany[]; onChanged: () => void }) {
  const [ask, setAsk] = useState<Ask | null>(null);
  const { busy, run } = useSubmit();
  const done = (text: string) => { setAsk(null); toast.success(text); onChanged(); };
  const allow = (c: ShieldCompany) => run(async () => {
    try { await shieldApi.allow(c.id); done(`${c.name} can send again`); } catch (err) { toast.error(errorText(err)); }
  });

  if (!rows.length) return <p className="muted">No company has sent email today, and none is being watched.</p>;
  return (
    <div className="stack">
      {rows.map((c) => (
        <article key={c.id} className={a.section} aria-label={c.name}>
          <div style={{ display: 'flex', flexWrap: 'wrap', gap: 12, alignItems: 'baseline' }}>
            <h2 style={{ margin: 0 }}>{c.name}</h2>
            {c.paused && <span className="badge rejected">{c.why ? WHY[c.why] : 'Paused'}</span>}
            {c.lifecycle === 'suspended' && <span className="badge pending">Read-only</span>}
            <span className="muted small">{c.plan === 'free' ? 'Free' : 'Paid'}, joined {formatDate(c.created_at)}</span>
          </div>
          <p style={{ margin: 0 }}>
            {num(c.sent)} of {num(c.limit)} emails sent today{c.own_limit !== null ? ' (own limit)' : ''}{c.auto > 0 ? `, plus ${num(c.auto)} order and sign-in emails` : ''}{c.held > 0 ? `, ${num(c.held)} refused` : ''}. Risk score {c.score}.
            {c.allowed_until && ` Allowed until ${formatDate(c.allowed_until)}.`}
          </p>
          {c.paused && c.why === 'admin' && c.note && <p className="muted small" style={{ margin: 0 }}>Your note: {c.note}</p>}
          {c.paused && c.why === 'name' && c.note && !c.signals.length && <p className="muted small" style={{ margin: 0 }}>{c.note}</p>}
          {c.signals.length > 0 && <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>{c.signals.map((s) => <li key={s.text}>{s.text} (+{s.points})</li>)}</ul>}
          <div style={{ display: 'flex', flexWrap: 'wrap', gap: 8 }}>
            {c.paused && <button type="button" className="primary" disabled={busy} onClick={() => allow(c)}>Allow</button>}
            {!c.paused && <button type="button" disabled={busy} onClick={() => setAsk({ kind: 'pause', company: c })}>Pause email</button>}
            <button type="button" disabled={busy} onClick={() => setAsk({ kind: 'limit', company: c })}>Change limit</button>
            <OwnerOnly>{c.lifecycle !== 'suspended' && <button type="button" className="danger" disabled={busy} onClick={() => setAsk({ kind: 'close', company: c })}>Close</button>}</OwnerOnly>
          </div>
        </article>
      ))}
      {ask && <AskDialog ask={ask} onDone={done} onClose={() => setAsk(null)} />}
    </div>
  );
}

function AskDialog({ ask, onDone, onClose }: { ask: Ask; onDone: (text: string) => void; onClose: () => void }) {
  const c = ask.company;
  const why = { key: 'why', label: 'Why?', required: true };
  const few = (v: Record<string, string>): Record<string, string> | null => (v.why.trim().length < 3 ? { why: 'A few words, please.' } : null);
  if (ask.kind === 'limit') return (
    <PlatformAskModal title={`Daily email limit for ${c.name}`} confirm="Save" onClose={onClose}
      fields={[{ key: 'limit', label: 'Emails a day', type: 'number', min: 0, max: 100000, initial: c.own_limit === null ? '' : String(c.own_limit), help: `Leave empty for the usual limit. Now ${num(c.limit)}.` }]}
      validate={(v) => { const p = limitProblem(v.limit); return p ? { limit: p } : null; }}
      onSubmit={async (v) => { await shieldApi.limit(c.id, v.limit.trim() ? Number(v.limit) : null); onDone('Limit saved'); }} />
  );
  if (ask.kind === 'pause') return (
    <PlatformAskModal title={`Pause email from ${c.name}`} line="Invoices, reminders and campaigns wait until you allow it again. Contracts, signing requests and messages are not sent. Its people see a note that their email is being checked." confirm="Pause email"
      fields={[why]} validate={few} onClose={onClose}
      onSubmit={async (v) => { await shieldApi.pause(c.id, v.why); onDone(`Email from ${c.name} is paused`); }} />
  );
  return (
    <PlatformAskModal title={`Close ${c.name}`} line="Its people can still see and download their data, but can’t change or send anything. Nothing is deleted. To undo this, open it again under Company lifecycle and press Allow here." confirm="Close company" danger
      fields={[why]} validate={few} onClose={onClose}
      onSubmit={async (v) => { await shieldApi.pause(c.id, v.why); await lifecycleApi.setState(c.id, 'suspended', v.why); onDone(`${c.name} is closed`); }} />
  );
}

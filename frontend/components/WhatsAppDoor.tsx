import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// WhatsApp front door (5440): staff link their phone once with a code, then run jobs by message
// ("on my way 20", "arrived", "used 2 glass cleaner", "done 3h"). Managers see who is linked and
// the last messages with what each one did. Hides itself until the migration is applied.

type LogRow = { at: string; technician: string | null; body: string; action: string; reply: string | null; ok: boolean; job: string | null; job_id: string | null };
type Door = {
  can_see_all: boolean;
  me: { technician: string; phone: string | null; linked_at: string | null } | null;
  links: { technician: string; phone: string; linked_at: string }[];
  log: LogRow[];
};

const EXAMPLES = ['jobs', 'on my way 20', 'arrived', 'used 2 glass cleaner and 3 cloths', 'done 3h, come back for the doors'];
const when = (iso: string) => new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });

export default function WhatsAppDoor() {
  const [door, setDoor] = useState<Door | null>(null);
  const [code, setCode] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => {
    rpc<Door>('field', 'wa_door').then(setDoor).catch(() => setDoor(null));
  }, []);
  useEffect(load, [load]);

  if (!door) return null;

  const makeCode = async () => {
    setBusy(true);
    try {
      const r = await rpc<{ message: string }>('field', 'wa_link_code');
      setCode(r.message);
    } catch (err: any) {
      toast.error('No code made', { detail: err.message });
    } finally { setBusy(false); }
  };
  const unlink = async () => {
    setBusy(true);
    try {
      await rpc('field', 'wa_unlink');
      toast.success('WhatsApp unlinked. Messages from that phone are ignored now.');
      setCode(null);
      load();
    } catch (err: any) {
      toast.error('Not unlinked', { detail: err.message });
    } finally { setBusy(false); }
  };
  const copy = async () => {
    if (!code) return;
    try { await navigator.clipboard.writeText(code); toast.success('Copied'); } catch { /* the code is on screen to type */ }
  };

  return (
    <section className="card stack" id="whatsapp">
      <h3 style={{ margin: 0 }}><NewTag />Run jobs from WhatsApp</h3>
      <p className="muted" style={{ margin: 0 }}>
        Send a WhatsApp to the company number and the job updates itself: time on site, parts from your van, the invoice draft.
        Messages from phones that aren’t linked are ignored.
      </p>

      {door.me ? (
        door.me.phone ? (
          <p style={{ margin: 0 }}>
            Your phone <strong>{door.me.phone}</strong> is linked. Try: {EXAMPLES.map((e) => <code key={e} style={{ marginRight: 8 }}>{e}</code>)}
            {' '}<button type="button" className="button small ghost" disabled={busy} onClick={unlink}>Unlink</button>
          </p>
        ) : code ? (
          <p style={{ margin: 0 }}>
            From your phone, send <strong style={{ fontSize: '1.2em' }}>{code}</strong> to the company WhatsApp number within 15 minutes.
            {' '}<button type="button" className="button small ghost" onClick={copy}>Copy</button>
            {' '}<button type="button" className="button small ghost" onClick={load}>I’ve sent it</button>
          </p>
        ) : (
          <p style={{ margin: 0 }}>
            <button type="button" className="button primary" disabled={busy} onClick={makeCode}>Link my WhatsApp</button>
          </p>
        )
      ) : (
        <p className="muted small" style={{ margin: 0 }}>Technicians link their own phone here. Add staff as technicians in <Link href="/dashboard/field/settings">Field settings</Link>.</p>
      )}

      {door.can_see_all && door.links.length > 0 && (
        <p className="small" style={{ margin: 0 }}>
          Linked: {door.links.map((l) => `${l.technician} (${l.phone})`).join(', ')}
        </p>
      )}

      {door.log.length > 0 && (
        <div className="table-wrap"><table>
          <thead><tr><th>When</th><th>Who</th><th>Message</th><th>What happened</th></tr></thead>
          <tbody>{door.log.slice(0, 15).map((r) => (
            <tr key={`${r.at}-${r.body}`}>
              <td className="muted small">{when(r.at)}</td>
              <td>{r.technician || '—'}</td>
              <td>{r.body}{r.job && r.job_id && <div className="small"><Link href={`/dashboard/field/jobs/${r.job_id}`}>{r.job}</Link></div>}</td>
              <td className={r.ok ? '' : 'text-danger'} style={{ whiteSpace: 'pre-line' }}>{r.reply}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
    </section>
  );
}

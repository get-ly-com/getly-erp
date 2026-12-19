import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { rpc } from '@/lib/db';

// A contact's score from the company's scoring rules (migration 8457): the same rules as leads, plus website
// visits, forms and chats. Explains every point so the number is never a mystery.

type Reason = { label: string; points: number };
type Data = { has_rules: boolean; score?: number; reasons?: Reason[]; updated_at?: string | null };

const band = (n: number) => (n >= 60 ? 'Hot' : n >= 30 ? 'Warm' : 'Cold');

export default function ContactScore({ contactId }: { contactId: string }) {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('crm', 'contact_score', { p_contact: contactId })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [contactId]);
  useEffect(() => { load(); }, [load]);

  if (error) return <ErrorNotice title="The score didn’t load" message={error} onRetry={load} />;
  if (!data) return null;
  return (
    <section className="card stack">
      <h3>Score</h3>
      {!data.has_rules ? (
        <p className="muted small">No scoring rules yet. Set them up in <Link href="/dashboard/crm/settings">CRM settings</Link>.</p>
      ) : (
        <>
          <p style={{ margin: 0 }}><strong style={{ fontSize: 28 }}>{data.score}</strong> <span className="muted">/ 100 · {band(data.score || 0)}</span></p>
          {(data.reasons || []).length === 0
            ? <p className="muted small">No points yet.</p>
            : (
              <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
                {(data.reasons || []).map((r, i) => <li key={i}>{r.label} <span className="muted">{r.points > 0 ? `+${r.points}` : r.points}</span></li>)}
              </ul>
            )}
        </>
      )}
    </section>
  );
}

import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// Setup check (accounting.setup_check, migration 1590): the company's own settings read against its country pack:
// country pack, base currency, the standard VAT/GST rate, the tax number and the name and address the country's
// invoice rules ask for, core accounts, and an industry pack. Rules only, no AI. Stays hidden if the call fails
// (for example before the migration is applied), so the setup page is unchanged until then.

type Status = 'done' | 'todo' | 'check' | 'na';
type Item = { area: string; key: string; title: string; status: Status; detail: string; link: string | null };
type Result = { country: string | null; country_name: string | null; items: Item[]; done: number; applicable: number };

const BADGE: Record<Status, [string, string]> = { todo: ['To do', 'bad'], check: ['Check', 'warn'], done: ['Done', 'good'], na: ['Not needed', ''] };
const ORDER: Status[] = ['todo', 'check', 'done', 'na'];

export default function SetupCheck({ refresh }: { refresh?: unknown }) {
  const [data, setData] = useState<Result | null>(null);
  useEffect(() => {
    let live = true;
    rpc<Result>('accounting', 'setup_check').then((d) => { if (live) setData(d); }).catch(() => { if (live) setData(null); });
    return () => { live = false; };
  }, [refresh]);

  if (!data || !Array.isArray(data.items) || !data.items.length) return null;
  const items = [...data.items].sort((a, b) => ORDER.indexOf(a.status) - ORDER.indexOf(b.status));
  const open = items.filter((i) => i.status === 'todo' || i.status === 'check').length;

  return (
    <section className="card stack" aria-label="Setup check">
      <div>
        <h2 style={{ margin: 0 }}>Setup check: {data.done} of {data.applicable} done</h2>
        <p className="muted small" style={{ margin: 0 }}>
          Your settings checked against {data.country_name ? `the ${data.country_name} pack` : 'your country pack'}, before real invoices go out.
          {open ? ` ${open} ${open === 1 ? 'thing needs' : 'things need'} a look.` : ' Nothing left to fix.'}
        </p>
      </div>
      <div className="table-wrap">
        <table>
          <tbody>
            {items.map((i) => (
              <tr key={i.key}>
                <td style={{ width: 110 }}><span className={`badge ${BADGE[i.status]?.[1] || ''}`}>{BADGE[i.status]?.[0] || i.status}</span></td>
                <td><strong>{i.title}</strong><div className="muted small">{i.detail}</div></td>
                <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}>
                  {i.link && (i.status === 'todo' || i.status === 'check') && <Link href={i.link}>{i.status === 'check' ? 'Review' : 'Fix'}</Link>}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </section>
  );
}

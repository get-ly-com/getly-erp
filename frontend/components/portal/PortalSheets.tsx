import dynamic from 'next/dynamic';
import { useState } from 'react';
import { dayText } from '@/lib/marketing';
import s from '@/styles/sheets.module.css';

// Spreadsheets the company shares with this customer (migration 8980). Read only, values only.
const SheetEditor = dynamic(() => import('@/components/sheets/SheetEditor'), { ssr: false, loading: () => <p className={s.message} role="status">Loading…</p> });

export type PortalSheet = { id: string; name: string; updated_at: string };
type Open = { id: string; name: string; updated_at: string; content: unknown };

export default function PortalSheets({ sheets, open: read, onError }: { sheets: PortalSheet[]; open: (id: string) => Promise<Omit<Open, 'id'>>; onError: (err: any) => void }) {
  const [sheet, setSheet] = useState<Open | null>(null);
  const [busy, setBusy] = useState('');
  const show = async (id: string) => {
    setBusy(id);
    try { setSheet({ id, ...(await read(id)) }); } catch (err) { onError(err); } finally { setBusy(''); }
  };
  if (sheet) {
    return (
      <section className="card stack">
        <div className="page-head"><div><h3 style={{ margin: 0 }}>{sheet.name}</h3><p className="muted">Updated {dayText(sheet.updated_at)}</p></div><button type="button" onClick={() => setSheet(null)}>All spreadsheets</button></div>
        <div className={s.portal}><SheetEditor key={sheet.id} content={sheet.content} editable={false} bare /></div>
      </section>
    );
  }
  return (
    <section className="card table-wrap"><table>
      <thead><tr><th>Name</th><th>Updated</th><th /></tr></thead>
      <tbody>{sheets.map((x) => (
        <tr key={x.id}><td><strong>{x.name}</strong></td><td>{dayText(x.updated_at)}</td>
          <td className="row-actions"><button type="button" className="small" disabled={Boolean(busy)} onClick={() => show(x.id)}>{busy === x.id ? 'Opening…' : 'Open'}</button></td></tr>
      ))}</tbody>
    </table></section>
  );
}

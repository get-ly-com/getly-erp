// The spreadsheets that belong to one record, on that record's page (migration 8980).
//   <RelatedSheets kind="invoice" id={invoice.id} name={invoice.invoice_number} />
// Shows nothing until the migration is in, or when the person can't use Documents.
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { blankContent, type LinkKind } from '@/lib/sheets';
import useSubmit from '@/lib/useSubmit';

type Data = { can_write: boolean; sheets: { id: string; name: string; updated_at: string; updated_by: string | null }[] };

export default function RelatedSheets({ kind, id, name }: { kind: LinkKind; id: string; name: string }) {
  const router = useRouter();
  const [data, setData] = useState<Data | null>(null);
  const { busy, run } = useSubmit();
  useEffect(() => {
    let live = true;
    setData(null);
    rpc<Data>('docs', 'sheet_for_record_list', { p_kind: kind, p_record: id }).then((d) => { if (live) setData(d); }, () => { /* not switched on, or no access: the rest of the page is unaffected */ });
    return () => { live = false; };
  }, [kind, id]);

  if (!data || (!data.can_write && !data.sheets.length)) return null;
  const create = () => run(async () => {
    try {
      const sheet = await rpc<string>('docs', 'sheet_create', { p_name: name.slice(0, 120) || 'Untitled spreadsheet', p_folder: null, p_content: blankContent(), p_kind: kind, p_record: id });
      await router.push(`/dashboard/docs/sheets/${sheet}`);
    } catch (err: any) { toast.error('The spreadsheet wasn’t made', { detail: err.message }); }
  });
  return (
    <section className="card">
      <div className="page-head"><h3 style={{ margin: 0 }}>Spreadsheets</h3>{data.can_write && <button type="button" className="small" disabled={busy} onClick={create}>{busy ? 'Making…' : 'New spreadsheet'}</button>}</div>
      {data.sheets.length === 0 ? <p className="muted small">Keep cost breakdowns and calculations next to this record.</p> : (
        <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 8 }}>
          {data.sheets.map((x) => <li key={x.id}><Link href={`/dashboard/docs/sheets/${x.id}`}>{x.name}</Link> <span className="muted small">Changed {new Date(x.updated_at).toLocaleDateString()}{x.updated_by ? ` by ${x.updated_by}` : ''}</span></li>)}
        </ul>
      )}
    </section>
  );
}

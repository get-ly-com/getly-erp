import { FormEvent, useCallback, useEffect, useState } from 'react';
import { StatusPill } from '@/components/AccountingKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { TextField } from '@/components/admin/FormFields';
import { AppDomain, STATUS, appDomainApi, dnsLines, domainProblem } from '@/lib/appDomain';
import useSubmit from '@/lib/useSubmit';

const TARGET = 'cname.vercel-dns.com';

// Open ErpJoy at the company's own address, like app.yourbrand.com
export default function WebAddress() {
  const [data, setData] = useState<AppDomain | null>(null);
  const [value, setValue] = useState('');
  const [problem, setProblem] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const show = (d: AppDomain) => { setData(d); setValue(d.domain || ''); setError(''); };
  const load = useCallback(() => appDomainApi.get().then(show).catch((err) => setError(err.message)), []);
  useEffect(() => { load(); }, [load]);
  const act = (fn: () => Promise<AppDomain>, done?: string) => run(async () => {
    try { show(await fn()); if (done) toast.success(done); } catch (err: any) { toast.error(err.message); }
  });
  const save = (event: FormEvent) => {
    event.preventDefault();
    const found = domainProblem(value);
    setProblem(found || '');
    if (!found) act(() => appDomainApi.save(value), 'Saved. Add the two records below next.');
  };
  const remove = async () => {
    if (await confirmDialog(`Stop using ${data?.domain}? People can still sign in at app.erpjoy.com.`, { confirmLabel: 'Stop using it' })) act(() => appDomainApi.save(''), 'Removed');
  };
  const copy = (text: string) => navigator.clipboard.writeText(text).then(() => toast.success('Copied'), () => toast.error('Couldn’t copy. Select the text and copy it.'));

  if (error && !data) return <ErrorNotice message={error} onRetry={load} />;
  if (!data) return <SkeletonTable rows={3} />;
  return (
    <div className="card stack">
      <form className="stack" onSubmit={save} noValidate style={{ maxWidth: 520 }}>
        <TextField id="web-address" label="Address" value={value} error={problem} placeholder="app.yourbrand.com" help="An address on a domain you own. It must be different from your online shop’s." onChange={setValue} />
        <div className="actions">
          <button type="submit" className={data.domain ? 'ghost' : 'primary'} disabled={busy || value.trim() === (data.domain || '')}>Save</button>
          {data.domain && <button type="button" className="ghost danger" disabled={busy} onClick={remove}>Stop using it</button>}
        </div>
      </form>
      {data.domain && data.status && (
        <>
          <div><StatusPill status={STATUS[data.status].pill} label={STATUS[data.status].label} /> {data.status === 'live' && <a href={`https://${data.domain}`}>{data.domain}</a>}</div>
          {data.detail && <p className="small" style={{ margin: 0 }}>{data.detail}</p>}
          <p className="small" style={{ margin: 0 }}>Add both records where you manage your domain, then check them here. Changes can take a few hours to show.</p>
          <div className="table-wrap"><table className="table">
            <thead><tr><th scope="col">Type</th><th scope="col">Name</th><th scope="col">Value</th></tr></thead>
            <tbody>{dnsLines(data, TARGET).map((r) => (
              <tr key={r.type}>
                <th scope="row">{r.type}</th><td><code>{r.name}</code><div className="muted small">{r.why}</div></td>
                <td><code style={{ overflowWrap: 'anywhere' }}>{r.value}</code> <button type="button" className="link" onClick={() => copy(r.value)}>Copy<span className="sr-only"> the {r.type} value</span></button></td>
              </tr>
            ))}</tbody>
          </table></div>
          <div><button type="button" className="primary" disabled={busy || value.trim() !== data.domain} onClick={() => act(appDomainApi.check)}>{busy ? 'Checking' : 'Check the records'}</button> {data.checked_at && <span className="muted small">Last checked {new Date(data.checked_at).toLocaleString()}</span>}</div>
          <p className="muted small" style={{ margin: 0 }}>Keep the TXT record. Anyone who also works in another company signs in at app.erpjoy.com. Links in emails about passwords and new accounts still open app.erpjoy.com.</p>
        </>
      )}
    </div>
  );
}

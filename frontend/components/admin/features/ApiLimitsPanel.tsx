import { FormEvent, useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { CompanyHit, PlatformLimits, featuresApi, limitFormProblems } from '@/lib/platformFeatures';
import { Banner, Section, errorText } from '@/components/admin/AdminKit';
import CompanyPicker from './CompanyPicker';

const n = (v: number | null) => (v === null ? 'standard' : v.toLocaleString('en-GB'));

// The per-company limit the API server reads, and the busiest companies in the last 24 hours, so one noisy company
// can be slowed down without touching the others. Every change is recorded.
export default function ApiLimitsPanel() {
  const [data, setData] = useState<PlatformLimits | null>(null);
  const [error, setError] = useState('');
  const [company, setCompany] = useState<CompanyHit | null>(null);
  const [perMinute, setPerMinute] = useState('');
  const [writes, setWrites] = useState('');
  const [note, setNote] = useState('');
  const [problems, setProblems] = useState<Record<string, string>>({});
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => {
    setError('');
    return featuresApi.limits().then(setData).catch((err) => setError(errorText(err)));
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = async (event: FormEvent) => {
    event.preventDefault();
    if (!company) return;
    const p = limitFormProblems(perMinute, writes);
    setProblems(p || {});
    if (p) return;
    setBusy(true);
    setError('');
    try {
      await featuresApi.setLimit(company.tenant_id, perMinute, writes, note);
      toast.success('Limit saved', { detail: `${company.company}. The calls-a-minute limit applies within about a minute.` });
      setCompany(null); setPerMinute(''); setWrites(''); setNote('');
      await load();
    } catch (err) {
      setError(errorText(err));
    } finally {
      setBusy(false);
    }
  };

  const edit = (tenant: string, name: string, pm: number | null, wpm: number | null) => {
    setCompany({ tenant_id: tenant, company: name, active: true });
    setPerMinute(pm === null ? '' : String(pm));
    setWrites(wpm === null ? '' : String(wpm));
    setProblems({});
  };

  if (error && !data) return <ErrorNotice message={error} onRetry={load} />;
  if (!data) return <SkeletonTable rows={4} />;
  return (
    <div className="stack">
      <ErrorNotice message={error} onRetry={load} />
      <div className="card stack">
        <Section title="Busiest companies, last 24 hours"
          line={`From the API request log (up to 2,000 calls per key a day are logged). Standard limit: ${data.standard.per_minute} calls and ${data.standard.writes_per_minute} new records a minute per key.`}>
          {data.busiest.length === 0 ? (
            <EmptyState compact icon="integrations" title="No API calls in the last 24 hours" line="When companies use their API keys, the busiest show here." />
          ) : (
            <div className="table-wrap">
              <table className="table">
                <thead><tr><th scope="col">Company</th><th scope="col" className="num">Calls</th><th scope="col" className="num">Limit hits</th><th scope="col" className="num">Refused</th><th scope="col" className="num">Limit / min</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {data.busiest.map((b) => (
                    <tr key={b.tenant_id}>
                      <td>{b.company}</td>
                      <td className="num">{b.calls_24h.toLocaleString('en-GB')}</td>
                      <td className="num">{b.limit_hits_24h.toLocaleString('en-GB')}</td>
                      <td className="num">{b.refused_24h.toLocaleString('en-GB')}</td>
                      <td className="num">{b.per_minute.toLocaleString('en-GB')}</td>
                      <td><button type="button" className="small ghost" onClick={() => { const own = data.companies.find((c) => c.tenant_id === b.tenant_id); edit(b.tenant_id, b.company, own?.per_minute ?? null, own?.writes_per_minute ?? null); }}>Set limit</button></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </Section>
      </div>

      <div className="card stack">
        <Section title="Companies with their own limits" line="Empty means the standard limit. Monthly free allowances are shown here but cannot be changed on this page.">
          {data.companies.length === 0 ? (
            <EmptyState compact icon="settings" title="Every company uses the standard limits" line="Set a limit below to slow down a noisy company or raise it for a partner." />
          ) : (
            <div className="table-wrap">
              <table className="table">
                <thead><tr><th scope="col">Company</th><th scope="col" className="num">Calls / min</th><th scope="col" className="num">New records / min</th><th scope="col">Monthly free allowance</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {data.companies.map((c) => (
                    <tr key={c.tenant_id}>
                      <td>{c.company}{c.note && <div className="muted small">{c.note}</div>}</td>
                      <td className="num">{n(c.per_minute)}</td>
                      <td className="num">{n(c.writes_per_minute)}</td>
                      <td className="small">{c.free_reads === null && c.free_writes === null ? 'standard' : `${n(c.free_reads)} reads, ${n(c.free_writes)} writes`}</td>
                      <td><button type="button" className="small ghost" onClick={() => edit(c.tenant_id, c.company, c.per_minute, c.writes_per_minute)}>Change</button></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </Section>
        <form className="stack" style={{ gap: 6, maxWidth: 520 }} onSubmit={save} noValidate>
          <CompanyPicker id="limit-company" label="Set a company limit" value={company} onPick={setCompany} />
          {company && (
            <>
              <label htmlFor="limit-perMinute">Calls a minute per key <span className="muted">(empty = standard)</span>
                <input id="limit-perMinute" inputMode="numeric" value={perMinute} aria-invalid={problems.perMinute ? true : undefined} onChange={(e) => setPerMinute(e.target.value)} />
                {problems.perMinute && <span className="small" style={{ color: 'var(--danger)' }}>{problems.perMinute}</span>}
              </label>
              <label htmlFor="limit-writesPerMinute">New records a minute per key <span className="muted">(empty = standard)</span>
                <input id="limit-writesPerMinute" inputMode="numeric" value={writes} aria-invalid={problems.writesPerMinute ? true : undefined} onChange={(e) => setWrites(e.target.value)} />
                {problems.writesPerMinute && <span className="small" style={{ color: 'var(--danger)' }}>{problems.writesPerMinute}</span>}
              </label>
              <label htmlFor="limit-note">Note <span className="muted">(optional)</span>
                <input id="limit-note" maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} />
              </label>
              <div><button type="submit" className="small primary" disabled={busy}>Save limit</button></div>
            </>
          )}
        </form>
        <Banner>Only the calls-a-minute limit takes effect today. The API server still holds every key to 20 new records a minute, whatever is saved here.</Banner>
      </div>
    </div>
  );
}

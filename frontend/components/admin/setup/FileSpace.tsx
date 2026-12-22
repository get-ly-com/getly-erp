import { useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import CompanyPicker from '@/components/admin/features/CompanyPicker';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { formatDate } from '@/lib/api';
import { SpacePlans, companiesApi, spaceProblem } from '@/lib/platformCompanies';
import type { CompanyHit } from '@/lib/platformFeatures';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';
import { Section } from '../AdminKit';

const planName = (plan: string) => plan.charAt(0).toUpperCase() + plan.slice(1);

// How much file space each plan gives, and companies with a limit of their own
export default function FileSpace() {
  const [data, setData] = useState<SpacePlans | null>(null);
  const [error, setError] = useState('');
  const [plan, setPlan] = useState<{ plan: string; gb: number } | null>(null);
  const [company, setCompany] = useState<{ id: string; name: string; gb: string; reason: string } | null>(null);
  const [picked, setPicked] = useState<CompanyHit | null>(null);
  const load = useCallback(() => companiesApi.space().then((r) => { setData(r); setError(''); }).catch((err) => setError(err.message)), []);
  useEffect(() => { load(); }, [load]);
  const { busy, run } = useSubmit();
  const act = (fn: () => Promise<unknown>, done: string) => run(async () => {
    try { await fn(); toast.success(done); await load(); } catch (err: any) { toast.error(err.message); }
  });
  const checkSize = (v: Record<string, string>) => { const problem = spaceProblem(v.gb); return problem ? { gb: problem } : null; };

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!data) return <SkeletonTable rows={4} />;
  return (
    <div className="card stack">
      <Section title="File space by plan" line="How much each company on the plan can store in Documents. One file can be up to 20 MB.">
        {data.plans.map((p) => (
          <div key={p.plan} className={a.rule}>
            <strong>{planName(p.plan)}</strong><span>{p.gb} GB</span>
            <button type="button" className="small ghost" disabled={busy} onClick={() => setPlan(p)}>Change<span className="sr-only"> the {p.plan} plan</span></button>
          </div>
        ))}
      </Section>
      <Section title="Companies with their own limit" line="This replaces the plan’s limit for one company.">
        {data.companies.length === 0 && <p className="muted small" style={{ margin: 0 }}>None. Every company follows its plan.</p>}
        {data.companies.map((c) => (
          <div key={c.id} className={a.rule}>
            <strong>{c.name}</strong><span>{c.gb} GB</span><span className="muted small">{c.reason} · {formatDate(c.set_at)}</span>
            <button type="button" className="small ghost" disabled={busy} onClick={() => setCompany({ ...c, gb: String(c.gb) })}>Change<span className="sr-only"> {c.name}</span></button>
            <button type="button" className="small ghost" disabled={busy} onClick={() => act(() => companiesApi.saveCompanySpace(c.id, null, ''), `${c.name} follows its plan again`)}>Use the plan’s limit<span className="sr-only"> for {c.name}</span></button>
          </div>
        ))}
        <CompanyPicker id="space-company" label="Give a company its own limit" value={picked} onPick={setPicked} />
        {picked && <div><button type="button" className="small primary" onClick={() => setCompany({ id: picked.tenant_id, name: picked.company, gb: '', reason: '' })}>Set a limit</button></div>}
      </Section>
      {plan && (
        <PlatformAskModal title={`File space on the ${plan.plan} plan`} line="Files already stored stay, even when the new limit is lower. New uploads stop until there is room." confirm="Save"
          fields={[{ key: 'gb', label: 'Size in GB', type: 'number', min: 0, initial: String(plan.gb), required: true }]} validate={checkSize}
          onSubmit={async (v) => { await companiesApi.savePlanSpace(plan.plan, Number(v.gb)); setPlan(null); toast.success('Plan changed'); await load(); }} onClose={() => setPlan(null)} />
      )}
      {company && (
        <PlatformAskModal title={`File space for ${company.name}`} confirm="Save"
          fields={[{ key: 'gb', label: 'Size in GB', type: 'number', min: 0, initial: company.gb, required: true }, { key: 'reason', label: 'Reason', initial: company.reason, required: true }]} validate={checkSize}
          onSubmit={async (v) => { await companiesApi.saveCompanySpace(company.id, Number(v.gb), v.reason); setCompany(null); setPicked(null); toast.success(`Limit set for ${company.name}`); await load(); }} onClose={() => setCompany(null)} />
      )}
    </div>
  );
}

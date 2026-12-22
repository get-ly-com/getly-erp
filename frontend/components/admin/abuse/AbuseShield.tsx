import { useCallback, useEffect, useRef, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { EnvTabs, Kpi, Tabs, errorText } from '@/components/admin/AdminKit';
import ShieldCompanies from '@/components/admin/abuse/ShieldCompanies';
import ShieldRules from '@/components/admin/abuse/ShieldRules';
import useTab from '@/components/admin/useTab';
import { Shield, shieldApi } from '@/lib/abuseShield';
import { Env, num } from '@/lib/platformAdmin';
import a from '@/styles/access.module.css';

const TABS = [['companies', 'Companies'], ['rules', 'Rules']] as const;
type Tab = typeof TABS[number][0];
const KEYS: Tab[] = ['companies', 'rules'];

export default function AbuseShield() {
  const [tab, setTab] = useTab<Tab>(KEYS);
  const [env, setEnv] = useState<Env>('live');
  const [data, setData] = useState<Shield | null>(null);
  const [error, setError] = useState('');
  const latest = useRef(0);

  const load = useCallback(async () => {
    const mine = ++latest.current;   // a slow answer for the other list must not replace this one
    setError('');
    try {
      const next = await shieldApi.load(env);
      if (mine === latest.current) setData(next);
    } catch (err) { if (mine === latest.current) setError(errorText(err)); }
  }, [env]);
  useEffect(() => { setData(null); load(); }, [load]);

  const waiting = data?.totals.paused || 0;
  return (
    <div className="stack">
      <Tabs label="Abuse Shield sections" tabs={TABS} value={tab} onChange={setTab} />
      {tab === 'companies' && <EnvTabs env={env} onChange={setEnv} />}
      {error && <ErrorNotice title="We couldn’t load the Abuse Shield" message={error} onRetry={load} />}
      {!data && !error && <SkeletonTable rows={4} />}
      {data && tab === 'companies' && (
        <>
          <div className={a.kpis}>
            <Kpi value={num(waiting)} label="Companies paused" bad={waiting > 0} />
            <Kpi value={num(data.totals.sent)} label="Emails sent today" />
            <Kpi value={num(data.totals.held)} label="Emails refused today" hint="Contracts, signing requests and messages. Queued emails wait and are not in this number" />
          </div>
          <ShieldCompanies rows={data.companies} onChanged={load} />
        </>
      )}
      {data && tab === 'rules' && <ShieldRules settings={data.settings} onSaved={load} />}
    </div>
  );
}

import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import IntegrationsNav, { IntegrationsLoading, OnlyManagers, dateTime } from '@/components/IntegrationsNav';
import { integrationsRpc } from '@/lib/companyRpc';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';

export default function RateLimits() {
  return <AppShell><RateLimitsApp /></AppShell>;
}

type View = {
  effective_per_minute: number;
  default_per_minute: number;
  platform_override: number | null;
  self_service_value: number | null;
  min_allowed: number;
  max_allowed: number;
  can_change: boolean;
  locked_by_platform: boolean;
};

function RateLimitsApp() {
  const [view, setView] = useState<View | null>(null);
  const [hits, setHits] = useState<{ days: number; hits: number; last_hit_at: string | null } | null>(null);
  const [value, setValue] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [v, h] = await Promise.all([
        integrationsRpc<View>('api_rate_limit_view'),
        integrationsRpc('api_rate_limit_hits_recent', { p_days: 7 })
      ]);
      setView(v);
      setHits(h);
      setValue(String(v.self_service_value ?? v.default_per_minute));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const next = Number(value);
        await integrationsRpc('api_rate_limit_set', { p_requests_per_minute: next });
        toast.success('Rate limit updated', { detail: `New API calls are now capped at ${next} a minute.` });
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  if (!view) return <div className="stack"><IntegrationsNav /><IntegrationsLoading /></div>;

  return (
    <div className="stack">
      <IntegrationsNav />
      <div className="page-head"><div>
        <h1>Rate limits</h1>
        <p className="muted">How many API calls your keys can make each minute, and how often that limit has been hit lately.</p>
      </div></div>
      {error && <ErrorNotice message={error} onRetry={load} />}

      <div className="stats">
        <div className="card">
          <span className="stat-label muted">Current limit</span>
          <span className="stat-value">{view.effective_per_minute.toLocaleString()} <small className="muted">/ minute</small></span>
          <span className="muted small">
            {view.locked_by_platform ? 'Set by ErpJoy support for this company.' : view.self_service_value ? 'Your own setting.' : 'The default for every company.'}
          </span>
        </div>
        <div className="card">
          <span className="stat-label muted">Throttled requests, last {hits?.days ?? 7} days</span>
          <span className="stat-value">{(hits?.hits ?? 0).toLocaleString()}</span>
          <span className="muted small">{hits?.last_hit_at ? `Last one ${dateTime(hits.last_hit_at)}` : 'None recently'}</span>
        </div>
      </div>

      {!view.can_change ? (
        <OnlyManagers />
      ) : view.locked_by_platform ? (
        <div className="card">
          <p className="muted" style={{ marginBottom: 0 }}>
            ErpJoy support set a fixed limit of {view.platform_override?.toLocaleString()} requests a minute for this company. Contact
            support if you need it changed.
          </p>
        </div>
      ) : (
        <form className="card stack" onSubmit={save}>
          <label htmlFor="rpm">Requests per minute ({view.min_allowed}–{view.max_allowed})</label>
          <div className="row">
            <input
              id="rpm"
              type="number"
              min={view.min_allowed}
              max={view.max_allowed}
              value={value}
              onChange={(e) => setValue(e.target.value)}
              style={{ maxWidth: 160 }}
            />
            <button className="button primary" disabled={busy}>{busy ? 'Saving…' : 'Save limit'}</button>
          </div>
          <p className="muted small" style={{ marginBottom: 0 }}>
            The default for every company is {view.default_per_minute.toLocaleString()} a minute. Calls over the limit get a 429
            response and should be retried after a short wait.
          </p>
        </form>
      )}
    </div>
  );
}

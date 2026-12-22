import { useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { Banner, errorText } from '@/components/admin/AdminKit';
import { FlagHealth, featuresApi, healthLine, stopProblems, stopRuleLine } from '@/lib/platformFeatures';

// How a feature is doing right now, and when a gradual release switches itself off
export default function FlagStopRule({ flagKey, off }: { flagKey: string; off: boolean }) {
  const [health, setHealth] = useState<FlagHealth | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(false);
  const load = useCallback(() => featuresApi.health().then((all) => { setHealth(all[flagKey] || null); setError(''); }).catch((err) => setError(errorText(err))), [flagKey]);
  useEffect(() => { load(); }, [load]);

  const save = async (v: Record<string, string>) => {
    await featuresApi.saveStop(flagKey, v.percent.trim() ? Number(v.percent) : null, Number(v.people));
    setEditing(false);
    toast.success('Automatic stop saved');
    await load();
  };

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!health) return null;
  const last = health.stops[0];
  return (
    <>
      <strong>Errors and automatic stop</strong>
      {last && (
        <Banner tone={off ? 'warn' : 'note'}>
          {off ? 'Switched off' : 'Last switched off'} by itself on {new Date(last.at).toLocaleString()}: {last.failed} of {last.people} people had an error, in {last.companies} companies.{last.message ? ` The last one: ${last.message}` : ''}
        </Banner>
      )}
      <span>{healthLine(health)} {stopRuleLine(health)} <button type="button" className="link" onClick={() => setEditing(true)}>Change</button></span>
      {editing && (
        <PlatformAskModal title="Automatic stop" line="Only for releases to early access or a share of companies. Once everyone has a feature, it is never switched off by itself." confirm="Save"
          fields={[
            { key: 'percent', label: 'Stop when this share of people has an error (%)', type: 'number', min: 1, max: 100, initial: health.stop_percent == null ? '' : String(health.stop_percent), help: 'Leave blank to never stop by itself.' },
            { key: 'people', label: 'After at least this many people opened it', type: 'number', min: 3, max: 1000, initial: String(health.stop_people), required: true }
          ]}
          validate={(v) => stopProblems(v.percent, v.people)} onSubmit={save} onClose={() => setEditing(false)} />
      )}
    </>
  );
}

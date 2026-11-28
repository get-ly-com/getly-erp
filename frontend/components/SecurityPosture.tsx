// Security checklist (migration 1607): what the company's own data says about its security set-up, with a fix
// for each item. Read-only, rules only, owners and admins. Hides itself if the function is not there yet.
import { useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import a from '@/styles/access.module.css';

type Item = { key: string; title: string; status: 'ok' | 'warn' | 'fail' | 'info'; detail: string; fix: string; link?: string; people?: string[] };
type Posture = { checked_at: string; passed: number; counted: number; items: Item[] };

const LABEL: Record<Item['status'], string> = { fail: 'fix now', warn: 'check', info: 'note', ok: 'good' };
const ORDER: Record<Item['status'], number> = { fail: 0, warn: 1, info: 2, ok: 3 };
const OK_STYLE = { background: 'var(--good-soft)', color: 'var(--good)' };

export default function SecurityPosture() {
  const [data, setData] = useState<Posture | null>(null);
  const [hidden, setHidden] = useState(false);

  useEffect(() => {
    rpc<Posture>('public', 'security_posture').then(setData).catch(() => setHidden(true));
  }, []);

  if (hidden || !data || !Array.isArray(data.items)) return null;
  const items = [...data.items].sort((x, y) => ORDER[x.status] - ORDER[y.status]);

  return (
    <div className="card">
      <div className={a.section}>
        <h2>Security checklist</h2>
        <p className="muted">
          {data.passed} of {data.counted} checks pass. Worked out from your own members, sign-in records, API keys, policy and
          vulnerabilities as of {formatDate(data.checked_at)}. Nothing here changes a setting.
        </p>
        <div className={a.findings}>
          {items.map((item) => (
            <div key={item.key} className={a.finding}>
              <span className={`${a.sev} ${item.status === 'fail' ? a.critical : item.status === 'warn' ? a.high : item.status === 'info' ? a.low : ''}`}
                style={item.status === 'ok' ? OK_STYLE : undefined}>{LABEL[item.status]}</span>
              <strong>{item.title}</strong>
              <p>
                {item.detail}.{item.status !== 'ok' && <> {item.link ? <a href={item.link}>{item.fix}</a> : item.fix}.</>}
                {item.status !== 'ok' && item.people && item.people.length > 0 && <> People: {item.people.join(', ')}.</>}
              </p>
            </div>
          ))}
        </div>
      </div>
    </div>
  );
}

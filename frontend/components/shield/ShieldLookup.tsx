import { FormEvent, useState } from 'react';
import type { ShieldActions } from '@/components/shield/ShieldScreen';
import { formatDate } from '@/lib/api';
import { Visit, parseIp, parseSpan } from '@/lib/shield';
import { KIND_LABEL, Lookup, Rule, Scope, countryName, ruleText, shieldCall, shieldTool } from '@/lib/shieldScreen';
import useSubmit from '@/lib/useSubmit';

type Result = Lookup & { hits: number; last_at: string | null };

// Rules naming this address directly. Country, browser and website rules depend on the visit, not just the address.
function rulesOn(ip: string, rules: Rule[], asn?: number) {
  const n = parseIp(ip);
  return rules.filter((r) => {
    if (!r.active || r.expired) return false;
    if (r.kind === 'isp') return r.value === `AS${asn}`;
    const s = ['ip', 'range', 'allow'].includes(r.kind) ? parseSpan(r.value) : null;
    return !!n && !!s && s.v === n.v && n.n >= s.from && n.n <= s.to;
  });
}

export default function ShieldLookup({ scope, rules, actions, me }: { scope: Scope; rules: Rule[]; actions: ShieldActions; me: Visit | null }) {
  const [ip, setIp] = useState('');
  const [result, setResult] = useState<Result | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const look = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setError('');
      setResult(null);
      try {
        const found = await shieldTool<Lookup>(scope, { action: 'lookup', ip });
        const past = await shieldCall<{ hits: number; last_at: string | null }>(scope, 'shield_ip_history', { p_ip: found.ip });
        setResult({ ...found, ...past });
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <div className="stack">
      <form className="card stack" onSubmit={look}>
        <h2>Look up an address</h2>
        <p className="muted small" style={{ margin: 0 }}>Shows who runs it, where it is registered, and whether public lists name it. The address is sent to those public directories.</p>
        <label>Address<input required value={ip} maxLength={45} placeholder="203.0.113.7" onChange={(e) => setIp(e.target.value)} /></label>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
          <button type="submit" className="button primary look" disabled={busy || !ip.trim()}>{busy ? 'Looking…' : 'Look up'}</button>
          {me?.ip && <button type="button" className="button ghost look" onClick={() => setIp(me.ip)}>Use my address</button>}
        </div>
        {error && <p role="alert" className="error">{error}</p>}
      </form>
      {result && <Answer result={result} matches={rulesOn(result.ip, rules, result.network?.asn)} actions={actions} />}
    </div>
  );
}

function Answer({ result, matches, actions }: { result: Result; matches: Rule[]; actions: ShieldActions }) {
  const { whois, network } = result;
  const allowed = matches.some((r) => r.kind === 'allow');
  // Null means the directory didn't answer, which is not the same as "nothing there"
  const said = (value: string | null | undefined) => (whois ? value || 'Not given' : 'Didn’t answer');
  const facts: [string, string][] = [
    ['Internet provider', !network ? 'Didn’t answer' : network.asn ? `${network.holder} (AS${network.asn})` : 'Not in use on the internet'],
    ['Registered to', said(whois?.owner || whois?.name)],
    ['Registered in', said(whois?.country && countryName(whois.country))],
    ['Address block', said(whois?.range)],
    ['Registered on', said(whois?.registered && formatDate(whois.registered))],
    ['Report abuse to', said(whois?.abuse_email)],
    ['Blocked here, last 90 days', result.hits ? `${Number(result.hits).toLocaleString()} times, last ${new Date(result.last_at!).toLocaleString()}` : 'Never']
  ];
  return (
    <section className="card stack" aria-live="polite">
      <h2>{result.ip}</h2>
      <p style={{ margin: 0 }}>{matches.length === 0 ? `None of your address ${network ? 'or provider ' : ''}rules match it.${network ? '' : ' We couldn’t check your provider rules.'}`
        : `${allowed ? 'Always allowed' : 'On your block list'}: ${matches.map((r) => `${KIND_LABEL[r.kind]} ${ruleText(r.kind, r.value, r.name)}`).join('; ')}`}</p>
      <div className="table-wrap"><table><tbody>
        {facts.map(([k, v]) => <tr key={k}><th scope="row" style={{ textAlign: 'left' }}>{k}</th><td>{v}</td></tr>)}
        {result.lists.map((l) => <tr key={l.name}><th scope="row" style={{ textAlign: 'left' }}>{l.name}</th>
          <td>{l.listed === null ? 'Didn’t answer' : l.listed ? <strong style={{ color: 'var(--danger)' }}>Listed</strong> : 'Not listed'}</td></tr>)}
      </tbody></table></div>
      <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
        <button type="button" className="button primary" disabled={actions.busy} onClick={() => actions.add({ kind: 'ip', values: [result.ip] })}>Block this address</button>
        {!!network?.asn && <button type="button" className="button ghost" disabled={actions.busy} onClick={() => actions.add({ kind: 'isp', values: [`AS${network.asn}`] })}>Block this provider</button>}
        <button type="button" className="button ghost" disabled={actions.busy} onClick={() => actions.add({ kind: 'allow', values: [result.ip] })}>Always allow</button>
      </div>
    </section>
  );
}

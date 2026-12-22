// What the DNS lookups mean for a company's own address, in words the company can act on
export type Found = { proof: string; texts: string[]; cname: string[]; a: string[]; points: boolean; connected: boolean | null; note: string; target: string };

export function verdict(f: Found): { proved: boolean; points: boolean; detail: string } {
  const proved = f.texts.includes(f.proof);
  const ready = f.points && f.connected === true;
  const elsewhere = [...f.cname, ...f.a].join(', ');
  const problems = [
    !f.points && (elsewhere ? `The address points to ${elsewhere} now. Change it to a CNAME record with the value ${f.target}.` : 'The CNAME record was not found yet.'),
    !proved && (f.texts.length ? 'The TXT record has a different value. Copy it again.' : 'The TXT record was not found yet.'),
    f.points && proved && f.connected === null && 'Both records are right. ErpJoy support still has to switch on HTTPS for it.',
    f.points && proved && f.connected === false && (f.note || 'HTTPS could not be switched on. Contact ErpJoy support.')
  ].filter(Boolean);
  return { proved, points: ready, detail: problems.length ? problems.join(' ').slice(0, 300) : 'Both records are right and HTTPS is on.' };
}

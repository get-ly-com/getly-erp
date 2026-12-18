// Burndown for one sprint: points still open each day against the straight-line plan. Shown as an SVG
// with the same numbers listed in a table underneath, so nothing depends on colour alone.
type Day = { day: string; ideal: number; remaining: number | null };

export default function SprintBurndown({ days, scope }: { days: Day[]; scope: number }) {
  if (!days.length) return null;
  const w = 560, h = 200, pad = 28;
  const max = Math.max(scope, 1);
  const x = (i: number) => pad + (days.length === 1 ? 0 : (i / (days.length - 1)) * (w - pad * 2));
  const y = (v: number) => h - pad - (v / max) * (h - pad * 2);
  const line = (pick: (d: Day) => number | null) => days
    .map((d, i) => (pick(d) == null ? null : `${x(i)},${y(pick(d) as number)}`)).filter(Boolean).join(' ');
  const last = [...days].reverse().find((d) => d.remaining != null);
  return (
    <figure style={{ margin: 0 }}>
      <svg viewBox={`0 0 ${w} ${h}`} role="img" style={{ width: '100%', maxWidth: 640, height: 'auto' }}
        aria-label={`Burndown. ${last ? `${last.remaining} of ${scope} points left` : `${scope} points planned`}.`}>
        <line x1={pad} y1={h - pad} x2={w - pad} y2={h - pad} stroke="var(--border)" />
        <line x1={pad} y1={pad} x2={pad} y2={h - pad} stroke="var(--border)" />
        <text x={4} y={pad + 4} fontSize="10" fill="var(--muted)">{scope}</text>
        <text x={4} y={h - pad} fontSize="10" fill="var(--muted)">0</text>
        <polyline points={line((d) => d.ideal)} fill="none" stroke="var(--faint)" strokeDasharray="5 4" strokeWidth="2" />
        <polyline points={line((d) => d.remaining)} fill="none" stroke="var(--accent)" strokeWidth="2.5" />
      </svg>
      <figcaption className="muted" style={{ fontSize: 'var(--text-sm)' }}>
        Dashed line: the plan. Solid line: points still open{last ? ` (${last.remaining} left)` : ''}.
      </figcaption>
      <details style={{ marginTop: 6 }}>
        <summary>Show the numbers</summary>
        <table><thead><tr><th>Day</th><th>Plan</th><th>Open points</th></tr></thead>
          <tbody>{days.map((d) => <tr key={d.day}><td>{d.day}</td><td>{d.ideal}</td><td>{d.remaining ?? '—'}</td></tr>)}</tbody>
        </table>
      </details>
    </figure>
  );
}

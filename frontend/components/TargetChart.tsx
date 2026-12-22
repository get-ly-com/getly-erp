import { useState } from 'react';
import { Cell, STATUS_LABEL } from '@/lib/salesTargets';
import s from '@/styles/sales-targets.module.css';

// Paid and forecast stacked per period, with a line at the target. The readout says the same in words.
export default function TargetChart({ name, labels, cells, fmt }: { name: string; labels: string[]; cells: Cell[]; fmt: (value: number) => string }) {
  const [at, setAt] = useState<number | null>(null);
  const top = Math.max(1, ...cells.map((cell) => Math.max(cell.total, cell.target))) * 1.05;
  const height = (value: number) => `${(value / top) * 100}%`;
  const words = (cell: Cell) => `${fmt(cell.paid)} paid, ${fmt(cell.forecast)} forecast, target ${cell.target ? fmt(cell.target) : 'not set'}. ${STATUS_LABEL[cell.status]}`;
  return (
    <div className="stack" style={{ gap: 12 }}>
      <ul className={s.legend}>
        <li><span className={`${s.swatch} ${s.paid}`} aria-hidden="true" />Paid</li>
        <li><span className={`${s.swatch} ${s.forecast}`} aria-hidden="true" />Forecast (still owed)</li>
        <li><span className={s.line} aria-hidden="true" />Target</li>
      </ul>
      <p className={s.readout} aria-live="polite">{at === null ? 'Point at a bar to see its numbers.' : <><b>{labels[at]}</b>: {words(cells[at])}</>}</p>
      <div className={s.plot} role="group" aria-label={`Paid, forecast and target for ${name}`} onMouseLeave={() => setAt(null)}>
        {cells.map((cell, i) => (
          <button key={labels[i]} type="button" className={s.col} aria-label={`${labels[i]}: ${words(cell)}`} onMouseEnter={() => setAt(i)} onFocus={() => setAt(i)} onClick={() => setAt(i)}>
            <span className={s.stack}>
              <span className={s.paid} style={{ height: height(cell.paid) }} />
              <span className={s.forecast} style={{ height: height(cell.forecast) }} />
            </span>
            {cell.target > 0 && <span className={s.target} style={{ bottom: height(cell.target) }} />}
            <span className={s.label}>{labels[i]}</span>
          </button>
        ))}
      </div>
    </div>
  );
}

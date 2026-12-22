import Link from 'next/link';
import { Fragment } from 'react';
import { formatDate } from '@/lib/api';
import {
  AREA_LABEL, AskAnswer as Answer, CONFIDENCE_LABEL, KIND_LABEL, PICKED_LABEL,
  cellText, columnLabel, evidenceColumns, formatNumber, pageLink
} from '@/lib/platformAsk';
import a from '@/styles/access.module.css';
import { Banner, Kpi, Section } from '@/components/admin/AdminKit';

const MAX_ROWS = 25;

// One answer: the sentence, the numbers, how sure it is and why, the rows it came from, and links to the pages that
// show more. Nothing here changes anything.
export default function AskAnswer({ answer, question }: { answer: Answer; question?: string | null }) {
  const params = Object.entries(answer.params || {}).filter(([k, v]) => k !== 'levers' && v !== null && v !== '' && typeof v !== 'object');
  const next = answer.options.map((o) => ({ label: o.label, page: pageLink(o.link) })).filter((o) => o.page);
  return (
    <Section
      title={answer.title || answer.label}
      line={`${KIND_LABEL[answer.kind]} · ${AREA_LABEL[answer.area] || answer.area} · ${PICKED_LABEL[answer.picked_by] || answer.picked_by} · as of ${formatDate(answer.as_of)}`}>
      {question && <p className="muted small" style={{ margin: 0 }}>You asked: “{question}”</p>}
      <p style={{ margin: '4px 0 0', fontSize: '1.05em' }}>{answer.sentence}</p>

      {answer.numbers.length > 0 && (
        <div className={a.kpis}>
          {answer.numbers.map((n) => (
            <Kpi key={n.key} value={formatNumber(n)} label={n.label}
              hint={n.small ? 'Fewer than 5, so counts not a percentage' : n.kind !== 'actual' ? KIND_LABEL[n.kind] : undefined} />
          ))}
        </div>
      )}

      <Banner tone={answer.confidence.level === 'none' || answer.confidence.level === 'low' ? 'warn' : 'note'}>
        <strong>{CONFIDENCE_LABEL[answer.confidence.level]}.</strong> {answer.confidence.basis}
        {params.length > 0 && <> · {params.map(([k, v]) => `${columnLabel(k)}: ${v}`).join(', ')}</>}
      </Banner>

      {answer.evidence.map((e, i) => (
        <Fragment key={`${e.source}-${i}`}>
          <h3 className="small" style={{ margin: '12px 0 4px', display: 'flex', gap: 8, alignItems: 'center' }}>
            {e.label}
            {pageLink(e.link) && <Link className="small" href={pageLink(e.link)}>Open</Link>}
          </h3>
          {e.rows.length === 0
            ? <p className="muted small" style={{ margin: 0 }}>No rows yet. Source: {e.source}</p>
            : <EvidenceTable rows={e.rows} source={e.source} />}
        </Fragment>
      ))}

      {next.length > 0 && (
        <div className={a.row} style={{ gap: 12, flexWrap: 'wrap', marginTop: 12 }}>
          {next.map((o) => <Link key={o.page + o.label} href={o.page} className="small">{o.label}</Link>)}
        </div>
      )}
    </Section>
  );
}

function EvidenceTable({ rows, source }: { rows: Record<string, unknown>[]; source: string }) {
  const columns = evidenceColumns(rows);
  const shown = rows.slice(0, MAX_ROWS);
  return (
    <div style={{ overflowX: 'auto' }}>
      <table className="table">
        <thead><tr>{columns.map((c) => <th key={c} scope="col">{columnLabel(c)}</th>)}</tr></thead>
        <tbody>
          {shown.map((r, i) => <tr key={i}>{columns.map((c) => <td key={c}>{cellText(r[c])}</td>)}</tr>)}
        </tbody>
      </table>
      <p className="muted small" style={{ margin: '4px 0 0' }}>
        {rows.length > MAX_ROWS ? `First ${MAX_ROWS} of ${rows.length} rows. ` : ''}Source: {source}
      </p>
    </div>
  );
}

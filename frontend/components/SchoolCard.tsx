// A term's marks and attendance, shared by the staff report card and the parent link
export type Card = {
  school?: string; student?: { id: string; name: string }; classes?: string[] | null; teacher?: string | null;
  term: { id: string; name: string; starts_on: string | null; ends_on: string | null } | null;
  subjects: { name: string; max_marks: number; marks: number | null; grade: string | null; comment: string | null }[];
  total: number | null; out_of: number | null; percent: number | null; grade: string | null;
  attendance: { days: number; present: number; absent: number } | null;
  behaviour?: { merits: number; merit_points: number; incidents: number; incident_points: number } | null;
};

export default function SchoolCard({ card }: { card: Card }) {
  const att = card.attendance;
  const beh = card.behaviour;
  return (
    <div className="stack">
      {card.subjects.length === 0 ? <p className="muted">No marks entered for this term yet.</p> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Subject</th><th>Marks</th><th>Out of</th><th>Grade</th><th>Comment</th></tr></thead>
            <tbody>
              {card.subjects.map((s) => (
                <tr key={s.name}><td>{s.name}</td><td>{s.marks === null ? '—' : Number(s.marks)}</td><td>{Number(s.max_marks)}</td><td><strong>{s.grade || '—'}</strong></td><td>{s.comment || ''}</td></tr>
              ))}
              <tr><td><strong>Total</strong></td><td><strong>{card.total === null ? '—' : Number(card.total)}</strong></td><td>{card.out_of === null ? '—' : Number(card.out_of)}</td><td><strong>{card.grade || '—'}</strong></td><td>{card.percent === null ? '' : `${Number(card.percent)}%`}</td></tr>
            </tbody>
          </table>
        </div>
      )}
      {att && <p>Attendance this term: <strong>{att.present} of {att.days}</strong> days{att.days ? ` (${Math.round((100 * att.present) / att.days)}%)` : ''}{att.absent ? `, ${att.absent} absent` : ''}.</p>}
      {beh && <p>Behaviour this term: <strong>{beh.merits} {beh.merits === 1 ? 'merit' : 'merits'}</strong> ({beh.merit_points} points), {beh.incidents} {beh.incidents === 1 ? 'incident' : 'incidents'}{beh.incidents ? ` (${beh.incident_points} points)` : ''}.</p>}
    </div>
  );
}

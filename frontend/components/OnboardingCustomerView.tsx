// What a customer sees of their onboarding plan: customer-visible phases and tasks only.
// Used by the customer portal (Onboarding tab) and the public share link (/onboarding-plan/[token]).
// The database already strips internal tasks and names; this only lays out what it returns.

export type CustomerOnboarding = {
  name: string; company: string; customer: string | null; status: string; start_date: string; target_go_live: string; went_live_on: string | null;
  contact: string | null; progress: number; updated_at: string | null;
  phases: { phase: string; label: string; due_date: string | null; reached: boolean; tasks_total: number; tasks_done: number }[];
  tasks: { title: string; phase: string | null; due_date: string | null; done: boolean; done_on: string | null; yours: boolean }[];
};

const dayText = (v?: string | null) => (v ? new Date(v.length === 10 ? `${v}T00:00:00` : v).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' }) : '-');
const today = () => new Date().toISOString().slice(0, 10);

export default function OnboardingCustomerView({ plan }: { plan: CustomerOnboarding }) {
  const yours = plan.tasks.filter((t) => t.yours && !t.done);
  const live = plan.status === 'live' || plan.status === 'handed_over';
  return (
    <div className="stack">
      <section className="card">
        <h2 style={{ marginTop: 0 }}>{plan.name}</h2>
        <p className="muted" style={{ marginTop: 0 }}>
          {live ? `You went live on ${dayText(plan.went_live_on)}.` : `Started ${dayText(plan.start_date)}. Go-live planned for ${dayText(plan.target_go_live)}.`}
          {plan.contact ? ` Your onboarding contact at ${plan.company} is ${plan.contact}.` : ''}
        </p>
        <div role="meter" aria-valuenow={plan.progress} aria-valuemin={0} aria-valuemax={100} aria-label="Progress"
          style={{ height: 8, borderRadius: 4, background: 'var(--border)', overflow: 'hidden' }}>
          <div style={{ width: `${Math.min(100, Math.max(0, plan.progress))}%`, height: '100%', background: 'var(--accent)' }} />
        </div>
        <p className="muted small" style={{ marginBottom: 0 }}>{plan.progress}% done{plan.updated_at ? `, last updated ${dayText(plan.updated_at)}` : ''}</p>
      </section>

      {yours.length > 0 && (
        <section className="card">
          <h3 style={{ marginTop: 0 }}>Waiting on you</h3>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {yours.map((t, i) => (
              <li key={i}>{t.title}{t.due_date && <span className={`small ${t.due_date < today() ? 'error' : 'muted'}`}> · by {dayText(t.due_date)}</span>}</li>
            ))}
          </ul>
        </section>
      )}

      <section className="card">
        <h3 style={{ marginTop: 0 }}>Milestones</h3>
        {plan.phases.length === 0 ? <p className="muted">No milestones shared yet.</p> : (
          <div className="stack">
            {plan.phases.map((ph) => {
              const tasks = plan.tasks.filter((t) => t.phase === ph.phase);
              const done = ph.reached || (ph.tasks_total > 0 && ph.tasks_done === ph.tasks_total);
              return (
                <div key={ph.phase}>
                  <strong>{ph.label}</strong>
                  <span className="muted small"> · {done ? 'done' : ph.due_date ? `by ${dayText(ph.due_date)}` : 'to be planned'}{ph.tasks_total ? `, ${ph.tasks_done} of ${ph.tasks_total}` : ''}</span>
                  {tasks.length > 0 && (
                    <ul style={{ margin: '4px 0 0', paddingLeft: 18 }}>
                      {tasks.map((t, i) => (
                        <li key={i} className="small" style={t.done ? { textDecoration: 'line-through', color: 'var(--text-2)' } : undefined}>
                          {t.title}{t.yours ? ' (you)' : ''}{!t.done && t.due_date ? <span className="muted"> · {dayText(t.due_date)}</span> : null}
                        </li>
                      ))}
                    </ul>
                  )}
                </div>
              );
            })}
          </div>
        )}
      </section>
    </div>
  );
}

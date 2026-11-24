import AppShell from '@/components/AppShell';
import { MyWhyQuestions } from '@/components/CeoAskWhy';

// Questions for you: the owner asked why a number moved; anyone in the company answers here (migration 950)
export default function WhyQuestionsPage() {
  return (
    <AppShell>
      <div className="stack">
        <div className="page-head">
          <div>
            <h1>Questions for you</h1>
            <p className="muted">The owner saw a number move and wants to know why. A sentence from you explains it better than any report.</p>
          </div>
        </div>
        <MyWhyQuestions />
      </div>
    </AppShell>
  );
}

import { Component, ErrorInfo, ReactNode, useEffect } from 'react';
import { reportCrash } from '@/lib/errorReport';
import { reportFeature, useFeature } from '@/lib/features';

// Wrap a new screen or part of one: <Feature flag="docs.new_box">…</Feature>
// It shows only for companies that have the feature. If it crashes, the person sees a short message instead of a blank
// page, and the crash is counted; enough of them switch the feature off (migration 9050).
export default function Feature({ flag, otherwise = null, children }: { flag: string; otherwise?: ReactNode; children: ReactNode }) {
  const on = useFeature(flag);
  if (on === null) return null;
  if (!on) return <>{otherwise}</>;
  return <Watched flag={flag}>{children}</Watched>;
}

function Watched({ flag, children }: { flag: string; children: ReactNode }) {
  useEffect(() => { reportFeature(flag, false); }, [flag]);
  return <Catch flag={flag}>{children}</Catch>;
}

class Catch extends Component<{ flag: string; children: ReactNode }, { broke: boolean }> {
  state = { broke: false };
  static getDerivedStateFromError() { return { broke: true }; }
  componentDidCatch(error: Error, info: ErrorInfo) { reportFeature(this.props.flag, true, error); reportCrash(error, info.componentStack); }
  render() {
    if (!this.state.broke) return this.props.children;
    return <p role="alert" className="card" style={{ margin: 0 }}>This part isn’t working right now. We’ve been told, and nothing you saved is lost.</p>;
  }
}

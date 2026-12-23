import { Component, ErrorInfo, ReactNode } from 'react';
import { reportCrash } from '@/lib/errorReport';

// Wraps every page. If one breaks, the person sees a short message with a way on instead of a blank page, and the crash
// goes to the error inbox. Moving to another page clears it. Plain wording: this also covers shop and booking pages.
type Props = { page: string; children: ReactNode };
type State = { broke: boolean; page: string };

export default class ErrorBoundary extends Component<Props, State> {
  state: State = { broke: false, page: this.props.page };

  static getDerivedStateFromError() { return { broke: true }; }

  static getDerivedStateFromProps(props: Props, state: State) {
    return props.page === state.page ? null : { broke: false, page: props.page };
  }

  componentDidCatch(error: Error, info: ErrorInfo) { reportCrash(error, info.componentStack); }

  render() {
    if (!this.state.broke) return this.props.children;
    return (
      <main role="alert" className="card stack" style={{ maxWidth: 480, margin: '15vh auto 0' }}>
        <h1 style={{ margin: 0 }}>This page isn’t working right now</h1>
        <p style={{ margin: 0 }}>Everything you saved is safe. Load the page again. If it still doesn’t work, please try later.</p>
        <div className="form-actions">
          {this.props.page.startsWith('/dashboard') && <a className="button" href="/dashboard/today">Go to Today</a>}
          <button type="button" className="primary" onClick={() => window.location.reload()}>Load again</button>
        </div>
      </main>
    );
  }
}

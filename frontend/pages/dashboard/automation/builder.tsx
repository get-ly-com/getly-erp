import { useState, useCallback, useEffect } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { rpc } from '@/lib/db';
import { toast } from 'react-hot-toast';

interface ParsedWorkflow {
  trigger?: string;
  condition?: string;
  actions?: string[];
  confidence?: number;
  parsing_confidence?: number;
  error?: string;
}

export default function AutomationBuilderPage() {
  return <AppShell><AutomationBuilder /></AppShell>;
}

function AutomationBuilder() {
  const account = useAccount();
  const [description, setDescription] = useState('');
  const [parsedWorkflow, setParsedWorkflow] = useState<ParsedWorkflow | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const [step, setStep] = useState<'input' | 'preview' | 'test'>('input');

  const handleParse = useCallback(async () => {
    if (!description.trim()) {
      setError('Please describe your automation');
      return;
    }

    setLoading(true);
    setError('');

    try {
      // Call NL parsing RPC
      const result = await rpc<ParsedWorkflow>('automation', 'parse_nl_automation', {
        description: description.trim(),
      });

      if (result.error) {
        setError(result.error);
        setParsedWorkflow(null);
      } else {
        setParsedWorkflow(result);

        if ((result.parsing_confidence || 0) >= 0.9) {
          setStep('preview');
          toast.success('Automation parsed successfully');
        } else {
          toast.warning('Low confidence in parsing. Please review carefully.');
          setStep('preview');
        }
      }
    } catch (err: any) {
      setError(err.message || 'Failed to parse automation description');
      setParsedWorkflow(null);
    } finally {
      setLoading(false);
    }
  }, [description]);

  const handleApprove = useCallback(async () => {
    if (!parsedWorkflow) return;

    setLoading(true);
    setError('');

    try {
      const result = await rpc('automation', 'create_workflow_from_parsing', {
        description: description.trim(),
        parsed_workflow: parsedWorkflow,
      });

      toast.success('Automation saved and ready for testing');
      setStep('test');
    } catch (err: any) {
      setError(err.message || 'Failed to save automation');
    } finally {
      setLoading(false);
    }
  }, [description, parsedWorkflow]);

  const handleEdit = () => {
    setStep('input');
    setParsedWorkflow(null);
  };

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Automation Builder</h1>
          <p className="muted">Describe your automation in plain English. The system will parse it into a structured workflow.</p>
        </div>
      </div>

      {error && <ErrorNotice message={error} />}

      {step === 'input' && (
        <div className="card">
          <div className="card-body">
            <label>
              <strong>Describe your automation</strong>
              <p className="muted small">Example: "When invoice is overdue 30 days, send reminder email and assign to collections team"</p>
            </label>
            <textarea
              value={description}
              onChange={(e) => setDescription(e.target.value)}
              placeholder="When invoice is overdue 30 days, send reminder email and assign to collections team"
              rows={5}
              className="form-control"
            />
            <div className="button-group">
              <button
                onClick={handleParse}
                disabled={loading || !description.trim()}
                className="btn btn-primary"
              >
                {loading ? 'Parsing...' : 'Parse Automation'}
              </button>
            </div>
          </div>
        </div>
      )}

      {step === 'preview' && parsedWorkflow && (
        <div className="card">
          <div className="card-body">
            <h3>Parsed Automation</h3>
            <p className="muted">
              Parsing confidence: <strong>{Math.round((parsedWorkflow.parsing_confidence || 0) * 100)}%</strong>
              {(parsedWorkflow.parsing_confidence || 0) < 0.9 && ' ⚠️ Low confidence'}
            </p>

            <div className="panel">
              <div className="panel-row">
                <strong>Trigger:</strong>
                <span>{parsedWorkflow.trigger || 'Not specified'}</span>
              </div>
              <div className="panel-row">
                <strong>Condition:</strong>
                <span>{parsedWorkflow.condition || 'No conditions'}</span>
              </div>
              <div className="panel-row">
                <strong>Actions:</strong>
                <span>{parsedWorkflow.actions?.join(', ') || 'No actions'}</span>
              </div>
            </div>

            <div className="button-group">
              <button onClick={handleEdit} className="btn btn-secondary">
                Edit Description
              </button>
              <button
                onClick={handleApprove}
                disabled={loading}
                className="btn btn-primary"
              >
                {loading ? 'Saving...' : 'Approve & Continue to Test'}
              </button>
            </div>
          </div>
        </div>
      )}

      {step === 'test' && (
        <div className="card">
          <div className="card-body">
            <h3>✓ Automation Saved</h3>
            <p>Your automation has been saved. Next, let's test it with sample data.</p>
            <div className="button-group">
              <a href="/dashboard/automation/test" className="btn btn-primary">
                Go to Testing
              </a>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}

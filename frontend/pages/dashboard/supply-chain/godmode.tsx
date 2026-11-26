import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/supply-chain.module.css';

type Tab = 'orchestrate' | 'requirements' | 'decisions' | 'rules';

interface Requirement {
  id: string;
  requirement_text: string;
  status: 'pending' | 'processing' | 'optimized' | 'executed' | 'failed';
  quantity: number;
  location: string;
  esg_score_minimum: number;
  confidence_score: number;
  created_at: string;
}

interface Decision {
  id: string;
  decision_type: 'parse' | 'optimize' | 'select' | 'execute' | 'override' | 'rollback';
  reasoning: string;
  approval_status: 'pending' | 'approved' | 'rejected';
  made_by_email: string;
  created_at: string;
}

interface GlobalRule {
  id: string;
  rule_name: string;
  rule_type: string;
  rule_value: any;
  priority: number;
  is_active: boolean;
}

export default function GodmodePage() {
  return <AppShell><Godmode /></AppShell>;
}

function Godmode() {
  const account = useAccount();
  const [activeTab, setActiveTab] = useState<Tab>('orchestrate');
  const [networkId, setNetworkId] = useState<string>('');
  const [networks, setNetworks] = useState<any[]>([]);
  const [loading, setLoading] = useState(true);

  const loadNetworks = useCallback(async () => {
    try {
      const rows = await api.get('/api/supply-chain/networks');
      setNetworks(Array.isArray(rows) ? rows : []);
      if (Array.isArray(rows) && rows.length > 0) {
        setNetworkId(rows[0].id);
      }
    } catch (err: any) {
      toast({ type: 'error', message: 'Failed to load networks' });
      setNetworks([]);
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    loadNetworks();
  }, [loadNetworks]);

  if (loading) return <Skeleton />;

  if (!networks.length) {
    return (
      <div className={s.container}>
        <div className={s.empty}>
          <Icon name="AlertCircle" />
          <h3>No Supply Chain Networks</h3>
          <p>Create a supply chain network first to use God-Mode orchestration.</p>
        </div>
      </div>
    );
  }

  return (
    <div className={s.container}>
      <div className={s.header}>
        <h1>Supply Chain God-Mode Assistant</h1>
        <p>Conversational AI orchestration for supply chain optimization</p>
      </div>

      <div className={s.networkSelect}>
        <label>Select Network</label>
        <select value={networkId} onChange={(e) => setNetworkId(e.target.value)}>
          {networks.map((n) => (
            <option key={n.id} value={n.id}>
              {n.name}
            </option>
          ))}
        </select>
      </div>

      <Segmented
        options={[
          { key: 'orchestrate', label: 'Orchestrate' },
          { key: 'requirements', label: 'Requirements' },
          { key: 'decisions', label: 'Decisions' },
          { key: 'rules', label: 'Global Rules' }
        ]}
        active={activeTab}
        onChange={(key) => setActiveTab(key as Tab)}
      />

      {activeTab === 'orchestrate' && <OrchestrationPanel networkId={networkId} />}
      {activeTab === 'requirements' && <RequirementsPanel networkId={networkId} />}
      {activeTab === 'decisions' && <DecisionsPanel />}
      {activeTab === 'rules' && <RulesPanel />}
    </div>
  );
}

function OrchestrationPanel({ networkId }: { networkId: string }) {
  const [input, setInput] = useState('');
  const [parsed, setParsed] = useState<any>(null);
  const [optimization, setOptimization] = useState<any>(null);
  const [currentStep, setCurrentStep] = useState<'input' | 'parsing' | 'optimizing' | 'ready'>('input');
  const orchestrating = useSubmit();

  const handleOrchestrate = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!input.trim()) return;

    try {
      setCurrentStep('parsing');

      // Step 1: Validate requirement
      const validateRes = await api.post('/api/supply-chain/godmode/validate', {
        requirement_text: input,
        network_id: networkId
      });

      setParsed(validateRes);

      if (!validateRes.valid) {
        toast({ type: 'error', message: 'Requirement validation failed' });
        setCurrentStep('input');
        return;
      }

      setCurrentStep('optimizing');

      // Step 2: Orchestrate
      const orchestrateRes = await api.post('/api/supply-chain/godmode/orchestrate', {
        network_id: networkId,
        requirement_text: input,
        optimization_type: 'balanced'
      });

      if (!orchestrateRes.success) {
        toast({ type: 'error', message: 'Orchestration failed' });
        setCurrentStep('input');
        return;
      }

      // Step 3: Optimize
      const optimizeRes = await api.post('/api/supply-chain/godmode/optimize', {
        network_id: networkId,
        requirement_id: orchestrateRes.requirement_id,
        goal: 'balanced'
      });

      setOptimization(optimizeRes);
      setCurrentStep('ready');
      toast({ type: 'success', message: 'Supply chain orchestrated successfully' });
    } catch (err: any) {
      toast({ type: 'error', message: err?.message || 'Orchestration failed' });
      setCurrentStep('input');
    }
  };

  return (
    <div className={s.panel}>
      <div className={s.inputSection}>
        <h3>Natural Language Requirement</h3>
        <p className={s.hint}>Example: "Need 50K units, Thailand, 60 days, $12 max, ESG >80"</p>

        <form onSubmit={handleOrchestrate}>
          <textarea
            value={input}
            onChange={(e) => setInput(e.target.value)}
            placeholder="Describe your supply chain requirement..."
            disabled={currentStep !== 'input' && currentStep !== 'ready'}
            rows={4}
          />

          <button
            type="submit"
            disabled={!input.trim() || orchestrating.submitting}
          >
            {orchestrating.submitting ? 'Orchestrating...' : 'Orchestrate Supply Chain'}
          </button>
        </form>

        {currentStep !== 'input' && (
          <div className={s.progress}>
            <div className={s.step} data-active={currentStep === 'parsing' || currentStep === 'optimizing' || currentStep === 'ready'}>
              <Icon name="Check" />
              <span>Parse Requirement</span>
            </div>
            <div className={s.step} data-active={currentStep === 'optimizing' || currentStep === 'ready'}>
              <Icon name="Check" />
              <span>Optimize Network</span>
            </div>
            <div className={s.step} data-active={currentStep === 'ready'}>
              <Icon name="Check" />
              <span>Generate Plan</span>
            </div>
          </div>
        )}
      </div>

      {parsed && (
        <div className={s.parsedSection}>
          <h3>Parsed Requirements</h3>
          <div className={s.grid}>
            {parsed.parsed?.quantity && (
              <div className={s.metric}>
                <label>Quantity</label>
                <span>{(parsed.parsed.quantity / 1000).toFixed(0)}K units</span>
              </div>
            )}
            {parsed.parsed?.location && (
              <div className={s.metric}>
                <label>Location</label>
                <span>{parsed.parsed.location}</span>
              </div>
            )}
            {parsed.parsed?.lead_time_days && (
              <div className={s.metric}>
                <label>Lead Time</label>
                <span>{parsed.parsed.lead_time_days} days</span>
              </div>
            )}
            {parsed.parsed?.max_budget_per_unit && (
              <div className={s.metric}>
                <label>Max Budget</label>
                <span>${parsed.parsed.max_budget_per_unit}</span>
              </div>
            )}
            {parsed.parsed?.esg_minimum && (
              <div className={s.metric}>
                <label>ESG Minimum</label>
                <span>{parsed.parsed.esg_minimum}</span>
              </div>
            )}
            <div className={s.metric}>
              <label>Confidence</label>
              <span>{(parsed.confidence * 100).toFixed(0)}%</span>
            </div>
          </div>
        </div>
      )}

      {optimization && (
        <div className={s.optimizationSection}>
          <h3>Optimization Results</h3>

          <div className={s.solutionBox}>
            <h4>Primary Solution</h4>
            <div className={s.solutionDetails}>
              <div>
                <label>Strategy</label>
                <span>{optimization.primary_solution?.strategy}</span>
              </div>
              <div>
                <label>Total Cost</label>
                <span>${optimization.primary_solution?.total_cost?.toLocaleString()}</span>
              </div>
              <div>
                <label>Lead Time</label>
                <span>{optimization.primary_solution?.lead_time_days} days</span>
              </div>
              <div>
                <label>Quality Score</label>
                <span>{optimization.primary_solution?.quality_score}%</span>
              </div>
              <div>
                <label>ESG Score</label>
                <span>{optimization.primary_solution?.esg_score}</span>
              </div>
              <div>
                <label>Risk Score</label>
                <span>{optimization.primary_solution?.risk_score}%</span>
              </div>
            </div>
          </div>

          {optimization.alternatives && optimization.alternatives.length > 0 && (
            <div className={s.alternatives}>
              <h4>Alternative Solutions</h4>
              {optimization.alternatives.map((alt: any, idx: number) => (
                <div key={idx} className={s.altBox}>
                  <h5>{alt.strategy}</h5>
                  <div className={s.altDetails}>
                    <span>Cost: ${alt.total_cost?.toLocaleString()}</span>
                    <span>Time: {alt.lead_time_days}d</span>
                    <span>Quality: {alt.quality_score}%</span>
                    <span>ESG: {alt.esg_score}</span>
                  </div>
                </div>
              ))}
            </div>
          )}

          <button className={s.executeBtn} onClick={() => toast({ type: 'success', message: 'Plan execution started' })}>
            Execute Sourcing Plan
          </button>
        </div>
      )}
    </div>
  );
}

function RequirementsPanel({ networkId }: { networkId: string }) {
  const [requirements, setRequirements] = useState<Requirement[]>([]);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    const loadRequirements = async () => {
      try {
        const data = await api.get(`/api/supply-chain/godmode/requirements?network_id=${networkId}`);
        setRequirements(Array.isArray(data) ? data : []);
      } catch (err: any) {
        toast({ type: 'error', message: 'Failed to load requirements' });
      } finally {
        setLoading(false);
      }
    };
    loadRequirements();
  }, [networkId]);

  if (loading) return <Skeleton />;

  return (
    <div className={s.panel}>
      <h3>Stored Requirements</h3>
      {requirements.length === 0 ? (
        <p className={s.empty}>No requirements yet</p>
      ) : (
        <div className={s.table}>
          <table>
            <thead>
              <tr>
                <th>Requirement</th>
                <th>Quantity</th>
                <th>Location</th>
                <th>ESG Min</th>
                <th>Status</th>
                <th>Confidence</th>
                <th>Created</th>
              </tr>
            </thead>
            <tbody>
              {requirements.map((req) => (
                <tr key={req.id}>
                  <td>{req.requirement_text.substring(0, 60)}...</td>
                  <td>{(req.quantity / 1000).toFixed(0)}K</td>
                  <td>{req.location}</td>
                  <td>{req.esg_score_minimum}</td>
                  <td><span className={s.status} data-status={req.status}>{req.status}</span></td>
                  <td>{(req.confidence_score * 100).toFixed(0)}%</td>
                  <td>{new Date(req.created_at).toLocaleDateString()}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

function DecisionsPanel() {
  const [decisions, setDecisions] = useState<Decision[]>([]);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    const loadDecisions = async () => {
      try {
        const data = await api.get('/api/supply-chain/godmode/decisions');
        setDecisions(Array.isArray(data) ? data : []);
      } catch (err: any) {
        toast({ type: 'error', message: 'Failed to load decisions' });
      } finally {
        setLoading(false);
      }
    };
    loadDecisions();
  }, []);

  if (loading) return <Skeleton />;

  return (
    <div className={s.panel}>
      <h3>Audit Trail: Godmode Decisions</h3>
      {decisions.length === 0 ? (
        <p className={s.empty}>No decisions yet</p>
      ) : (
        <div className={s.timeline}>
          {decisions.map((decision) => (
            <div key={decision.id} className={s.timelineItem}>
              <div className={s.marker} data-type={decision.decision_type} />
              <div className={s.content}>
                <div className={s.header}>
                  <span className={s.type}>{decision.decision_type}</span>
                  <span className={s.approval} data-status={decision.approval_status}>{decision.approval_status}</span>
                  <span className={s.email}>{decision.made_by_email}</span>
                  <span className={s.time}>{new Date(decision.created_at).toLocaleString()}</span>
                </div>
                {decision.reasoning && <p className={s.reasoning}>{decision.reasoning}</p>}
              </div>
            </div>
          ))}
        </div>
      )}
    </div>
  );
}

function RulesPanel() {
  const [rules, setRules] = useState<GlobalRule[]>([]);
  const [loading, setLoading] = useState(true);
  const [newRule, setNewRule] = useState({ name: '', type: 'cost_ceiling', value: '' });

  useEffect(() => {
    const loadRules = async () => {
      try {
        const data = await api.get('/api/supply-chain/godmode/rules');
        setRules(Array.isArray(data) ? data : []);
      } catch (err: any) {
        toast({ type: 'error', message: 'Failed to load rules' });
      } finally {
        setLoading(false);
      }
    };
    loadRules();
  }, []);

  const handleAddRule = async (e: React.FormEvent) => {
    e.preventDefault();
    try {
      await api.post('/api/supply-chain/godmode/rules', {
        rule_name: newRule.name,
        rule_type: newRule.type,
        rule_value: { value: newRule.value }
      });
      toast({ type: 'success', message: 'Rule created successfully' });
      setNewRule({ name: '', type: 'cost_ceiling', value: '' });
      // Reload rules
      const data = await api.get('/api/supply-chain/godmode/rules');
      setRules(Array.isArray(data) ? data : []);
    } catch (err: any) {
      toast({ type: 'error', message: 'Failed to create rule' });
    }
  };

  if (loading) return <Skeleton />;

  return (
    <div className={s.panel}>
      <h3>Global Orchestration Rules</h3>

      <form onSubmit={handleAddRule} className={s.ruleForm}>
        <input
          type="text"
          placeholder="Rule name"
          value={newRule.name}
          onChange={(e) => setNewRule({ ...newRule, name: e.target.value })}
        />
        <select
          value={newRule.type}
          onChange={(e) => setNewRule({ ...newRule, type: e.target.value })}
        >
          <option value="cost_ceiling">Cost Ceiling</option>
          <option value="time_ceiling">Time Ceiling</option>
          <option value="esg_minimum">ESG Minimum</option>
          <option value="quality_minimum">Quality Minimum</option>
          <option value="risk_threshold">Risk Threshold</option>
        </select>
        <input
          type="text"
          placeholder="Value"
          value={newRule.value}
          onChange={(e) => setNewRule({ ...newRule, value: e.target.value })}
        />
        <button type="submit">Add Rule</button>
      </form>

      <div className={s.rulesList}>
        {rules.length === 0 ? (
          <p className={s.empty}>No global rules set</p>
        ) : (
          rules.map((rule) => (
            <div key={rule.id} className={s.ruleItem}>
              <div className={s.ruleInfo}>
                <h4>{rule.rule_name}</h4>
                <p>{rule.rule_type}: {JSON.stringify(rule.rule_value)}</p>
              </div>
              <div className={s.ruleStatus}>
                <span className={s.priority}>Priority: {rule.priority}</span>
                <span className={s.active} data-active={rule.is_active}>
                  {rule.is_active ? 'Active' : 'Inactive'}
                </span>
              </div>
            </div>
          ))
        )}
      </div>
    </div>
  );
}

import { useCallback, useEffect, useState } from 'react';
import { useRouter } from 'next/router';
import AppShell, { useAccount } from '@/components/AppShell';
import { toast } from '@/components/Toast';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import ErrorNotice from '@/components/ErrorNotice';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/supply-chain.module.css';

export default function RequestNewPage() {
  return <AppShell><RequestNew /></AppShell>;
}

type FormData = {
  code: string;
  priority: 'low' | 'medium' | 'high' | 'urgent';
  quantity_needed: number;
  unit_of_measure: string;
  delivery_target_date: string;
  budget_limit: number;
  quality_requirements: string;
  optimization_strategy: 'cost' | 'speed' | 'quality' | 'balanced';
};

function RequestNew() {
  const router = useRouter();
  const account = useAccount();
  const [networks, setNetworks] = useState<any[]>([]);
  const [selectedNetwork, setSelectedNetwork] = useState<string>('');
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [formData, setFormData] = useState<FormData>({
    code: '',
    priority: 'medium',
    quantity_needed: 100,
    unit_of_measure: 'units',
    delivery_target_date: new Date(Date.now() + 30 * 24 * 60 * 60 * 1000).toISOString().split('T')[0],
    budget_limit: 10000,
    quality_requirements: 'Standard industry compliance',
    optimization_strategy: 'balanced'
  });

  const { submit, isSubmitting } = useSubmit();

  // Load networks
  useEffect(() => {
    const loadNetworks = async () => {
      try {
        const response = await api.get('/api/supply-chain/networks');
        setNetworks(response.data || []);
        if (response.data?.[0]) {
          setSelectedNetwork(response.data[0].id);
        }
      } catch (err) {
        setError('Failed to load supply chain networks');
        console.error(err);
      } finally {
        setLoading(false);
      }
    };
    loadNetworks();
  }, []);

  const handleInputChange = useCallback((e: React.ChangeEvent<HTMLInputElement | HTMLTextAreaElement | HTMLSelectElement>) => {
    const { name, value } = e.target;
    setFormData(prev => ({
      ...prev,
      [name]: name.includes('quantity') || name.includes('budget') ? Number(value) : value
    }));
  }, []);

  const handleSubmit = useCallback(async (e: React.FormEvent) => {
    e.preventDefault();

    if (!selectedNetwork) {
      toast.error('Please select a supply chain network');
      return;
    }

    if (!formData.code.trim()) {
      toast.error('Requirement code is required');
      return;
    }

    const requirement_json = {
      code: formData.code,
      priority: formData.priority,
      quantity_needed: formData.quantity_needed,
      unit_of_measure: formData.unit_of_measure,
      delivery_target_date: formData.delivery_target_date,
      budget_limit: formData.budget_limit,
      quality_requirements: formData.quality_requirements,
      optimization_strategy: formData.optimization_strategy
    };

    await submit(async () => {
      const response = await api.post('/api/supply-chain/orchestrate', {
        network_id: selectedNetwork,
        requirement_json,
        optimization_strategy: formData.optimization_strategy
      });

      if (response.data?.job_id) {
        toast.success('Supply chain orchestration started!');
        router.push(`/dashboard/supply-chain/orchestration/${response.data.job_id}`);
      }
    });
  }, [selectedNetwork, formData, submit, router]);

  if (loading) return <Skeleton />;

  return (
    <div className={s.container}>
      <div className={s.header}>
        <h1>New Supply Chain Request</h1>
        <p>Define your requirement and auto-generate RFQs across all suppliers</p>
      </div>

      {error && <ErrorNotice message={error} />}

      <form onSubmit={handleSubmit} className={s.form}>
        {/* Network Selection */}
        <div className={s.formSection}>
          <label>Supply Chain Network *</label>
          <select
            value={selectedNetwork}
            onChange={(e) => setSelectedNetwork(e.target.value)}
            required
            className={s.input}
          >
            <option value="">Select a network...</option>
            {networks.map(net => (
              <option key={net.id} value={net.id}>
                {net.name} - {net.product_category}
              </option>
            ))}
          </select>
        </div>

        {/* Requirement Code */}
        <div className={s.formSection}>
          <label>Requirement Code *</label>
          <input
            type="text"
            name="code"
            value={formData.code}
            onChange={handleInputChange}
            placeholder="e.g., REQ-2026-001"
            required
            className={s.input}
          />
        </div>

        {/* Priority */}
        <div className={s.formRow}>
          <div className={s.formSection}>
            <label>Priority</label>
            <select
              name="priority"
              value={formData.priority}
              onChange={handleInputChange}
              className={s.input}
            >
              <option value="low">Low</option>
              <option value="medium">Medium</option>
              <option value="high">High</option>
              <option value="urgent">Urgent</option>
            </select>
          </div>

          <div className={s.formSection}>
            <label>Optimization Strategy</label>
            <select
              name="optimization_strategy"
              value={formData.optimization_strategy}
              onChange={handleInputChange}
              className={s.input}
            >
              <option value="cost">Cost Optimized</option>
              <option value="speed">Speed Optimized</option>
              <option value="quality">Quality Optimized</option>
              <option value="balanced">Balanced</option>
            </select>
          </div>
        </div>

        {/* Quantity and Unit */}
        <div className={s.formRow}>
          <div className={s.formSection}>
            <label>Quantity Needed *</label>
            <input
              type="number"
              name="quantity_needed"
              value={formData.quantity_needed}
              onChange={handleInputChange}
              min="1"
              required
              className={s.input}
            />
          </div>

          <div className={s.formSection}>
            <label>Unit of Measure</label>
            <input
              type="text"
              name="unit_of_measure"
              value={formData.unit_of_measure}
              onChange={handleInputChange}
              placeholder="e.g., units, kg, liters"
              className={s.input}
            />
          </div>
        </div>

        {/* Delivery and Budget */}
        <div className={s.formRow}>
          <div className={s.formSection}>
            <label>Target Delivery Date</label>
            <input
              type="date"
              name="delivery_target_date"
              value={formData.delivery_target_date}
              onChange={handleInputChange}
              className={s.input}
            />
          </div>

          <div className={s.formSection}>
            <label>Budget Limit</label>
            <input
              type="number"
              name="budget_limit"
              value={formData.budget_limit}
              onChange={handleInputChange}
              min="0"
              className={s.input}
            />
          </div>
        </div>

        {/* Quality Requirements */}
        <div className={s.formSection}>
          <label>Quality Requirements</label>
          <textarea
            name="quality_requirements"
            value={formData.quality_requirements}
            onChange={handleInputChange}
            rows={4}
            placeholder="Specify any quality, compliance, or certification requirements..."
            className={s.textarea}
          />
        </div>

        {/* Action Buttons */}
        <div className={s.formActions}>
          <button
            type="button"
            onClick={() => router.back()}
            className={s.buttonSecondary}
            disabled={isSubmitting}
          >
            Cancel
          </button>
          <button
            type="submit"
            className={s.buttonPrimary}
            disabled={isSubmitting}
          >
            {isSubmitting ? (
              <>
                <Icon name="spinner" size="sm" />
                Starting Orchestration...
              </>
            ) : (
              <>
                <Icon name="zap" size="sm" />
                Start Supply Chain Orchestration
              </>
            )}
          </button>
        </div>
      </form>
    </div>
  );
}

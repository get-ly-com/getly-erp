import { createClient, SupabaseClient } from '@supabase/supabase-js';

let supabaseClient: SupabaseClient | null = null;

export function initializeDatabase(): SupabaseClient {
  if (supabaseClient) return supabaseClient;

  const supabaseUrl = process.env.SUPABASE_URL;
  const supabaseKey = process.env.SUPABASE_SERVICE_KEY;

  if (!supabaseUrl || !supabaseKey) {
    throw new Error('Missing Supabase credentials');
  }

  supabaseClient = createClient(supabaseUrl, supabaseKey);
  return supabaseClient;
}

export function getDatabase(): SupabaseClient {
  if (!supabaseClient) {
    throw new Error('Database not initialized');
  }
  return supabaseClient;
}

// Autonomous services tables
export interface Recommendation {
  id: string;
  tenant_id: string;
  agent_type: 'compliance' | 'growth' | 'revenue' | 'payroll' | 'tax';
  country?: string;
  industry?: string;
  title: string;
  description: string;
  estimated_impact: number;
  estimated_impact_currency: string;
  status: 'pending' | 'approved' | 'rejected' | 'executed';
  approval_reason?: string;
  rejection_reason?: string;
  created_at: string;
  updated_at: string;
  executed_at?: string;
}

export interface AutonomousAction {
  id: string;
  tenant_id: string;
  recommendation_id: string;
  action_type: string;
  status: 'pending' | 'executing' | 'completed' | 'failed';
  error_message?: string;
  result?: Record<string, any>;
  created_at: string;
  updated_at: string;
}

export interface ComplianceDeadline {
  id: string;
  tenant_id: string;
  country: string;
  regulation: string;
  deadline_date: string;
  status: 'pending' | 'completed' | 'missed';
  priority: 'low' | 'medium' | 'high' | 'critical';
  created_at: string;
}

export interface AIModel {
  id: string;
  name: string;
  version: number;
  agent_type: 'compliance' | 'growth' | 'revenue' | 'payroll' | 'tax';
  country?: string;
  industry?: string;
  accuracy_score: number;
  training_date: string;
  status: 'active' | 'training' | 'archived';
  created_at: string;
}

export interface AuditLog {
  id: string;
  tenant_id: string;
  entity_type: string;
  entity_id: string;
  action: string;
  changes: Record<string, any>;
  user_id?: string;
  created_at: string;
}

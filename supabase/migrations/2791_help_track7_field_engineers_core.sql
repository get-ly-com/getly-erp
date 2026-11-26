-- HELP GODMODE TRACK 7: Autonomous Service Delivery Network (Migrations 2791-2805)
-- Field engineers, service playbooks, async sprint execution

CREATE SCHEMA IF NOT EXISTS help_services;

-- Field engineer profiles (like Track 2 but internal)
CREATE TABLE help_services.field_engineers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES auth.users(id),

  full_name TEXT NOT NULL,
  email TEXT NOT NULL,
  timezone TEXT NOT NULL,

  -- Expertise
  primary_industries TEXT[] DEFAULT '{}',
  certifications TEXT[] DEFAULT '{}',
  years_experience INT,

  -- Availability
  available BOOLEAN DEFAULT TRUE,
  hours_per_week INT DEFAULT 40,
  hours_booked_this_week INT DEFAULT 0,

  -- Performance
  total_sprints INT DEFAULT 0,
  average_sprint_rating DECIMAL(3,2) DEFAULT 0,
  sprint_completion_rate DECIMAL(5,2) DEFAULT 0,
  average_delivery_time_hours DECIMAL(5,2) DEFAULT 0,

  -- Compensation
  rate_per_hour DECIMAL(10,2) NOT NULL,
  earned_this_month DECIMAL(15,2) DEFAULT 0,

  status TEXT DEFAULT 'active',

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Service playbooks (what engineers can do)
CREATE TABLE help_services.service_playbooks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Playbook definition
  playbook_name TEXT NOT NULL,
  service_type TEXT NOT NULL,
  industry_code TEXT,

  -- Execution details
  estimated_hours DECIMAL(5,2) NOT NULL,
  estimated_cost USDECIMAL(10,2) NOT NULL,

  -- Steps
  execution_steps JSONB NOT NULL, -- { steps: [ { order, action, expected_duration, materials } ] }

  -- Deliverables
  deliverables TEXT[] DEFAULT '{}',
  documentation_required BOOLEAN DEFAULT TRUE,

  -- Quality assurance
  qa_checklist JSONB DEFAULT '[]',
  final_verification_steps TEXT[] DEFAULT '{}',

  -- Complexity
  difficulty_level TEXT CHECK (difficulty_level IN ('junior', 'mid', 'senior', 'expert')),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Sprint executions (booking + work)
CREATE TABLE help_services.sprint_executions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  playbook_id UUID NOT NULL REFERENCES help_services.service_playbooks(id),
  engineer_id UUID NOT NULL REFERENCES help_services.field_engineers(id),
  client_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Sprint details
  sprint_name TEXT,
  sprint_description TEXT,

  -- Scheduling
  scheduled_start TIMESTAMP WITH TIME ZONE NOT NULL,
  scheduled_end TIMESTAMP WITH TIME ZONE NOT NULL,
  actual_start TIMESTAMP WITH TIME ZONE,
  actual_end TIMESTAMP WITH TIME ZONE,

  -- Client preferences
  client_timezone TEXT,
  special_requirements TEXT,
  preferred_communication_channel TEXT,

  -- Execution mode (async = engineer works independently)
  execution_mode TEXT DEFAULT 'async' CHECK (execution_mode IN ('async', 'live_session', 'hybrid')),

  -- Status
  status TEXT DEFAULT 'scheduled' CHECK (status IN ('scheduled', 'confirmed', 'in_progress', 'completed', 'paused', 'cancelled')),
  confirmation_date TIMESTAMP WITH TIME ZONE,

  -- Payment
  total_cost DECIMAL(15,2) NOT NULL,
  engineer_earning DECIMAL(15,2) NOT NULL,
  platform_fee DECIMAL(15,2) NOT NULL,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_sprint_executions_engineer ON help_services.sprint_executions(engineer_id, scheduled_start DESC);
CREATE INDEX idx_sprint_executions_client ON help_services.sprint_executions(client_id, created_at DESC);
CREATE INDEX idx_sprint_executions_status ON help_services.sprint_executions(status);

-- Deliverables & work logs
CREATE TABLE help_services.sprint_deliverables (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sprint_id UUID NOT NULL REFERENCES help_services.sprint_executions(id) ON DELETE CASCADE,
  engineer_id UUID NOT NULL REFERENCES help_services.field_engineers(id),

  -- Deliverable
  deliverable_type TEXT NOT NULL,
  deliverable_name TEXT NOT NULL,

  -- Execution
  started_at TIMESTAMP WITH TIME ZONE,
  completed_at TIMESTAMP WITH TIME ZONE,
  hours_spent DECIMAL(5,2),

  -- Content
  deliverable_content JSONB DEFAULT '{}',
  file_attachments TEXT[] DEFAULT '{}',

  -- Status
  status TEXT DEFAULT 'in_progress' CHECK (status IN ('pending', 'in_progress', 'completed', 'needs_revision')),

  -- Client approval
  client_approval_status TEXT DEFAULT 'pending' CHECK (client_approval_status IN ('pending', 'approved', 'needs_changes', 'rejected')),
  client_approval_date TIMESTAMP WITH TIME ZONE,
  client_approval_notes TEXT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_sprint_deliverables_sprint ON help_services.sprint_deliverables(sprint_id);

-- Work sessions (real-time collaboration)
CREATE TABLE help_services.work_sessions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sprint_id UUID NOT NULL REFERENCES help_services.sprint_executions(id),

  -- Session
  session_start TIMESTAMP WITH TIME ZONE,
  session_end TIMESTAMP WITH TIME ZONE,
  duration_minutes INT,

  -- Participants
  engineer_id UUID NOT NULL REFERENCES help_services.field_engineers(id),
  client_participant_count INT DEFAULT 0,

  -- Session type
  session_type TEXT CHECK (session_type IN ('setup', 'configuration', 'training', 'troubleshooting', 'review')),

  -- Notes
  session_notes TEXT,
  actions_items TEXT[] DEFAULT '{}',

  -- Recording
  session_recorded BOOLEAN DEFAULT TRUE,
  recording_link TEXT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Sprint reviews & ratings
CREATE TABLE help_services.sprint_reviews (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sprint_id UUID NOT NULL REFERENCES help_services.sprint_executions(id),
  engineer_id UUID NOT NULL REFERENCES help_services.field_engineers(id),
  client_id UUID NOT NULL REFERENCES auth.users(id),

  -- Ratings
  overall_rating INT NOT NULL CHECK (overall_rating >= 1 AND overall_rating <= 5),
  professionalism_rating INT CHECK (professionalism_rating >= 1 AND professionalism_rating <= 5),
  communication_rating INT CHECK (communication_rating >= 1 AND communication_rating <= 5),
  deliverables_quality_rating INT CHECK (deliverables_quality_rating >= 1 AND deliverables_quality_rating <= 5),

  -- Feedback
  review_title TEXT,
  review_text TEXT,

  -- Would recommend
  would_book_again BOOLEAN DEFAULT FALSE,
  would_recommend_to_others BOOLEAN DEFAULT FALSE,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Grants
GRANT SELECT ON help_services.service_playbooks TO authenticated;
GRANT SELECT, INSERT, UPDATE ON help_services.sprint_executions TO authenticated;
GRANT SELECT, INSERT ON help_services.sprint_deliverables TO authenticated;

-- RLS Policies
ALTER TABLE help_services.sprint_executions ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users see own sprints" ON help_services.sprint_executions
  FOR SELECT USING (client_id = auth.uid());

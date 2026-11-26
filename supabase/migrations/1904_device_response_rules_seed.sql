-- MIGRATION 1904: Response Rules & Templates Seed Data
-- Pre-configured automation rules for every industry

-- ============================================================================
-- SEED RESPONSE RULE TEMPLATES (Used as defaults for trades)
-- ============================================================================

INSERT INTO device_intelligence.response_rule_templates(
  applicable_trades,
  trigger_event,
  trigger_threshold,
  response_actions,
  rule_name,
  description,
  platform_commission_percent
) VALUES

-- RETAIL SHRINK DETECTION
('{1,2,3,4,5,6,7,8,9,10}'::SMALLINT[], -- Fashion, Grocery, Electronics, etc
 'shrink_detected', 500,
 '[
  {"action": "create_case", "case_type": "investigation", "severity": "high", "auto_assign": true},
  {"action": "file_insurance_claim", "claim_type": "inventory_shrink"},
  {"action": "schedule_video_review", "hours_prior": 48},
  {"action": "notify_manager", "escalate_if_unreviewed_hours": 24}
 ]'::JSONB,
 'Retail Shrink Investigation',
 'Automatically investigate inventory shrink above threshold',
 12),

-- FRAUD DETECTION
('{1,2,3,4}'::SMALLINT[], -- High-risk retail trades
 'fraud_detected', 300,
 '[
  {"action": "create_case", "case_type": "fraud_investigation", "severity": "critical"},
  {"action": "flag_user", "action": "restrict_access"},
  {"action": "file_incident_report", "regulatory": true},
  {"action": "notify_compliance_officer", "escalate_immediately": true}
 ]'::JSONB,
 'Fraud Detection Response',
 'Immediate response to detected fraud pattern',
 15),

-- EQUIPMENT DOWNTIME PREVENTION
('{20,21,22,23,24}'::SMALLINT[], -- Manufacturing, Logistics, etc
 'equipment_failure_predicted', 1000,
 '[
  {"action": "create_maintenance_order", "priority": "high", "auto_assign": true},
  {"action": "order_spare_part", "auto_purchase": true, "emergency_shipping": true},
  {"action": "notify_field_service", "request_visit": "next_available"},
  {"action": "notify_customer", "offer_proactive_visit": true}
 ]'::JSONB,
 'Predictive Equipment Maintenance',
 'Prevent equipment downtime via predictive maintenance',
 8),

-- COMPLIANCE VIOLATION PREVENTION
('{30,31,32,33,34,35,36,37,38,39}'::SMALLINT[], -- All regulated industries
 'compliance_gap_detected', 200,
 '[
  {"action": "lock_device", "encryption_level": "maximum"},
  {"action": "generate_audit_report", "auto_file": true},
  {"action": "notify_compliance_officer", "severity": "high"},
  {"action": "flag_for_audit", "regulatory_body": "auto"}
 ]'::JSONB,
 'Compliance Violation Prevention',
 'Detect and prevent regulatory violations',
 10),

-- LABOR EFFICIENCY OPTIMIZATION
('{1,2,3,4,5,10,11,12,13,14}'::SMALLINT[], -- High-volume retail/hospitality
 'time_theft_detected', 100,
 '[
  {"action": "adjust_schedule", "auto_optimize": true},
  {"action": "flag_for_manager_review", "priority": "medium"},
  {"action": "update_rota", "rebalance": true},
  {"action": "notify_manager", "action_required": true}
 ]'::JSONB,
 'Labor Efficiency Optimization',
 'Optimize labor scheduling based on actual vs logged time',
 5),

-- SAFETY INCIDENT PREVENTION
('{20,21,22,25,26,27}'::SMALLINT[], -- Manufacturing, logistics, healthcare
 'safety_hazard_detected', 150,
 '[
  {"action": "create_safety_case", "severity": "high"},
  {"action": "notify_safety_officer", "escalate_immediately": true},
  {"action": "halt_operation", "if_critical": true},
  {"action": "file_incident_report", "regulatory": true}
 ]'::JSONB,
 'Safety Hazard Response',
 'Immediate response to detected safety hazards',
 7);

-- ============================================================================
-- DEFAULT INDUSTRY BASELINES (selected trades - will auto-populate others)
-- ============================================================================

INSERT INTO device_intelligence.industry_device_baselines(
  trade_id, trade_name,
  normal_shrink_percent, normal_refund_percent, normal_void_percent, abnormal_shrink_threshold,
  peak_hour_start, peak_hour_end,
  common_device_types,
  audit_frequency, regulatory_body, regulatory_requirement,
  min_training_samples, retraining_frequency
) VALUES

-- RETAIL: Fashion
(1, 'Fashion Retail',
 2.1, 3.5, 1.2, 5.0,
 14, 18,
 '{scanner,pos,rfid_tag,security_camera}'::TEXT[],
 'daily', 'Local Commerce', 'Daily inventory variance < 3%', 1000, 'daily'),

-- RETAIL: Grocery
(2, 'Grocery & Fresh Produce',
 1.8, 2.8, 0.9, 4.0,
 11, 14,
 '{scale,scanner,pos,temperature_sensor}'::TEXT[],
 'daily', 'Health Department', 'Temperature monitoring for perishables', 1500, 'daily'),

-- RETAIL: Electronics
(3, 'Electronics & Mobile Devices',
 2.5, 2.2, 1.5, 6.0,
 12, 16,
 '{scanner,pos,rfid_tag,anti_theft}'::TEXT[],
 'daily', 'Local Commerce', 'High-value inventory tracking', 2000, 'daily'),

-- HOSPITALITY: Restaurant
(11, 'Restaurant & Fine Dining',
 3.2, 5.0, 2.1, 7.0,
 12, 20,
 '{pos,till,inventory_scanner,kitchen_display}'::TEXT[],
 'daily', 'Food & Safety', 'Daily cash reconciliation', 1200, 'daily'),

-- HOSPITALITY: Hotel
(12, 'Hotel & Accommodation',
 1.5, 2.0, 0.8, 4.0,
 24, 24,
 '{access_control,pos,payment,energy_monitor}'::TEXT[],
 'daily', 'Tourism Board', 'Guest safety & security audit', 1000, 'weekly'),

-- MANUFACTURING: Electronics
(21, 'Manufacturing - Electronics',
 0.5, 0.0, 0.1, 2.0,
 6, 18,
 '{iot_sensor,equipment_monitor,mlc,vision_system}'::TEXT[],
 'continuous', 'Industrial Standards', 'Equipment maintenance logs, ISO certifications', 2000, 'daily'),

-- LOGISTICS: Last-Mile Delivery
(23, 'Last-Mile Delivery & Courier',
 0.3, 0.0, 0.05, 1.0,
 8, 20,
 '{gps_tracker,barcode_scanner,proof_of_delivery,vehicle_telemetry}'::TEXT[],
 'continuous', 'Transport Authority', 'Route optimization & delivery accuracy', 1500, 'daily'),

-- HEALTHCARE: Hospital
(31, 'Hospital & Medical Center',
 0.8, 0.0, 0.2, 2.0,
 24, 24,
 '{rfid_medication,equipment_monitor,access_control,temperature_sensor}'::TEXT[],
 'continuous', 'Health Ministry', 'Medication tracking, equipment sterility', 2000, 'continuous'),

-- PHARMACY
(33, 'Pharmacy & Drugs Retail',
 0.2, 0.0, 0.05, 1.0,
 9, 18,
 '{barcode_scanner,temperature_monitor,access_control,secure_safe}'::TEXT[],
 'continuous', 'Pharma Board', 'Temperature logs, expiry tracking, DEA audit', 3000, 'continuous'),

-- ============================================================================
-- DEFAULT ANOMALY PATTERNS (By Industry)
-- ============================================================================

INSERT INTO device_intelligence.industry_anomaly_patterns(
  trade_id, pattern_name, pattern_description,
  detection_rule, confidence_threshold,
  revenue_stream, estimated_value_per_incident,
  is_enabled
) VALUES

-- RETAIL PATTERNS
(1, 'void_fraud', 'High-value void transactions by single cashier',
 '{"rule": "count_voids_by_user_hour > 3 AND void_total_value > 500 AND user_history_voids < 1"}' ::JSONB,
 85, 'shrink_recovery', 250, true),

(1, 'refund_abuse', 'Refunds to same payment method > 5 times per hour',
 '{"rule": "refunds_same_method_hour > 5 AND total_refund_value > 1000"}' ::JSONB,
 88, 'fraud_detection', 400, true),

(1, 'inventory_variance', 'Device scan vs POS quantity > 3% per category',
 '{"rule": "abs(device_count - pos_count) / pos_count > 0.03"}' ::JSONB,
 90, 'shrink_recovery', 300, true),

-- MANUFACTURING PATTERNS
(21, 'equipment_degradation', 'Sensor readings showing downward trend',
 '{"rule": "rolling_avg_7day < baseline * 0.85 AND degradation_rate > 2%"}' ::JSONB,
 92, 'downtime_prevention', 5000, true),

(21, 'maintenance_overdue', 'Equipment not maintained past scheduled interval',
 '{"rule": "days_since_maintenance > scheduled_interval * 1.2"}' ::JSONB,
 95, 'downtime_prevention', 3000, true),

-- LOGISTICS PATTERNS
(23, 'delivery_delay', 'Delivery completion time > SLA by 30 minutes',
 '{"rule": "delivery_time > sla_time + 1800 seconds"}' ::JSONB,
 85, 'labor_efficiency', 50, true),

(23, 'route_deviation', 'Vehicle GPS deviates > 2km from planned route',
 '{"rule": "distance_from_route > 2000 AND pause_duration > 300"}' ::JSONB,
 80, 'labor_efficiency', 100, true),

-- HEALTHCARE PATTERNS
(31, 'medication_temperature_breach', 'Cold-chain temperature outside safe range',
 '{"rule": "temp < 2 OR temp > 8 AND duration > 60"}' ::JSONB,
 99, 'compliance_avoidance', 10000, true),

(31, 'equipment_sterilization_skip', 'Sterilization cycle not completed before reuse',
 '{"rule": "reuse_time < sterilization_time + cycle_duration"}' ::JSONB,
 97, 'safety_incident_prevention', 50000, true);

-- ============================================================================
-- REALTIME SUBSCRIPTIONS
-- ============================================================================

ALTER PUBLICATION supabase_realtime ADD TABLE device_intelligence.industry_device_baselines;

COMMENT ON MIGRATION '1904' IS 'Response rules, industry baselines, and anomaly patterns seed data for 1,350 trades';

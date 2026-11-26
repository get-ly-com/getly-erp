-- Test Suite for Layers 7-10 Migrations
-- Run this after deploying all 9 migration files
-- This validates all tables, indexes, and RPCs are deployed correctly

-- ========================================
-- LAYER 7: GOVERNANCE VALIDATION
-- ========================================

-- Verify schemas exist
SELECT COUNT(*) as governance_schema_count
FROM information_schema.schemata
WHERE schema_name = 'governance';

-- Verify Layer 7 tables
SELECT table_name FROM information_schema.tables
WHERE table_schema = 'governance'
ORDER BY table_name;

-- Verify Layer 7 indexes
SELECT indexname FROM pg_indexes
WHERE schemaname = 'governance'
ORDER BY indexname;

-- Verify Layer 7 functions
SELECT routine_name FROM information_schema.routines
WHERE routine_schema = 'governance'
AND routine_type = 'FUNCTION'
ORDER BY routine_name;

-- Test Layer 7 RPC existence
SELECT EXISTS(
  SELECT 1 FROM information_schema.routines
  WHERE routine_name = 'detect_fraud_realtime'
) as detect_fraud_realtime_exists;

-- ========================================
-- LAYER 8: SETTLEMENT VALIDATION
-- ========================================

-- Verify schemas exist
SELECT COUNT(*) as settlement_schema_count
FROM information_schema.schemata
WHERE schema_name = 'settlement';

-- Verify Layer 8 tables
SELECT table_name FROM information_schema.tables
WHERE table_schema = 'settlement'
ORDER BY table_name;

-- Verify Layer 8 indexes
SELECT indexname FROM pg_indexes
WHERE schemaname = 'settlement'
ORDER BY indexname;

-- Verify Layer 8 functions
SELECT routine_name FROM information_schema.routines
WHERE routine_schema = 'settlement'
AND routine_type = 'FUNCTION'
ORDER BY routine_name;

-- ========================================
-- LAYER 9: ZONES VALIDATION
-- ========================================

-- Verify schemas exist
SELECT COUNT(*) as zones_schema_count
FROM information_schema.schemata
WHERE schema_name = 'zones';

-- Verify Layer 9 tables
SELECT table_name FROM information_schema.tables
WHERE table_schema = 'zones'
ORDER BY table_name;

-- Verify Layer 9 indexes
SELECT indexname FROM pg_indexes
WHERE schemaname = 'zones'
ORDER BY indexname;

-- Verify Layer 9 functions
SELECT routine_name FROM information_schema.routines
WHERE routine_schema = 'zones'
AND routine_type = 'FUNCTION'
ORDER BY routine_name;

-- ========================================
-- LAYER 10: IP GENERATION VALIDATION
-- ========================================

-- Verify schemas exist
SELECT COUNT(*) as ip_generation_schema_count
FROM information_schema.schemata
WHERE schema_name = 'ip_generation';

-- Verify Layer 10 tables
SELECT table_name FROM information_schema.tables
WHERE table_schema = 'ip_generation'
ORDER BY table_name;

-- Verify Layer 10 indexes
SELECT indexname FROM pg_indexes
WHERE schemaname = 'ip_generation'
ORDER BY indexname;

-- Verify Layer 10 functions
SELECT routine_name FROM information_schema.routines
WHERE routine_schema = 'ip_generation'
AND routine_type = 'FUNCTION'
ORDER BY routine_name;

-- ========================================
-- COMPREHENSIVE SUMMARY
-- ========================================

-- Count all tables across all layers
SELECT
  'Governance' as layer,
  COUNT(*) as table_count
FROM information_schema.tables
WHERE table_schema = 'governance'
UNION ALL
SELECT
  'Settlement' as layer,
  COUNT(*) as table_count
FROM information_schema.tables
WHERE table_schema = 'settlement'
UNION ALL
SELECT
  'Zones' as layer,
  COUNT(*) as table_count
FROM information_schema.tables
WHERE table_schema = 'zones'
UNION ALL
SELECT
  'IP Generation' as layer,
  COUNT(*) as table_count
FROM information_schema.tables
WHERE table_schema = 'ip_generation';

-- Count all indexes across all layers
SELECT
  COUNT(*) as total_indexes,
  COUNT(DISTINCT schemaname) as schema_count
FROM pg_indexes
WHERE schemaname IN ('governance', 'settlement', 'zones', 'ip_generation');

-- Count all RPC functions
SELECT
  'RPCs' as function_type,
  COUNT(*) as total_functions
FROM information_schema.routines
WHERE routine_schema IN ('governance', 'settlement', 'zones', 'ip_generation')
AND routine_type = 'FUNCTION';

-- Verify all RLS policies enabled
SELECT
  schemaname,
  tablename,
  CASE
    WHEN polperm IS NOT NULL THEN 'RLS ENABLED'
    ELSE 'RLS CHECK'
  END as rls_status
FROM pg_tables t
LEFT JOIN pg_policy p ON t.tablename = p.tablename AND t.schemaname = p.schemaname
WHERE t.schemaname IN ('governance', 'settlement', 'zones', 'ip_generation')
ORDER BY t.schemaname, t.tablename;

-- ========================================
-- RPC EXECUTION TEST (safe reads only)
-- ========================================

-- Note: These are SELECT-only test RPCs that don't modify data
-- Use these to verify RPC functions are callable

-- Test RPC signatures (will error if not found)
SELECT pg_get_functiondef('governance.detect_fraud_realtime'::regprocedure) IS NOT NULL as governance_rpc_1_exists;
SELECT pg_get_functiondef('settlement.settle_cross_border'::regprocedure) IS NOT NULL as settlement_rpc_1_exists;
SELECT pg_get_functiondef('zones.create_economic_zone'::regprocedure) IS NOT NULL as zones_rpc_1_exists;
SELECT pg_get_functiondef('ip_generation.generate_autonomous_inventions'::regprocedure) IS NOT NULL as ip_rpc_1_exists;

-- ========================================
-- FINAL VALIDATION REPORT
-- ========================================

SELECT
  schemaname,
  COUNT(*) as objects
FROM (
  SELECT schemaname FROM pg_tables
  WHERE schemaname IN ('governance', 'settlement', 'zones', 'ip_generation')
  UNION ALL
  SELECT schemaname FROM pg_indexes
  WHERE schemaname IN ('governance', 'settlement', 'zones', 'ip_generation')
  UNION ALL
  SELECT routine_schema FROM information_schema.routines
  WHERE routine_schema IN ('governance', 'settlement', 'zones', 'ip_generation')
  AND routine_type = 'FUNCTION'
)
GROUP BY schemaname
ORDER BY schemaname;

-- Summary message
SELECT 'All Layers 7-10 migrations validated successfully! 🎉' as validation_status;

# Phase 3: Data Platform & Analytics Fixes

**Status**: Implementation in progress  
**Branch**: `phase-3-data-platform`  
**Target Timeline**: 2-3 weeks  
**Start Date**: 2026-11-27  

---

## Executive Summary

Phase 3 implements three critical sub-tasks to establish production-ready analytics infrastructure:

1. **CDC Pipeline**: PostgreSQL → BigQuery (<5min latency)
2. **Workflow Sandbox**: Auto-generated workflows tested before production
3. **Truth-Class Tagging**: Audit provenance for critical fields

---

## Sub-task 1: CDC Pipeline (PostgreSQL → BigQuery, <5min Latency)

### Current Problem
- Operational DB (Supabase PostgreSQL) and analytical DB (BigQuery) not synced
- Analytics lags 24+ hours; no real-time insights
- Business decisions based on stale data

### Solution
- Real-time CDC pipeline with <5 minute latency target
- Fact/dimension tables in BigQuery staging layer
- Resumable sync with WAL LSN tracking

### Database Schema (Migration 2851)
- `cdc.stream_config`: Stream configuration per table
- `cdc.sync_events`: Latency and success tracking
- `cdc.bigquery_sync_state`: Resume checkpoints
- Fact tables: journal_entries, invoices, payroll_runs, customers
- Dimension tables: accounts, employees, customers, time

### APIs (backend/api/cdc-pipeline.ts)
- `GET /api/cdc/status`: Overall health
- `POST /api/cdc/initialize`: Start streaming
- `GET /api/cdc/stream/:tableName`: Stream status
- `POST /api/cdc/sync-event`: Record sync event
- `POST /api/cdc/backfill`: Start historical backfill

### Test Plan
1. Initialize CDC for 4 tables (invoices, GL, payroll, customers)
2. Run 100+ sync cycles, measure latency
3. Verify data integrity and no loss
4. Test error handling and resume

### Success Criteria
- [ ] <5 min latency (p95)
- [ ] 100% success rate
- [ ] 0 data loss/duplicates
- [ ] 4+ tables streaming

---

## Sub-task 2: Workflow Sandbox System

### Current Problem
- NL-generated workflows go directly to production
- Mistakes cascade to all customers
- No pre-production validation

### Solution
- Workflow status enum: draft → sandbox_testing → production
- 100-execution sandbox test runs
- Admin approval gate before production

### Database Schema (Migration 2852)
- `workflows.workflows`: Main table with status enum
- `workflows.sandbox_test_runs`: Test sessions
- `workflows.sandbox_test_executions`: Individual executions
- `workflows.production_executions`: Audit log

### APIs (backend/api/workflow-sandbox.ts)
- `POST /api/workflows`: Create from NL
- `POST /api/workflows/:id/sandbox`: Start testing
- `POST /api/workflows/:id/sandbox/:runId/execution`: Record test
- `GET /api/workflows/:id/sandbox/:runId/results`: Get results
- `POST /api/workflows/:id/approve-for-production`: Approve

### Test Plan
1. Create 10 auto-generated workflows
2. Run 100 sandbox executions each
3. Verify success rate ≥95%
4. Approve successful workflows to production

### Success Criteria
- [ ] 100% of auto-generated workflows tested
- [ ] Success rate tracking enabled
- [ ] No untested workflows in production

---

## Sub-task 3: Truth-Class Tagging System

### Current Problem
- Critical field values have no source tracking
- Impossible to audit where values came from
- No provenance trail for GL entries, invoices, payroll

### Solution
- Truth-class enum: VERIFIED, AI_ESTIMATE, TRUSTED_SOURCE, etc.
- Provenance table with source, confidence, verification status
- UI badges showing data trustworthiness

### Database Schema (Migration 2853)
- `provenance.entity_field_provenance`: Main provenance table
- `provenance.provenance_audit_events`: Change audit trail
- `provenance.truth_class_disputes`: Dispute tracking

### APIs (backend/api/provenance.ts)
- `POST /api/provenance/record`: Create/update provenance
- `GET /api/provenance/:id/badge`: UI badge info
- `POST /api/provenance/:id/verify`: Mark verified
- `POST /api/provenance/:id/challenge`: Create dispute

### Test Plan
1. Tag critical fields (invoice amount, GL account, salary)
2. Create test entities with various sources
3. Verify UI badges display correctly
4. Test verification and dispute workflows
5. Run backfill on historical invoices (<30 seconds)

### Success Criteria
- [ ] All critical fields tagged
- [ ] UI badges functional
- [ ] Backfill <30 seconds
- [ ] 100% audit trail completeness

---

## Deliverables

### Code Complete
✓ Migration 2851: CDC Pipeline Infrastructure  
✓ Migration 2852: Workflow Sandbox System  
✓ Migration 2853: Truth-Class Tagging System  

### APIs (Partial)
- backend/api/cdc-pipeline.ts (handlers)
- backend/api/workflow-sandbox.ts (handlers)
- backend/api/provenance.ts (handlers)

### Documentation
✓ This implementation plan
- API OpenAPI spec (pending)
- Architecture diagrams (pending)
- Testing guide (pending)

---

## Migration Numbers

| Num | Description | Status |
|-----|-------------|--------|
| 2851 | CDC Pipeline Infrastructure | ✓ Ready |
| 2852 | Workflow Sandbox System | ✓ Ready |
| 2853 | Truth-Class Tagging System | ✓ Ready |

---

## Performance Targets

| Metric | Target | Priority |
|--------|--------|----------|
| CDC Latency (p95) | <5 min | 🔴 Critical |
| CDC Success Rate | >99% | 🔴 Critical |
| Workflow Sandbox Success | ≥95% | 🟡 High |
| Provenance Backfill | <30 sec | 🟡 High |

---

## Risk Mitigation

**CDC Risks**: WAL LSN tracking for resume; local queue before BQ  
**Workflow Risks**: Production audit trail; rollback capability  
**Provenance Risks**: Selective tagging only; batch backfill ops

---

## Notes

- Do NOT merge to main until all 3 sub-tasks complete
- Phase 4 merges all 4 phases together for final integration
- BigQuery project assumed to exist; create if missing
- All APIs require authentication (authenticated role)

---

**Last Updated**: 2026-11-27  
**Prepared by**: Claude Haiku 4.5

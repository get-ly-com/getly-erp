# Autonomous Services API Examples

## Setup

All requests require two headers:
```
X-API-Key: your_api_key_here
X-Tenant-ID: tenant_id_here
```

Base URL: `http://localhost:3004/api/v1`

## Health & Status

### Health Check
```bash
curl http://localhost:3004/health
```

Response:
```json
{
  "status": "ok",
  "timestamp": "2026-11-26T12:00:00.000Z",
  "service": "autonomous-services"
}
```

### Service Status
```bash
curl http://localhost:3004/status
```

## Autonomous Recommendations

### Get Pending Recommendations
```bash
curl -H "X-API-Key: key123" \
     -H "X-Tenant-ID: tenant123" \
     http://localhost:3004/api/v1/autonomous/recommendations
```

Response:
```json
{
  "count": 5,
  "recommendations": [
    {
      "id": "rec-001",
      "agent_type": "revenue",
      "title": "Price optimization for premium service",
      "description": "Current avg: $450. Recommended: $525. Could increase revenue 16.7%.",
      "estimated_impact": 15000,
      "status": "pending",
      "country": "US",
      "industry": "SaaS",
      "created_at": "2026-11-26T10:00:00.000Z"
    }
  ]
}
```

### Approve Recommendation
```bash
curl -X POST \
     -H "X-API-Key: key123" \
     -H "X-Tenant-ID: tenant123" \
     -H "Content-Type: application/json" \
     -d '{"reason": "Price increase aligns with our Q4 strategy"}' \
     http://localhost:3004/api/v1/autonomous/recommendations/rec-001/approve
```

Response:
```json
{
  "message": "Recommendation approved",
  "recommendation": {
    "id": "rec-001",
    "status": "approved",
    "approval_reason": "Price increase aligns with our Q4 strategy",
    "updated_at": "2026-11-26T12:30:00.000Z"
  }
}
```

### Reject Recommendation
```bash
curl -X POST \
     -H "X-API-Key: key123" \
     -H "X-Tenant-ID: tenant123" \
     -H "Content-Type: application/json" \
     -d '{"reason": "Market research shows price elasticity too high"}' \
     http://localhost:3004/api/v1/autonomous/recommendations/rec-001/reject
```

Response:
```json
{
  "message": "Recommendation rejected",
  "recommendation": {
    "id": "rec-001",
    "status": "rejected",
    "rejection_reason": "Market research shows price elasticity too high",
    "updated_at": "2026-11-26T12:35:00.000Z"
  }
}
```

### Get Recommendations by Agent Type
```bash
curl -H "X-API-Key: key123" \
     -H "X-Tenant-ID: tenant123" \
     http://localhost:3004/api/v1/autonomous/recommendations/agent/revenue
```

Response:
```json
{
  "agent_type": "revenue",
  "count": 12,
  "recommendations": [
    {
      "id": "rec-002",
      "title": "Implement no-show fee policy",
      "description": "No-show rate 8%. $100 fee could recover $14,400/year.",
      "estimated_impact": 14400,
      "status": "pending"
    }
  ]
}
```

### Get Action History
```bash
curl -H "X-API-Key: key123" \
     -H "X-Tenant-ID: tenant123" \
     http://localhost:3004/api/v1/autonomous/actions
```

Response:
```json
{
  "count": 8,
  "actions": [
    {
      "id": "act-001",
      "recommendation_id": "rec-001",
      "action_type": "revenue",
      "status": "completed",
      "result": {
        "status": "revenue_optimization_applied",
        "pricing_updated": true
      },
      "created_at": "2026-11-26T20:00:00.000Z",
      "updated_at": "2026-11-26T20:05:00.000Z"
    }
  ]
}
```

### Get Impact Dashboard
```bash
curl -H "X-API-Key: key123" \
     -H "X-Tenant-ID: tenant123" \
     http://localhost:3004/api/v1/autonomous/impact
```

Response:
```json
{
  "business_impact": {
    "total_revenue_generated": 125000,
    "total_cost_savings": 32000,
    "total_impact": 157000,
    "average_model_accuracy": "82.3%",
    "implemented_recommendations": 23,
    "rejected_recommendations": 5,
    "current_mrr": 250000,
    "projected_mrr": 375000,
    "mrr_increase": 125000,
    "mrr_increase_percent": "50.0%"
  }
}
```

## Compliance

### Get Upcoming Deadlines
```bash
curl -H "X-API-Key: key123" \
     -H "X-Tenant-ID: tenant123" \
     "http://localhost:3004/api/v1/compliance/deadlines?country=SA&priority=high"
```

Response:
```json
{
  "total_deadlines": 12,
  "by_country": {
    "SA": [
      {
        "id": "dl-001",
        "country": "SA",
        "regulation": "payroll_reporting",
        "deadline_date": "2026-12-15T00:00:00.000Z",
        "status": "pending",
        "priority": "high"
      }
    ]
  },
  "upcoming": [
    {
      "id": "dl-001",
      "country": "SA",
      "regulation": "payroll_reporting",
      "deadline_date": "2026-12-15T00:00:00.000Z",
      "status": "pending",
      "priority": "high"
    }
  ]
}
```

### Get Compliance Status by Country
```bash
curl -H "X-API-Key: key123" \
     -H "X-Tenant-ID: tenant123" \
     http://localhost:3004/api/v1/compliance/status/SA
```

Response:
```json
{
  "country": "SA",
  "compliance_score": "92%",
  "status": "compliant",
  "deadlines": {
    "total": 12,
    "completed": 11,
    "pending": 1,
    "missed": 0
  },
  "tax_filings": {
    "total": 4,
    "filed": 3,
    "pending": 1
  },
  "issues": {
    "count": 0,
    "critical": 0,
    "high": 0
  }
}
```

### Get Audit Trail
```bash
curl -H "X-API-Key: key123" \
     -H "X-Tenant-ID: tenant123" \
     "http://localhost:3004/api/v1/compliance/audit-trail?entity_type=recommendation&limit=50"
```

Response:
```json
{
  "total_records": 42,
  "by_date": {
    "Mon Nov 25 2026": [
      {
        "id": "log-001",
        "entity_type": "recommendation",
        "entity_id": "rec-001",
        "action": "approved",
        "changes": {
          "status": "approved",
          "approval_reason": "Strategic initiative"
        },
        "created_at": "2026-11-25T14:30:00.000Z"
      }
    ]
  },
  "recent": [
    {
      "id": "log-001",
      "entity_type": "recommendation",
      "entity_id": "rec-001",
      "action": "approved",
      "created_at": "2026-11-25T14:30:00.000Z"
    }
  ]
}
```

### Mark Deadline as Complete
```bash
curl -X POST \
     -H "X-API-Key: key123" \
     -H "X-Tenant-ID: tenant123" \
     http://localhost:3004/api/v1/compliance/deadlines/dl-001/complete
```

Response:
```json
{
  "message": "Deadline marked as complete"
}
```

### Get Compliance Report
```bash
curl -H "X-API-Key: key123" \
     -H "X-Tenant-ID: tenant123" \
     http://localhost:3004/api/v1/compliance/report/SA
```

Response:
```json
{
  "id": "rpt-001",
  "country": "SA",
  "report": {
    "country": "SA",
    "total_deadlines": 12,
    "pending_deadlines": 1,
    "completed_deadlines": 11,
    "missed_deadlines": 0,
    "tax_filings": 4,
    "generated_at": "2026-11-26T10:00:00.000Z"
  },
  "created_at": "2026-11-26T10:00:00.000Z"
}
```

## Models

### Get Model Statistics
```bash
curl -H "X-API-Key: key123" \
     -H "X-Tenant-ID: tenant123" \
     http://localhost:3004/api/v1/models/stats
```

Response:
```json
{
  "models": {
    "compliance": {
      "latestVersion": 15,
      "accuracy": 0.87,
      "lastTrained": "2026-11-26T02:30:00.000Z"
    },
    "growth": {
      "latestVersion": 12,
      "accuracy": 0.81,
      "lastTrained": "2026-11-26T02:45:00.000Z"
    },
    "revenue": {
      "latestVersion": 18,
      "accuracy": 0.84,
      "lastTrained": "2026-11-26T03:00:00.000Z"
    }
  }
}
```

## Manual Task Triggers (Testing/Debugging)

### Run Training Cycle
```bash
curl -X POST http://localhost:3004/tasks/training/run
```

Response:
```json
{
  "message": "Task training executed successfully"
}
```

### Run Recommendation Generation
```bash
curl -X POST http://localhost:3004/tasks/recommendations/run
```

### Run Action Execution
```bash
curl -X POST http://localhost:3004/tasks/execution/run
```

### Run Compliance Check
```bash
curl -X POST http://localhost:3004/tasks/compliance/run
```

## PowerShell Examples

### Approve Recommendation (PowerShell)
```powershell
$headers = @{
    'X-API-Key' = 'key123'
    'X-Tenant-ID' = 'tenant123'
    'Content-Type' = 'application/json'
}

$body = @{
    reason = 'Approved by finance team'
} | ConvertTo-Json

Invoke-WebRequest -Uri 'http://localhost:3004/api/v1/autonomous/recommendations/rec-001/approve' `
    -Method POST `
    -Headers $headers `
    -Body $body
```

### Get Impact Dashboard (PowerShell)
```powershell
$headers = @{
    'X-API-Key' = 'key123'
    'X-Tenant-ID' = 'tenant123'
}

Invoke-WebRequest -Uri 'http://localhost:3004/api/v1/autonomous/impact' `
    -Method GET `
    -Headers $headers | ConvertFrom-Json | ConvertTo-Json -Depth 10
```

## Notes

- All timestamps are in ISO 8601 format
- Impact amounts are in USD unless otherwise specified
- Accuracy scores are between 0 and 1 (multiply by 100 for percentage)
- Status values are lowercase (pending, approved, rejected, executed, completed, failed)
- Priority values: low, medium, high, critical

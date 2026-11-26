#!/bin/bash

# Getly Provisioning Service API Examples
# Set these environment variables before running:
# export API_KEY="your-provisioning-api-key"
# export BASE_URL="http://localhost:3001"

API_KEY="${PROVISIONING_API_KEY:-dev-api-key-12345}"
BASE_URL="${PROVISIONING_API_URL:-http://localhost:3001}"

echo "Using API_KEY: ${API_KEY:0:10}..."
echo "Using BASE_URL: $BASE_URL"
echo ""

# Health check
echo "=== Health Check ==="
curl -X GET "$BASE_URL/health" | jq .
echo ""

# Ready check
echo "=== Ready Check ==="
curl -X GET "$BASE_URL/ready" | jq .
echo ""

# API Documentation
echo "=== API Documentation ==="
curl -X GET "$BASE_URL/api" | jq .
echo ""

# Provision new tenant
echo "=== Provision New Tenant ==="
COMPANY_ID="comp_$(date +%s)"
RESPONSE=$(curl -s -X POST "$BASE_URL/api/provision" \
  -H "Authorization: Bearer $API_KEY" \
  -H "Content-Type: application/json" \
  -d "{
    \"companyId\": \"$COMPANY_ID\",
    \"companyName\": \"Test Company $(date +%s)\",
    \"email\": \"admin@testcompany.com\",
    \"subdomain\": \"test-$(date +%s | tail -c 5)\",
    \"customDomain\": \"test.company.com\",
    \"plan\": \"professional\",
    \"country\": \"US\",
    \"industry\": \"Technology\",
    \"userId\": \"user_123\"
  }")

echo "$RESPONSE" | jq .

# Extract tenant ID
TENANT_ID=$(echo "$RESPONSE" | jq -r '.data.tenantId' 2>/dev/null)

if [ ! -z "$TENANT_ID" ] && [ "$TENANT_ID" != "null" ]; then
  echo ""
  echo "TENANT_ID: $TENANT_ID"

  # Get provisioning status
  echo ""
  echo "=== Get Provisioning Status ==="
  curl -s -X GET "$BASE_URL/api/provision/status/$TENANT_ID" \
    -H "Authorization: Bearer $API_KEY" | jq .

  # List tenants
  echo ""
  echo "=== List Tenants (limit=10) ==="
  curl -s -X GET "$BASE_URL/api/provision/list?limit=10&offset=0" \
    -H "Authorization: Bearer $API_KEY" | jq .

  # Deprovision (commented out to avoid accidental deletion)
  # echo ""
  # echo "=== Deprovision Tenant ==="
  # curl -s -X POST "$BASE_URL/api/provision/deprovision/$TENANT_ID" \
  #   -H "Authorization: Bearer $API_KEY" | jq .
fi

echo ""
echo "=== Testing Error Cases ==="

# Test missing authorization
echo "Missing Authorization Header:"
curl -s -X GET "$BASE_URL/api/provision/list" | jq .
echo ""

# Test invalid API key
echo "Invalid API Key:"
curl -s -X GET "$BASE_URL/api/provision/list" \
  -H "Authorization: Bearer invalid-key" | jq .
echo ""

# Test invalid subdomain
echo "Invalid Subdomain:"
curl -s -X POST "$BASE_URL/api/provision" \
  -H "Authorization: Bearer $API_KEY" \
  -H "Content-Type: application/json" \
  -d "{
    \"companyId\": \"comp_123\",
    \"companyName\": \"Test\",
    \"email\": \"test@test.com\",
    \"subdomain\": \"invalid subdomain!\",
    \"plan\": \"professional\",
    \"country\": \"US\",
    \"industry\": \"Tech\",
    \"userId\": \"user_123\"
  }" | jq .
echo ""

# Test invalid plan
echo "Invalid Plan:"
curl -s -X POST "$BASE_URL/api/provision" \
  -H "Authorization: Bearer $API_KEY" \
  -H "Content-Type: application/json" \
  -d "{
    \"companyId\": \"comp_123\",
    \"companyName\": \"Test\",
    \"email\": \"test@test.com\",
    \"subdomain\": \"test\",
    \"plan\": \"invalid-plan\",
    \"country\": \"US\",
    \"industry\": \"Tech\",
    \"userId\": \"user_123\"
  }" | jq .
echo ""

echo "=== Examples Complete ==="

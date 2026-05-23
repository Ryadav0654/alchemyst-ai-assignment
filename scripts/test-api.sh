#!/usr/bin/env bash
# End-to-end API test: health check, inference, error handling
# Usage: ./scripts/test-api.sh [API_HOST]
set -euo pipefail

API_HOST="${1:-localhost}"
API_BASE="http://$API_HOST"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

PASS=0
FAIL=0

test_result() {
    local name="$1" passed="$2"
    if [[ "$passed" == "true" ]]; then
        echo -e "  ${GREEN}✓${NC} $name"
        PASS=$((PASS + 1))
    else
        echo -e "  ${RED}✗${NC} $name"
        FAIL=$((FAIL + 1))
    fi
}

echo ""
echo "  iii Inference API Tests — $API_BASE"
echo ""

# health check
echo "Test 1: Health Check"
HEALTH_RESPONSE=$(curl -s -o /dev/null -w "%{http_code}" "$API_BASE/health" 2>/dev/null || echo "000")
test_result "GET /health returns 200" "$([[ "$HEALTH_RESPONSE" == "200" ]] && echo true || echo false)"

if [[ "$HEALTH_RESPONSE" == "200" ]]; then
    HEALTH_BODY=$(curl -s "$API_BASE/health" 2>/dev/null)
    HAS_STATUS=$(echo "$HEALTH_BODY" | jq -r '.status' 2>/dev/null || echo "")
    test_result "Response has status=healthy" "$([[ "$HAS_STATUS" == "healthy" ]] && echo true || echo false)"
fi

# 404 handling
echo ""
echo "Test 2: Unknown Route"
NOT_FOUND=$(curl -s -o /dev/null -w "%{http_code}" "$API_BASE/nonexistent" 2>/dev/null || echo "000")
test_result "GET /nonexistent returns 404" "$([[ "$NOT_FOUND" == "404" ]] && echo true || echo false)"

# inference request
echo ""
echo "Test 3: Inference (may take 30-60s)"

INFERENCE_RESPONSE=$(curl -s -w "\n%{http_code}" \
    -X POST "$API_BASE/v1/chat/completions" \
    -H 'Content-Type: application/json' \
    -d '{"messages": [{"role": "user", "content": "What is 2+2?"}]}' \
    --max-time 120 2>/dev/null || echo -e "\n000")

HTTP_CODE=$(echo "$INFERENCE_RESPONSE" | tail -1)
RESPONSE_BODY=$(echo "$INFERENCE_RESPONSE" | sed '$d')

test_result "POST /v1/chat/completions returns 200" "$([[ "$HTTP_CODE" == "200" ]] && echo true || echo false)"

if [[ "$HTTP_CODE" == "200" ]]; then
    IS_JSON=$(echo "$RESPONSE_BODY" | jq empty 2>/dev/null && echo true || echo false)
    test_result "Response is valid JSON" "$IS_JSON"

    HAS_RESULT=$(echo "$RESPONSE_BODY" | jq -e '.result' &>/dev/null && echo true || echo false)
    test_result "Response has 'result' field" "$HAS_RESULT"

    echo ""
    echo "  Response:"
    echo "$RESPONSE_BODY" | jq . 2>/dev/null || echo "$RESPONSE_BODY"
else
    echo -e "  ${YELLOW}Response:${NC} $RESPONSE_BODY"
fi

# empty body shouldn't 500
echo ""
echo "Test 4: Empty Body"
INVALID_RESPONSE=$(curl -s -o /dev/null -w "%{http_code}" \
    -X POST "$API_BASE/v1/chat/completions" \
    -H 'Content-Type: application/json' \
    -d '{}' --max-time 30 2>/dev/null || echo "000")
test_result "Empty body doesn't cause 500" "$([[ "$INVALID_RESPONSE" != "500" && "$INVALID_RESPONSE" != "000" ]] && echo true || echo false)"

# summary
echo ""
TOTAL=$((PASS + FAIL))
echo -e "  Results: ${GREEN}$PASS passed${NC}, ${RED}$FAIL failed${NC} / $TOTAL"
echo ""

[[ $FAIL -gt 0 ]] && exit 1

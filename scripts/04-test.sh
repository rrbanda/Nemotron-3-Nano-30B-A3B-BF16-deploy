#!/usr/bin/env bash
# 04-test.sh - Test the deployed Nemotron model
#
# Auto-detects which variant (FP8 or BF16) is deployed, or use VARIANT env var.
# Runs a suite of tests against the deployed InferenceService:
#   1. Health check
#   2. Model listing
#   3. Chat completion
#   4. Streaming chat completion
#
# Uses the OpenShift Route for external access, falls back to port-forward.

set -euo pipefail

NAMESPACE="nemotron-deploy"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

pass() { echo -e "  ${GREEN}[PASS]${NC} $1"; }
fail() { echo -e "  ${RED}[FAIL]${NC} $1"; }

# Auto-detect which InferenceService exists
if [ -n "${VARIANT:-}" ]; then
    case "$VARIANT" in
        fp8|FP8)   ISVC_NAME="nemotron-fp8" ;;
        bf16|BF16) ISVC_NAME="nemotron-bf16" ;;
        *)         echo -e "${RED}Unknown VARIANT '${VARIANT}'.${NC}"; exit 1 ;;
    esac
elif oc get inferenceservice nemotron-fp8 -n "${NAMESPACE}" &>/dev/null; then
    ISVC_NAME="nemotron-fp8"
elif oc get inferenceservice nemotron-bf16 -n "${NAMESPACE}" &>/dev/null; then
    ISVC_NAME="nemotron-bf16"
else
    echo -e "${RED}ERROR: No Nemotron InferenceService found in ${NAMESPACE}.${NC}"
    exit 1
fi

echo "============================================"
echo " Nemotron Inference Tests"
echo "============================================"
echo ""
echo "InferenceService: ${ISVC_NAME}"
echo ""

# Determine endpoint URL
ROUTE_HOST=$(oc get route "${ISVC_NAME}" -n "${NAMESPACE}" -o jsonpath='{.spec.host}' 2>/dev/null || echo "")

if [ -n "$ROUTE_HOST" ]; then
    BASE_URL="https://${ROUTE_HOST}"
    CURL_OPTS="-sk"
    echo "Using Route: ${BASE_URL}"
else
    echo -e "${YELLOW}No route found. Using port-forward...${NC}"
    POD=$(oc get pods -n "${NAMESPACE}" -l "serving.kserve.io/inferenceservice=${ISVC_NAME}" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
    if [ -z "$POD" ]; then
        echo -e "${RED}No running pod found for ${ISVC_NAME}${NC}"
        exit 1
    fi
    oc port-forward -n "${NAMESPACE}" "$POD" 8080:8080 &>/dev/null &
    PF_PID=$!
    trap "kill $PF_PID 2>/dev/null" EXIT
    sleep 3
    BASE_URL="http://localhost:8080"
    CURL_OPTS="-s"
fi
echo ""

TESTS_PASSED=0
TESTS_FAILED=0

# Test 1: Health Check
echo "--- Test 1: Health Check ---"
HTTP_CODE=$(curl ${CURL_OPTS} -o /dev/null -w "%{http_code}" "${BASE_URL}/health" 2>/dev/null || echo "000")
if [ "$HTTP_CODE" = "200" ]; then
    pass "Health endpoint returned 200"
    TESTS_PASSED=$((TESTS_PASSED + 1))
else
    fail "Health endpoint returned ${HTTP_CODE}"
    TESTS_FAILED=$((TESTS_FAILED + 1))
fi
echo ""

# Test 2: Model Listing
echo "--- Test 2: Model Listing ---"
MODELS=$(curl ${CURL_OPTS} "${BASE_URL}/v1/models" 2>/dev/null || echo "")
if echo "$MODELS" | python3 -c "import json,sys; d=json.load(sys.stdin); assert len(d['data'])>0" 2>/dev/null; then
    MODEL_ID=$(echo "$MODELS" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['data'][0]['id'])")
    pass "Model available: ${MODEL_ID}"
    TESTS_PASSED=$((TESTS_PASSED + 1))
else
    fail "No models returned from /v1/models"
    TESTS_FAILED=$((TESTS_FAILED + 1))
    # Fallback model ID based on detected variant
    if [ "$ISVC_NAME" = "nemotron-bf16" ]; then
        MODEL_ID="nemotron-nano-v3-bf16"
    else
        MODEL_ID="nemotron-nano-v3-fp8"
    fi
fi
echo ""

# Test 3: Chat Completion
echo "--- Test 3: Chat Completion ---"
RESPONSE=$(curl ${CURL_OPTS} "${BASE_URL}/v1/chat/completions" \
    -H "Content-Type: application/json" \
    -d "{
        \"model\": \"${MODEL_ID}\",
        \"messages\": [{\"role\": \"user\", \"content\": \"What is 2+2? Answer in one word.\"}],
        \"max_tokens\": 50,
        \"temperature\": 0.1
    }" 2>/dev/null || echo "")

if echo "$RESPONSE" | python3 -c "import json,sys; d=json.load(sys.stdin); c=d['choices'][0]['message']['content']; print(f'  Response: {c[:200]}'); assert len(c)>0" 2>/dev/null; then
    pass "Chat completion returned a response"
    TESTS_PASSED=$((TESTS_PASSED + 1))
else
    fail "Chat completion failed"
    if [ -n "$RESPONSE" ]; then
        echo "  Response: ${RESPONSE:0:200}"
    fi
    TESTS_FAILED=$((TESTS_FAILED + 1))
fi
echo ""

# Test 4: Streaming Chat Completion
echo "--- Test 4: Streaming Chat Completion ---"
STREAM_RESPONSE=$(curl ${CURL_OPTS} "${BASE_URL}/v1/chat/completions" \
    -H "Content-Type: application/json" \
    -d "{
        \"model\": \"${MODEL_ID}\",
        \"messages\": [{\"role\": \"user\", \"content\": \"Say hello.\"}],
        \"max_tokens\": 20,
        \"stream\": true
    }" 2>/dev/null || echo "")

if echo "$STREAM_RESPONSE" | grep -q "data:"; then
    CHUNK_COUNT=$(echo "$STREAM_RESPONSE" | grep -c "data:" || echo "0")
    pass "Streaming returned ${CHUNK_COUNT} chunks"
    TESTS_PASSED=$((TESTS_PASSED + 1))
else
    fail "Streaming did not return SSE data chunks"
    TESTS_FAILED=$((TESTS_FAILED + 1))
fi
echo ""

# Summary
echo "============================================"
echo -e " Results: ${GREEN}${TESTS_PASSED} passed${NC}, ${RED}${TESTS_FAILED} failed${NC}"
echo "============================================"

if [ $TESTS_FAILED -gt 0 ]; then
    exit 1
fi

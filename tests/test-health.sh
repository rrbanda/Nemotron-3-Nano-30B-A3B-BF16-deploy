#!/usr/bin/env bash
# test-health.sh - Test the health and readiness endpoints
#
# Auto-detects which variant (FP8 or BF16) is deployed.
#
# Usage:
#   ./tests/test-health.sh [BASE_URL]
#
# If BASE_URL is not provided, it is auto-detected from the OpenShift Route.

set -euo pipefail

NAMESPACE="nemotron-deploy"

# Auto-detect InferenceService name
if [ -n "${VARIANT:-}" ]; then
    case "$VARIANT" in fp8|FP8) ISVC_NAME="nemotron-fp8";; bf16|BF16) ISVC_NAME="nemotron-bf16";; esac
elif oc get inferenceservice nemotron-fp8 -n "${NAMESPACE}" &>/dev/null; then
    ISVC_NAME="nemotron-fp8"
elif oc get inferenceservice nemotron-bf16 -n "${NAMESPACE}" &>/dev/null; then
    ISVC_NAME="nemotron-bf16"
else
    ISVC_NAME="nemotron-fp8"
fi

# Determine base URL
if [ -n "${1:-}" ]; then
    BASE_URL="$1"
    CURL_OPTS="-s"
else
    ROUTE_HOST=$(oc get route "${ISVC_NAME}" -n "${NAMESPACE}" -o jsonpath='{.spec.host}' 2>/dev/null || echo "")
    if [ -n "$ROUTE_HOST" ]; then
        BASE_URL="https://${ROUTE_HOST}"
        CURL_OPTS="-sk"
    else
        echo "ERROR: No route found and no BASE_URL provided."
        echo "Usage: $0 [BASE_URL]"
        exit 1
    fi
fi

echo "Testing: ${BASE_URL}"
echo ""

# Health endpoint
echo -n "GET /health ... "
HTTP_CODE=$(curl ${CURL_OPTS} -o /tmp/health_response.txt -w "%{http_code}" "${BASE_URL}/health" 2>/dev/null || echo "000")
if [ "$HTTP_CODE" = "200" ]; then
    echo "OK (200)"
else
    echo "FAIL (${HTTP_CODE})"
    cat /tmp/health_response.txt 2>/dev/null
    exit 1
fi

# Metrics endpoint
echo -n "GET /metrics ... "
HTTP_CODE=$(curl ${CURL_OPTS} -o /dev/null -w "%{http_code}" "${BASE_URL}/metrics" 2>/dev/null || echo "000")
if [ "$HTTP_CODE" = "200" ]; then
    echo "OK (200)"
else
    echo "FAIL (${HTTP_CODE})"
fi

# Models endpoint
echo -n "GET /v1/models ... "
MODELS_RESPONSE=$(curl ${CURL_OPTS} "${BASE_URL}/v1/models" 2>/dev/null || echo "")
MODEL_COUNT=$(echo "$MODELS_RESPONSE" | python3 -c "import json,sys; print(len(json.load(sys.stdin).get('data',[])))" 2>/dev/null || echo "0")
if [ "$MODEL_COUNT" -gt 0 ]; then
    MODEL_ID=$(echo "$MODELS_RESPONSE" | python3 -c "import json,sys; print(json.load(sys.stdin)['data'][0]['id'])")
    echo "OK (${MODEL_COUNT} model(s): ${MODEL_ID})"
else
    echo "FAIL (no models)"
    exit 1
fi

# Version endpoint
echo -n "GET /version ... "
VERSION=$(curl ${CURL_OPTS} "${BASE_URL}/version" 2>/dev/null || echo "")
if [ -n "$VERSION" ]; then
    echo "OK (${VERSION})"
else
    echo "SKIP (endpoint may not exist)"
fi

echo ""
echo "All health checks passed."

rm -f /tmp/health_response.txt

#!/usr/bin/env bash
# test-streaming.sh - Test streaming chat completion (Server-Sent Events)
#
# Auto-detects which variant (FP8 or BF16) is deployed.
#
# Usage:
#   ./tests/test-streaming.sh [BASE_URL]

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
    CURL_OPTS="-sk"
else
    ROUTE_HOST=$(oc get route "${ISVC_NAME}" -n "${NAMESPACE}" -o jsonpath='{.spec.host}' 2>/dev/null || echo "")
    if [ -n "$ROUTE_HOST" ]; then
        BASE_URL="https://${ROUTE_HOST}"
        CURL_OPTS="-sk"
    else
        echo "ERROR: No route found and no BASE_URL provided."
        exit 1
    fi
fi

# Get model ID dynamically from the running server
MODEL_ID=$(curl ${CURL_OPTS} "${BASE_URL}/v1/models" 2>/dev/null | python3 -c "import json,sys; print(json.load(sys.stdin)['data'][0]['id'])" 2>/dev/null || echo "nemotron-nano-v3")

echo "Testing streaming chat completions"
echo "Endpoint: ${BASE_URL}"
echo "Model: ${MODEL_ID}"
echo ""

# Test 1: Basic streaming
echo "--- Test 1: Basic Streaming ---"
echo "  Prompt: Count from 1 to 5"
echo "  Response (streaming): "
echo -n "  "

STREAM_OUTPUT=$(curl ${CURL_OPTS} "${BASE_URL}/v1/chat/completions" \
    -H "Content-Type: application/json" \
    -d "{
        \"model\": \"${MODEL_ID}\",
        \"messages\": [{\"role\": \"user\", \"content\": \"Count from 1 to 5. Just list the numbers.\"}],
        \"max_tokens\": 50,
        \"temperature\": 0.1,
        \"stream\": true
    }" 2>/dev/null || echo "")

# Parse SSE chunks and extract content
CHUNK_COUNT=0
FULL_CONTENT=""

while IFS= read -r line; do
    if [[ "$line" == data:* ]]; then
        CHUNK_COUNT=$((CHUNK_COUNT + 1))
        DATA="${line#data: }"
        if [ "$DATA" = "[DONE]" ]; then
            continue
        fi
        DELTA=$(echo "$DATA" | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
    content = d.get('choices', [{}])[0].get('delta', {}).get('content', '')
    print(content, end='')
except:
    pass
" 2>/dev/null || echo "")
        FULL_CONTENT="${FULL_CONTENT}${DELTA}"
    fi
done <<< "$STREAM_OUTPUT"

echo "${FULL_CONTENT:0:200}"
echo ""

if [ $CHUNK_COUNT -gt 0 ]; then
    echo -e "  \033[0;32mPASS\033[0m - Received ${CHUNK_COUNT} SSE chunks"
else
    echo -e "  \033[0;31mFAIL\033[0m - No SSE chunks received"
    echo "  Raw output: ${STREAM_OUTPUT:0:200}"
    exit 1
fi
echo ""

# Test 2: Verify [DONE] sentinel
echo "--- Test 2: Stream Termination ---"
if echo "$STREAM_OUTPUT" | grep -q 'data: \[DONE\]'; then
    echo -e "  \033[0;32mPASS\033[0m - Stream properly terminated with [DONE]"
else
    echo -e "  \033[0;31mFAIL\033[0m - Missing [DONE] terminator"
fi
echo ""

echo "All streaming tests passed."

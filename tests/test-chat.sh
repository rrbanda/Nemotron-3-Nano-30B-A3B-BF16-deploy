#!/usr/bin/env bash
# test-chat.sh - Test chat completion endpoint with various prompts
#
# Auto-detects which variant (FP8 or BF16) is deployed.
#
# Usage:
#   ./tests/test-chat.sh [BASE_URL]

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
        exit 1
    fi
fi

# Get model ID dynamically from the running server
MODEL_ID=$(curl ${CURL_OPTS} "${BASE_URL}/v1/models" 2>/dev/null | python3 -c "import json,sys; print(json.load(sys.stdin)['data'][0]['id'])" 2>/dev/null || echo "nemotron-nano-v3")

echo "Testing chat completions against: ${BASE_URL}"
echo "Model: ${MODEL_ID}"
echo ""

PASSED=0
FAILED=0

run_test() {
    local test_name="$1"
    local prompt="$2"
    local max_tokens="${3:-100}"

    echo "--- ${test_name} ---"
    echo "  Prompt: ${prompt}"

    RESPONSE=$(curl ${CURL_OPTS} "${BASE_URL}/v1/chat/completions" \
        -H "Content-Type: application/json" \
        -d "{
            \"model\": \"${MODEL_ID}\",
            \"messages\": [{\"role\": \"user\", \"content\": \"${prompt}\"}],
            \"max_tokens\": ${max_tokens},
            \"temperature\": 0.1
        }" 2>/dev/null || echo "")

    if [ -z "$RESPONSE" ]; then
        echo -e "  \033[0;31mFAIL: No response\033[0m"
        FAILED=$((FAILED + 1))
        echo ""
        return
    fi

    # Parse response
    CONTENT=$(echo "$RESPONSE" | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
    if 'error' in d:
        print(f'ERROR: {d[\"error\"][\"message\"]}')
        sys.exit(1)
    content = d['choices'][0]['message']['content']
    usage = d.get('usage', {})
    prompt_tokens = usage.get('prompt_tokens', '?')
    completion_tokens = usage.get('completion_tokens', '?')
    print(f'{content[:300]}')
    print(f'---USAGE:{prompt_tokens},{completion_tokens}---')
except Exception as e:
    print(f'PARSE_ERROR: {e}')
    sys.exit(1)
" 2>/dev/null)

    if [ $? -eq 0 ] && ! echo "$CONTENT" | grep -q "^ERROR:"; then
        USAGE_LINE=$(echo "$CONTENT" | grep "^---USAGE:" | sed 's/---USAGE://;s/---//')
        REPLY=$(echo "$CONTENT" | grep -v "^---USAGE:")
        echo "  Response: ${REPLY:0:200}"
        if [ -n "$USAGE_LINE" ]; then
            echo "  Tokens: prompt=$(echo $USAGE_LINE | cut -d, -f1), completion=$(echo $USAGE_LINE | cut -d, -f2)"
        fi
        echo -e "  \033[0;32mPASS\033[0m"
        PASSED=$((PASSED + 1))
    else
        echo -e "  \033[0;31mFAIL: ${CONTENT}\033[0m"
        FAILED=$((FAILED + 1))
    fi
    echo ""
}

# Test cases
run_test "Simple math" "What is 2+2? Reply with just the number." 20
run_test "General knowledge" "What is the capital of France? One word answer." 20
run_test "Code generation" "Write a Python function that returns the factorial of n. Keep it short." 200
run_test "Reasoning" "If all roses are flowers and some flowers fade quickly, can we conclude all roses fade quickly? Answer yes or no and explain briefly." 150
run_test "Multilingual" "Translate 'Hello, how are you?' to French." 50

# Summary
echo "============================================"
echo " Results: ${PASSED} passed, ${FAILED} failed"
echo "============================================"

if [ $FAILED -gt 0 ]; then
    exit 1
fi

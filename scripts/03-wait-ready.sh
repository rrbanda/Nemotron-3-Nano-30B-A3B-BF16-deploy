#!/usr/bin/env bash
# 03-wait-ready.sh - Wait for the Nemotron InferenceService to become ready
#
# Auto-detects which variant (FP8 or BF16) is deployed, or use VARIANT env var.
# Polls the InferenceService status and shows pod logs until the model is loaded
# and serving traffic. Creates the OpenShift Route when ready.

set -euo pipefail

NAMESPACE="nemotron-deploy"
TIMEOUT=1800  # 30 minutes max wait
POLL_INTERVAL=15

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# Auto-detect which InferenceService exists, or use VARIANT env var
if [ -n "${VARIANT:-}" ]; then
    case "$VARIANT" in
        fp8|FP8)   ISVC_NAME="nemotron-fp8" ;;
        bf16|BF16) ISVC_NAME="nemotron-bf16" ;;
        *)         echo -e "${RED}Unknown VARIANT '${VARIANT}'. Use 'fp8' or 'bf16'.${NC}"; exit 1 ;;
    esac
elif oc get inferenceservice nemotron-fp8 -n "${NAMESPACE}" &>/dev/null; then
    ISVC_NAME="nemotron-fp8"
elif oc get inferenceservice nemotron-bf16 -n "${NAMESPACE}" &>/dev/null; then
    ISVC_NAME="nemotron-bf16"
else
    echo -e "${RED}ERROR: No Nemotron InferenceService found in ${NAMESPACE}.${NC}"
    echo "Run ./scripts/02-deploy.sh first."
    exit 1
fi

echo "============================================"
echo " Waiting for InferenceService to be ready"
echo "============================================"
echo ""
echo "Namespace:        ${NAMESPACE}"
echo "InferenceService: ${ISVC_NAME}"
echo "Timeout:          $((TIMEOUT / 60)) minutes"
echo ""

START_TIME=$(date +%s)

while true; do
    ELAPSED=$(( $(date +%s) - START_TIME ))

    if [ $ELAPSED -gt $TIMEOUT ]; then
        echo ""
        echo -e "${RED}TIMEOUT: InferenceService did not become ready within $((TIMEOUT / 60)) minutes.${NC}"
        echo ""
        echo "Debug with:"
        echo "  oc get pods -n ${NAMESPACE}"
        echo "  oc describe inferenceservice ${ISVC_NAME} -n ${NAMESPACE}"
        echo "  oc logs -n ${NAMESPACE} -l serving.kserve.io/inferenceservice=${ISVC_NAME} -c kserve-container --tail=50"
        exit 1
    fi

    # Check InferenceService status
    READY=$(oc get inferenceservice "${ISVC_NAME}" -n "${NAMESPACE}" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || echo "NotFound")

    # Check pod status
    POD_STATUS=$(oc get pods -n "${NAMESPACE}" -l "serving.kserve.io/inferenceservice=${ISVC_NAME}" -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.phase}{"\t"}{range .status.containerStatuses[*]}{.ready}{" "}{.restartCount}{end}{"\n"}{end}' 2>/dev/null || echo "")

    MINS=$((ELAPSED / 60))
    SECS=$((ELAPSED % 60))

    if [ "$READY" = "True" ]; then
        echo ""
        echo -e "${GREEN}InferenceService is READY! (${MINS}m ${SECS}s)${NC}"
        echo ""

        # Show endpoint info
        URL=$(oc get inferenceservice "${ISVC_NAME}" -n "${NAMESPACE}" -o jsonpath='{.status.url}' 2>/dev/null || echo "")
        echo "Internal URL: ${URL}"

        # Create Route if it doesn't exist
        ROUTE=$(oc get route "${ISVC_NAME}" -n "${NAMESPACE}" -o jsonpath='{.spec.host}' 2>/dev/null || echo "")
        if [ -z "$ROUTE" ]; then
            echo "Creating OpenShift Route for external access..."
            oc create route edge "${ISVC_NAME}" \
                --service="${ISVC_NAME}-predictor" \
                --port=http \
                --insecure-policy=Redirect \
                -n "${NAMESPACE}" 2>/dev/null || true
            ROUTE=$(oc get route "${ISVC_NAME}" -n "${NAMESPACE}" -o jsonpath='{.spec.host}' 2>/dev/null || echo "")
        fi

        if [ -n "$ROUTE" ]; then
            echo "External URL: https://${ROUTE}"
        fi
        echo ""
        echo "Run tests with: ./scripts/04-test.sh"
        exit 0
    fi

    # Show status
    echo -ne "\r${CYAN}[${MINS}m ${SECS}s]${NC} ISVC=${READY:-Pending}"

    if [ -n "$POD_STATUS" ]; then
        while IFS=$'\t' read -r pod phase container_info; do
            if [ -n "$pod" ]; then
                echo -ne " | Pod=${phase}"
                # Show last few log lines for context
                LAST_LOG=$(oc logs -n "${NAMESPACE}" "$pod" -c kserve-container --tail=1 2>/dev/null | head -c 100 || echo "")
                if [ -n "$LAST_LOG" ]; then
                    CLEAN_LOG=$(echo "$LAST_LOG" | sed 's/\x1b\[[0-9;]*m//g' | head -c 80)
                    echo -ne " | ${CLEAN_LOG}"
                fi
            fi
        done <<< "$POD_STATUS"
    else
        echo -ne " | No pods yet"
    fi

    echo -ne "          \r"
    echo -e "\r${CYAN}[${MINS}m ${SECS}s]${NC} ISVC=${READY:-Pending} | $(echo "$POD_STATUS" | head -1 | awk -F'\t' '{print "Pod="$2}')"

    sleep "${POLL_INTERVAL}"
done

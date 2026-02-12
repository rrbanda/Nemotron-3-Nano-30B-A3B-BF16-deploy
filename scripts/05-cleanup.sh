#!/usr/bin/env bash
# 05-cleanup.sh - Remove all Nemotron deployment resources
#
# This deletes the entire nemotron-deploy namespace and all resources within it.

set -euo pipefail

NAMESPACE="nemotron-deploy"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo "============================================"
echo " Cleanup Nemotron Deployment"
echo "============================================"
echo ""

# Check if namespace exists
if ! oc get namespace "${NAMESPACE}" &>/dev/null; then
    echo -e "${YELLOW}Namespace '${NAMESPACE}' does not exist. Nothing to clean up.${NC}"
    exit 0
fi

echo -e "${YELLOW}This will delete the following resources:${NC}"
echo ""

# Show what will be deleted
echo "  Namespace: ${NAMESPACE}"
echo "  Resources:"
oc get inferenceservice,servingruntime,deployment,pod,pvc,secret,sa,route -n "${NAMESPACE}" --no-headers 2>/dev/null | while read -r line; do
    echo "    $line"
done
echo ""

echo -e "${YELLOW}Proceeding with deletion in 5 seconds... (Ctrl+C to abort)${NC}"
sleep 5

# Delete InferenceService first (triggers graceful shutdown)
echo "Deleting InferenceService..."
oc delete inferenceservice --all -n "${NAMESPACE}" --timeout=60s 2>/dev/null || true

# Delete ServingRuntime
echo "Deleting ServingRuntime..."
oc delete servingruntime --all -n "${NAMESPACE}" --timeout=30s 2>/dev/null || true

# Delete Route
echo "Deleting Route..."
oc delete route --all -n "${NAMESPACE}" --timeout=10s 2>/dev/null || true

# Delete the namespace (removes everything else)
echo "Deleting namespace ${NAMESPACE}..."
oc delete namespace "${NAMESPACE}" --timeout=120s 2>/dev/null || true

echo ""
echo -e "${GREEN}Cleanup complete.${NC}"

#!/usr/bin/env bash
# 01-free-gpu.sh - Scale down broken/unused GPU deployments to free GPU resources
#
# This script identifies GPU-consuming pods in error states (CrashLoopBackOff, Error)
# and offers to scale them down to free GPU resources for the Nemotron deployment.

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo "============================================"
echo " Free GPU Resources"
echo "============================================"
echo ""

# Find GPU pods that are not healthy
echo "Scanning for GPU pods in error state..."
echo ""

FOUND_UNHEALTHY=false

# Check all namespaces for GPU pods
oc get pods --all-namespaces -o json 2>/dev/null | python3 -c "
import json, sys
data = json.load(sys.stdin)
unhealthy = []
for p in data['items']:
    ns = p['metadata']['namespace']
    name = p['metadata']['name']
    phase = p['status'].get('phase', 'Unknown')
    restart_count = 0
    has_error = False
    for cs in p['status'].get('containerStatuses', []):
        restart_count = max(restart_count, cs.get('restartCount', 0))
        state = cs.get('state', {})
        if 'waiting' in state:
            reason = state['waiting'].get('reason', '')
            if reason in ('CrashLoopBackOff', 'Error', 'OOMKilled'):
                has_error = True
        if not cs.get('ready', True):
            has_error = True
    for c in p['spec'].get('containers', []):
        gpu = c.get('resources', {}).get('limits', {}).get('nvidia.com/gpu')
        if gpu and gpu != '0' and (has_error or restart_count > 10):
            print(f'{ns}\t{name}\t{gpu}\t{phase}\t{restart_count}')
" 2>/dev/null > /tmp/unhealthy_gpu_pods.txt || true

if [ -s /tmp/unhealthy_gpu_pods.txt ]; then
    echo -e "${YELLOW}Found unhealthy GPU pods:${NC}"
    echo ""
    printf "  %-20s %-50s %s %s %s\n" "NAMESPACE" "POD" "GPUs" "PHASE" "RESTARTS"
    printf "  %-20s %-50s %s %s %s\n" "---------" "---" "----" "-----" "--------"
    while IFS=$'\t' read -r ns pod gpus phase restarts; do
        printf "  %-20s %-50s %s    %-10s %s\n" "$ns" "$pod" "$gpus" "$phase" "$restarts"
    done < /tmp/unhealthy_gpu_pods.txt
    echo ""

    # Scale down unhealthy deployments
    while IFS=$'\t' read -r ns pod gpus phase restarts; do
        # Find the owning deployment
        OWNER=$(oc get pod "$pod" -n "$ns" -o jsonpath='{.metadata.ownerReferences[0].name}' 2>/dev/null || echo "")
        OWNER_KIND=$(oc get pod "$pod" -n "$ns" -o jsonpath='{.metadata.ownerReferences[0].kind}' 2>/dev/null || echo "")

        if [ "$OWNER_KIND" = "ReplicaSet" ]; then
            # Get the deployment from the replicaset
            DEPLOY=$(oc get rs "$OWNER" -n "$ns" -o jsonpath='{.metadata.ownerReferences[0].name}' 2>/dev/null || echo "")
            if [ -n "$DEPLOY" ]; then
                echo -e "Scaling down deployment ${YELLOW}${ns}/${DEPLOY}${NC} to free ${gpus} GPU(s)..."
                oc scale deployment "$DEPLOY" -n "$ns" --replicas=0 2>/dev/null && \
                    echo -e "${GREEN}  Scaled down successfully${NC}" || \
                    echo -e "${RED}  Failed to scale down${NC}"
            fi
        fi
    done < /tmp/unhealthy_gpu_pods.txt
else
    echo -e "${GREEN}No unhealthy GPU pods found.${NC}"
fi

rm -f /tmp/unhealthy_gpu_pods.txt
echo ""

# Show current GPU status
echo "--- Current GPU availability ---"
oc get nodes -l nvidia.com/gpu.present=true -o json 2>/dev/null | python3 -c "
import json, sys
data = json.load(sys.stdin)
for n in data['items']:
    name = n['metadata']['name']
    product = n['metadata']['labels'].get('nvidia.com/gpu.product', 'unknown')
    total = int(n['status']['capacity'].get('nvidia.com/gpu', '0'))
    alloc = int(n['status']['allocatable'].get('nvidia.com/gpu', '0'))
    print(f'  {name}: {product} - {alloc}/{total} GPU(s) allocatable')
" 2>/dev/null

echo ""
echo -e "${GREEN}Done.${NC}"
echo ""
echo "Next steps:"
echo "  ./scripts/02-deploy.sh                  # Deploy FP8 (default)"
echo "  VARIANT=bf16 ./scripts/02-deploy.sh     # Deploy BF16"

#!/usr/bin/env bash
# 00-check-cluster.sh - Verify cluster prerequisites for Nemotron deployment
#
# Checks:
#   - oc CLI is available and logged in
#   - NVIDIA GPU Operator is installed
#   - Node Feature Discovery (NFD) operator is running
#   - Red Hat OpenShift AI (RHOAI) operator is installed
#   - KServe CRDs are registered
#   - GPU nodes are present with their specs
#   - Current GPU allocation status

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

pass() { echo -e "${GREEN}[PASS]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
info() { echo -e "       $1"; }

echo "============================================"
echo " Nemotron Deployment - Cluster Check"
echo "============================================"
echo ""

# Check oc CLI
echo "--- OpenShift CLI ---"
if ! command -v oc &>/dev/null; then
    fail "oc CLI not found. Install from: http://mirror.openshift.com/pub/openshift-v4/clients/ocp/stable-4.20/"
    exit 1
fi
pass "oc CLI found: $(oc version --client 2>/dev/null | head -1)"

if ! oc whoami &>/dev/null; then
    fail "Not logged in to OpenShift. Run: oc login <cluster-url>"
    exit 1
fi
pass "Logged in as: $(oc whoami)"
info "Cluster: $(oc whoami --show-server)"
echo ""

# Check cluster version
echo "--- Cluster Version ---"
CLUSTER_VERSION=$(oc get clusterversion version -o jsonpath='{.status.desired.version}' 2>/dev/null || echo "unknown")
pass "OpenShift ${CLUSTER_VERSION}"
echo ""

# Check NVIDIA GPU Operator
echo "--- NVIDIA GPU Operator ---"
GPU_OP_INFO=$(oc get csv -n nvidia-gpu-operator -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.phase}{"\n"}{end}' 2>/dev/null | grep gpu-operator-certified || echo "")
if [ -n "$GPU_OP_INFO" ]; then
    GPU_OP_NAME=$(echo "$GPU_OP_INFO" | awk -F'\t' '{print $1}')
    GPU_OP_PHASE=$(echo "$GPU_OP_INFO" | awk -F'\t' '{print $2}')
    GPU_OP_VERSION=$(echo "$GPU_OP_NAME" | sed 's/.*\.v//')
    if [ "$GPU_OP_PHASE" = "Succeeded" ]; then
        pass "NVIDIA GPU Operator ${GPU_OP_VERSION} (${GPU_OP_PHASE})"
    else
        warn "NVIDIA GPU Operator ${GPU_OP_VERSION} (${GPU_OP_PHASE}) - not fully ready"
    fi
else
    fail "NVIDIA GPU Operator not found"
fi
echo ""

# Check NFD
echo "--- Node Feature Discovery ---"
NFD_INFO=$(oc get csv -n openshift-nfd -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.phase}{"\n"}{end}' 2>/dev/null | grep "^nfd\." || echo "")
if [ -n "$NFD_INFO" ]; then
    NFD_NAME=$(echo "$NFD_INFO" | awk -F'\t' '{print $1}')
    NFD_VERSION=$(echo "$NFD_NAME" | sed 's/^nfd\.//')
    pass "NFD Operator ${NFD_VERSION}"
else
    warn "NFD Operator not found (GPU discovery may not work)"
fi
echo ""

# Check RHOAI
echo "--- Red Hat OpenShift AI ---"
RHOAI_INFO=$(oc get csv -n redhat-ods-operator -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.phase}{"\n"}{end}' 2>/dev/null | grep rhods-operator || echo "")
if [ -n "$RHOAI_INFO" ]; then
    RHOAI_NAME=$(echo "$RHOAI_INFO" | awk -F'\t' '{print $1}')
    RHOAI_PHASE=$(echo "$RHOAI_INFO" | awk -F'\t' '{print $2}')
    RHOAI_VERSION=$(echo "$RHOAI_NAME" | sed 's/rhods-operator\.//')
    pass "RHOAI ${RHOAI_VERSION} (${RHOAI_PHASE})"
else
    fail "RHOAI operator not found"
fi
echo ""

# Check KServe CRDs
echo "--- KServe CRDs ---"
if oc get crd servingruntimes.serving.kserve.io &>/dev/null; then
    pass "ServingRuntime CRD registered"
else
    fail "ServingRuntime CRD not found"
fi
if oc get crd inferenceservices.serving.kserve.io &>/dev/null; then
    pass "InferenceService CRD registered"
else
    fail "InferenceService CRD not found"
fi
echo ""

# Check GPU nodes
echo "--- GPU Nodes ---"
GPU_NODES=$(oc get nodes -l nvidia.com/gpu.present=true -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.metadata.labels.nvidia\.com/gpu\.product}{"\t"}{.metadata.labels.nvidia\.com/gpu\.memory}{"\t"}{.status.capacity.nvidia\.com/gpu}{"\n"}{end}' 2>/dev/null)
if [ -z "$GPU_NODES" ]; then
    fail "No GPU nodes found in the cluster"
else
    GPU_COUNT=0
    while IFS=$'\t' read -r name product memory gpus; do
        pass "${name}: ${gpus}x ${product} (${memory} MB)"
        GPU_COUNT=$((GPU_COUNT + gpus))
    done <<< "$GPU_NODES"
    info "Total GPUs in cluster: ${GPU_COUNT}"
fi
echo ""

# Check GPU allocation
echo "--- Current GPU Allocation ---"
ALLOCATED=0
oc get pods --all-namespaces -o json 2>/dev/null | python3 -c "
import json, sys
data = json.load(sys.stdin)
count = 0
for p in data['items']:
    ns = p['metadata']['namespace']
    name = p['metadata']['name']
    phase = p['status'].get('phase', 'Unknown')
    for c in p['spec'].get('containers', []):
        gpu = c.get('resources', {}).get('limits', {}).get('nvidia.com/gpu')
        if gpu and gpu != '0':
            status = 'OK' if phase == 'Running' else phase
            print(f'  {ns}/{name}: {gpu} GPU(s) [{status}]')
            count += int(gpu)
print(f'\n  Total GPUs allocated: {count}')
" 2>/dev/null || warn "Could not check GPU allocation"
echo ""

echo "============================================"
echo " Check complete"
echo "============================================"

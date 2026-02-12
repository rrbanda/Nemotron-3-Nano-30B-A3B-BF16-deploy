#!/usr/bin/env bash
# 02-deploy.sh - Deploy Nemotron-3-Nano-30B-A3B on OpenShift via KServe
#
# Supports both FP8 and BF16 variants via the VARIANT env var.
#
# Prerequisites:
#   - oc CLI logged in to the cluster
#   - HF_TOKEN environment variable set with your HuggingFace token
#
# Usage:
#   export HF_TOKEN="hf_your_token_here"
#   ./scripts/02-deploy.sh                   # FP8 (default)
#   VARIANT=bf16 ./scripts/02-deploy.sh      # BF16

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST_DIR="${SCRIPT_DIR}/../manifests"
NAMESPACE="nemotron-deploy"
VARIANT="${VARIANT:-fp8}"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

# Validate variant
case "$VARIANT" in
    fp8|FP8)   VARIANT="fp8" ;;
    bf16|BF16) VARIANT="bf16" ;;
    *)
        echo -e "${RED}ERROR: Unknown VARIANT '${VARIANT}'. Use 'fp8' or 'bf16'.${NC}"
        exit 1
        ;;
esac

# Set variant-specific files and names
if [ "$VARIANT" = "fp8" ]; then
    RUNTIME_YAML="${MANIFEST_DIR}/03-serving-runtime-fp8.yaml"
    ISVC_YAML="${MANIFEST_DIR}/04-inference-service-fp8.yaml"
    ISVC_NAME="nemotron-fp8"
    MODEL_HF="nvidia/NVIDIA-Nemotron-3-Nano-30B-A3B-FP8"
    DOWNLOAD_SIZE="~35 GiB"
else
    RUNTIME_YAML="${MANIFEST_DIR}/05-serving-runtime-bf16.yaml"
    ISVC_YAML="${MANIFEST_DIR}/06-inference-service-bf16.yaml"
    ISVC_NAME="nemotron-bf16"
    MODEL_HF="nvidia/NVIDIA-Nemotron-3-Nano-30B-A3B-BF16"
    DOWNLOAD_SIZE="~60 GiB"
fi

echo "============================================"
echo " Deploy Nemotron-3-Nano-30B-A3B (${VARIANT^^})"
echo "============================================"
echo ""
echo "  Variant:  ${VARIANT^^}"
echo "  Model:    ${MODEL_HF}"
echo "  Runtime:  $(basename "$RUNTIME_YAML")"
echo "  ISVC:     $(basename "$ISVC_YAML")"
echo ""

# Verify oc login
if ! oc whoami &>/dev/null; then
    echo -e "${RED}ERROR: Not logged in to OpenShift.${NC}"
    echo "Run: oc login <cluster-url>"
    exit 1
fi
echo -e "${GREEN}Logged in as:${NC} $(oc whoami)"
echo ""

# Check HF_TOKEN
if [ -z "${HF_TOKEN:-}" ]; then
    echo -e "${RED}ERROR: HF_TOKEN environment variable is not set.${NC}"
    echo ""
    echo "Set your HuggingFace token:"
    echo "  export HF_TOKEN=\"hf_your_token_here\""
    echo ""
    echo "Get a token at: https://huggingface.co/settings/tokens"
    exit 1
fi
echo -e "${GREEN}HF_TOKEN is set${NC} (${#HF_TOKEN} characters)"

# Check RH_REGISTRY_USER / RH_REGISTRY_PASSWORD for RHAIIS Preview image pull
if [ -z "${RH_REGISTRY_USER:-}" ] || [ -z "${RH_REGISTRY_PASSWORD:-}" ]; then
    echo -e "${YELLOW}NOTE: RH_REGISTRY_USER / RH_REGISTRY_PASSWORD not set.${NC}"
    echo "  The RHAIIS Preview image requires registry.redhat.io pull credentials."
    echo "  Most OpenShift clusters have a global pull secret for this registry."
    echo "  Set them if the image pull fails:"
    echo "    export RH_REGISTRY_USER=\"your-rh-username\""
    echo "    export RH_REGISTRY_PASSWORD=\"your-rh-password\""
    echo ""
    SKIP_PULL_SECRET=true
else
    echo -e "${GREEN}Registry credentials set${NC}"
    SKIP_PULL_SECRET=false
fi
echo ""

# Step 1: Create namespace
echo "--- Step 1: Creating namespace ---"
oc apply -f "${MANIFEST_DIR}/00-namespace.yaml"
echo ""

# Step 2: Create service account and secrets
echo "--- Step 2: Creating service account and secrets ---"
HF_TOKEN_B64=$(echo -n "${HF_TOKEN}" | base64)

cat <<EOF | oc apply -f -
apiVersion: v1
kind: ServiceAccount
metadata:
  name: nemotron-sa
  namespace: ${NAMESPACE}
---
apiVersion: v1
kind: Secret
metadata:
  name: hf-token
  namespace: ${NAMESPACE}
type: Opaque
data:
  HF_TOKEN: ${HF_TOKEN_B64}
---
apiVersion: v1
kind: Secret
metadata:
  name: storage-config
  namespace: ${NAMESPACE}
type: Opaque
stringData:
  HF_TOKEN: "${HF_TOKEN}"
EOF

# Create image pull secret for RHAIIS Preview registry
if [ "${SKIP_PULL_SECRET:-true}" = "false" ]; then
    echo "Creating registry.redhat.io pull secret..."
    oc create secret docker-registry rhaiis-pull-secret \
        --docker-server=registry.redhat.io \
        --docker-username="${RH_REGISTRY_USER}" \
        --docker-password="${RH_REGISTRY_PASSWORD}" \
        -n "${NAMESPACE}" --dry-run=client -o yaml | oc apply -f -
    oc secrets link nemotron-sa rhaiis-pull-secret --for=pull -n "${NAMESPACE}" 2>/dev/null || true
else
    echo -e "${YELLOW}Skipping registry pull secret (credentials not provided)${NC}"
    echo "  If image pull fails, set RH_REGISTRY_USER and RH_REGISTRY_PASSWORD and re-run."
    oc secrets link nemotron-sa rhaiis-pull-secret --for=pull -n "${NAMESPACE}" 2>/dev/null || true
fi
echo ""

# Step 3: Create PVC for model storage
echo "--- Step 3: Creating model storage PVC ---"
oc apply -f "${MANIFEST_DIR}/02-model-pvc.yaml"
echo ""

# Step 4: Create ServingRuntime
echo "--- Step 4: Creating ServingRuntime (${VARIANT^^}) ---"
oc apply -f "${RUNTIME_YAML}"
echo ""

# Step 5: Create InferenceService
echo "--- Step 5: Creating InferenceService (${VARIANT^^}) ---"
oc apply -f "${ISVC_YAML}"
echo ""

# Step 6: Route (deferred)
echo "--- Step 6: Route ---"
echo -e "${YELLOW}Route will be created once the service is ready (by 03-wait-ready.sh).${NC}"
echo ""

echo "============================================"
echo -e "${GREEN} Deployment initiated! (${VARIANT^^})${NC}"
echo "============================================"
echo ""
echo "The model will now be downloaded and loaded. This can take 5-10 minutes"
echo "on first startup (${DOWNLOAD_SIZE} download + model loading + CUDA graph capture)."
echo ""
echo "Monitor progress:"
echo "  ./scripts/03-wait-ready.sh"
echo ""
echo "Or manually:"
echo "  oc get pods -n ${NAMESPACE} -w"
echo "  oc logs -n ${NAMESPACE} -l serving.kserve.io/inferenceservice=${ISVC_NAME} -c kserve-container -f"

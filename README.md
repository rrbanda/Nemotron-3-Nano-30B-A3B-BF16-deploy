# NVIDIA Nemotron-3-Nano-30B-A3B on OpenShift

Deploy NVIDIA's [Nemotron-3-Nano-30B-A3B](https://huggingface.co/collections/nvidia/nvidia-nemotron-v3) on OpenShift using Red Hat OpenShift AI (RHOAI) and KServe, served via the Red Hat AI Inference Server (RHAIIS) Preview image.

This repo provides manifests and scripts for **both variants** of the model:

| Variant | HuggingFace | GPU Memory | Min GPU | Use When |
|---|---|---|---|---|
| **BF16** | [nvidia/NVIDIA-Nemotron-3-Nano-30B-A3B-BF16](https://huggingface.co/nvidia/NVIDIA-Nemotron-3-Nano-30B-A3B-BF16) | ~59 GiB | 1x A100-80GB / H200, or multi-GPU with TP | You have large GPUs (>=80 GB) or multi-GPU nodes |
| **FP8** | [nvidia/NVIDIA-Nemotron-3-Nano-30B-A3B-FP8](https://huggingface.co/nvidia/NVIDIA-Nemotron-3-Nano-30B-A3B-FP8) | ~31 GiB | 1x L40S (SM89+) | You have a single 48 GB GPU with Ada Lovelace+ arch |

> **FP8 variant verified end-to-end** on NVIDIA L40S (46 GiB, SM89) — 30.52 GiB GPU memory, full OpenAI-compatible API.

---

## Table of Contents

- [Model Overview](#model-overview)
- [Choose Your Variant](#choose-your-variant)
- [Container Image](#container-image)
- [Prerequisites](#prerequisites)
- [Quick Start (OpenShift)](#quick-start-openshift)
- [Quick Start (Podman)](#quick-start-podman)
- [Step-by-Step Deployment](#step-by-step-deployment)
- [Testing the Deployment](#testing-the-deployment)
- [Manifest Reference](#manifest-reference)
- [Adapting for Your Hardware](#adapting-for-your-hardware)
- [Troubleshooting](#troubleshooting)
- [Cleanup](#cleanup)

---

## Model Overview

| Property | Value |
|---|---|
| **Model** | NVIDIA Nemotron-3-Nano-30B-A3B |
| **Architecture** | Hybrid Mamba-2 + Transformer MoE |
| **Total Parameters** | 30B |
| **Active Parameters** | 3.5B (6 of 128 experts activated per token) |
| **Layers** | 52 (23 Mamba-2 + 23 MoE + 6 GQA Attention) |
| **Max Context** | Up to 1M tokens (configurable via `--max-model-len`) |
| **Supported Languages** | English, Spanish, French, German, Italian, Japanese |
| **License** | NVIDIA Open Model License |

The model uses a Mixture-of-Experts (MoE) architecture where only 3.5B of the 30B total parameters are active per token, making it efficient at inference despite its large total parameter count. Both BF16 and FP8 variants produce the same model — FP8 is a quantized version that uses less GPU memory at minimal quality cost.

---

## Choose Your Variant

### Decision Flowchart

```
What GPU(s) do you have?
│
├─ 1x H200 (141 GB) or A100-80GB ──────► BF16 with TP=1
├─ 4x H200/A100-80GB on same node ─────► BF16 with TP=4 (highest throughput)
├─ 2x L40S on same node ───────────────► BF16 with TP=2
├─ 1x L40S (46 GB, SM89) ──────────────► FP8 with TP=1 ✅ (verified)
├─ 1x H100 (80 GB, SM90) ──────────────► BF16 with TP=1 (or FP8)
├─ 1x A100-40GB ────────────────────────► Too small for either variant
├─ 1x A10G (23 GB, SM86) ──────────────► Too small, wrong architecture for FP8
└─ 1x T4 (15 GB, SM75) ────────────────► Too small, wrong architecture for FP8
```

### Variant Comparison

| | BF16 | FP8 |
|---|---|---|
| **Model** | `nvidia/NVIDIA-Nemotron-3-Nano-30B-A3B-BF16` | `nvidia/NVIDIA-Nemotron-3-Nano-30B-A3B-FP8` |
| **Weight Size** | ~59 GiB | ~31 GiB |
| **Min Single-GPU VRAM** | 80 GB | 48 GB |
| **Min Compute Capability** | SM80 (Ampere) | **SM89 (Ada Lovelace)** |
| **Quality** | Full precision | Near-identical (quantized) |
| **Manifests** | `05-serving-runtime-bf16.yaml` / `06-inference-service-bf16.yaml` | `03-serving-runtime-fp8.yaml` / `04-inference-service-fp8.yaml` |
| **Deploy command** | `VARIANT=bf16 ./scripts/02-deploy.sh` | `./scripts/02-deploy.sh` (default) |

### Why FP8 Requires SM89+

The FP8 checkpoint uses NVIDIA's `modelopt` quantization format, which has a **hard requirement** for GPU compute capability >= 89. This is an architectural requirement — not a memory issue.

| GPU | Compute | FP8? | BF16? |
|---|---|---|---|
| NVIDIA L40S | SM89 | **Yes** | No (46 GB < 59 GB needed) |
| NVIDIA H100 | SM90 | **Yes** | **Yes** |
| NVIDIA H200 | SM90 | **Yes** | **Yes** |
| NVIDIA A100-80GB | SM80 | No | **Yes** |
| NVIDIA A100-40GB | SM80 | No | No (40 GB < 59 GB) |
| NVIDIA A10G | SM86 | No | No (23 GB < 59 GB) |

---

## Container Image

```
registry.redhat.io/rhaiis-preview/vllm-cuda-rhel9:nvidia-nemotron-v3
```

This is the **RHAIIS (Red Hat AI Inference Server) Preview** image (~12.9 GB), purpose-built for Nemotron v3's hybrid Mamba-2 + Transformer MoE architecture. It ships with vLLM fully compiled with all CUDA dependencies — **no need to build vLLM from source** or deal with `CUDA_HOME` issues.

> **Technology Preview:** This image is for evaluation only. Production workloads should use the official GA release when available.

---

## Prerequisites

1. **OpenShift CLI (`oc`)** installed and logged in as cluster admin
2. **HuggingFace token** with read access to the NVIDIA Nemotron models:
   - [BF16 variant](https://huggingface.co/nvidia/NVIDIA-Nemotron-3-Nano-30B-A3B-BF16)
   - [FP8 variant](https://huggingface.co/nvidia/NVIDIA-Nemotron-3-Nano-30B-A3B-FP8)
3. **GPU node** — see [Choose Your Variant](#choose-your-variant) for minimum requirements
4. **Cluster operators installed:**
   - NVIDIA GPU Operator (tested with 25.3.4)
   - Red Hat OpenShift AI / RHOAI (tested with 3.2.0)
   - KServe CRDs available (`ServingRuntime`, `InferenceService`)
5. **Storage class** — `gp3-csi` is the default; edit `manifests/02-model-pvc.yaml` if yours differs

> **Note:** The RHAIIS Preview image is at `registry.redhat.io`. Most OpenShift clusters have a global pull secret for this registry. If yours doesn't, set `RH_REGISTRY_USER` and `RH_REGISTRY_PASSWORD` before deploying.

---

## Quick Start (OpenShift)

```bash
# 1. Login to OpenShift
oc login <cluster-api-url> --username=admin --password=<password> --insecure-skip-tls-verify=true

# 2. Set your HuggingFace token
export HF_TOKEN="hf_your_token_here"

# 3. Check cluster has GPU and required operators
./scripts/00-check-cluster.sh

# 4. Deploy — picks FP8 by default; set VARIANT=bf16 for BF16
./scripts/02-deploy.sh              # FP8 (default, for L40S/H100/H200)
# VARIANT=bf16 ./scripts/02-deploy.sh   # BF16 (for A100-80GB/H200 or multi-GPU)

# 5. Wait for model to load (creates Route when ready)
./scripts/03-wait-ready.sh

# 6. Run test suite
./scripts/04-test.sh

# 7. Cleanup when done
./scripts/05-cleanup.sh
```

---

## Quick Start (Podman)

### FP8 (single L40S / H100 / H200)

```bash
export HF_TOKEN="hf_your_token_here"

podman run --rm -it \
  --device nvidia.com/gpu=all \
  --shm-size=4g \
  -p 8000:8000 \
  --tmpfs /home/vllm/.cache:rw,exec,uid=2000,gid=2000 \
  --env "HUGGING_FACE_HUB_TOKEN=$HF_TOKEN" \
  --env "HF_HUB_OFFLINE=0" \
  -e HF_HUB_CACHE=/opt/app-root/src/.cache \
  registry.redhat.io/rhaiis-preview/vllm-cuda-rhel9:nvidia-nemotron-v3 \
    --model nvidia/NVIDIA-Nemotron-3-Nano-30B-A3B-FP8 \
    --served-model-name nemotron-nano-v3 \
    --quantization fp8 \
    --kv-cache-dtype fp8 \
    --tensor-parallel-size 1 \
    --max-model-len 4096 \
    --gpu-memory-utilization 0.90 \
    --max-num-seqs 128 \
    --trust-remote-code \
    --host 0.0.0.0 \
    --port 8000
```

### BF16 (single H200/A100-80GB, or multi-GPU with TP)

```bash
export HF_TOKEN="hf_your_token_here"

podman run --rm -it \
  --device nvidia.com/gpu=all \
  --shm-size=4g \
  -p 8000:8000 \
  --tmpfs /home/vllm/.cache:rw,exec,uid=2000,gid=2000 \
  --env "HUGGING_FACE_HUB_TOKEN=$HF_TOKEN" \
  --env "HF_HUB_OFFLINE=0" \
  -e HF_HUB_CACHE=/opt/app-root/src/.cache \
  registry.redhat.io/rhaiis-preview/vllm-cuda-rhel9:nvidia-nemotron-v3 \
    --model nvidia/NVIDIA-Nemotron-3-Nano-30B-A3B-BF16 \
    --served-model-name nemotron-nano-v3 \
    --tensor-parallel-size 1 \
    --max-model-len 8192 \
    --gpu-memory-utilization 0.92 \
    --max-num-seqs 128 \
    --trust-remote-code \
    --host 0.0.0.0 \
    --port 8000
```

> Adjust `--tensor-parallel-size` to match your GPU count (e.g., `4` for 4x H200).

### Test either variant

```bash
curl http://localhost:8000/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"nemotron-nano-v3","messages":[{"role":"user","content":"Hello!"}],"max_tokens":100}'
```

---

## Step-by-Step Deployment

### Step 1: Login to the Cluster

```bash
oc login <cluster-api-url> --username=admin --password=<password> --insecure-skip-tls-verify=true
```

### Step 2: Verify Cluster Prerequisites

```bash
./scripts/00-check-cluster.sh
```

This checks: NVIDIA GPU Operator, RHOAI, KServe CRDs, GPU nodes, and current GPU allocation.

### Step 3: Set Your HuggingFace Token

```bash
export HF_TOKEN="hf_your_token_here"
```

### Step 4: Deploy

```bash
# FP8 (default) — for L40S, H100, H200
./scripts/02-deploy.sh

# BF16 — for A100-80GB, H200, or multi-GPU nodes
VARIANT=bf16 ./scripts/02-deploy.sh
```

The script creates: namespace, service account, secrets, PVC, ServingRuntime, and InferenceService.

### Step 5: Wait for the Model to Load

```bash
./scripts/03-wait-ready.sh
```

Typical first-run timeline (FP8 on L40S):
- **0-2 min:** Image pull (~12.9 GB)
- **2-5 min:** Model download (~35 GiB for FP8, ~60 GiB for BF16)
- **5-6 min:** Weight loading + CUDA graph capture
- **~6 min:** Server ready, route created

Subsequent restarts use cached weights from the PVC (~2-3 min).

### Step 6: Test

```bash
./scripts/04-test.sh
```

---

## Testing the Deployment

### From Outside the Cluster (via Route)

```bash
ROUTE_URL=$(oc get route -n nemotron-deploy -o jsonpath='{.items[0].spec.host}')

# Health check
curl -sk "https://${ROUTE_URL}/health"

# Chat completion
curl -sk "https://${ROUTE_URL}/v1/chat/completions" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "nemotron-nano-v3",
    "messages": [{"role": "user", "content": "Explain what a GPU is in one sentence."}],
    "max_tokens": 100
  }'

# Streaming
curl -sk "https://${ROUTE_URL}/v1/chat/completions" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "nemotron-nano-v3",
    "messages": [{"role": "user", "content": "Count from 1 to 10"}],
    "max_tokens": 100,
    "stream": true
  }'
```

### Standalone Test Scripts

```bash
./tests/test-health.sh      # /health, /metrics, /v1/models, /version
./tests/test-chat.sh         # 5 chat completion test cases
./tests/test-streaming.sh    # SSE streaming + [DONE] termination
```

---

## Manifest Reference

| File | Variant | Description |
|---|---|---|
| `manifests/00-namespace.yaml` | Both | Creates `nemotron-deploy` namespace |
| `manifests/01-sa-and-secrets.yaml` | Both | Service account + HF token secret templates |
| `manifests/02-model-pvc.yaml` | Both | 100Gi PVC for model weight caching |
| `manifests/03-serving-runtime-fp8.yaml` | **FP8** | vLLM config: FP8 quantization, TP=1 |
| `manifests/04-inference-service-fp8.yaml` | **FP8** | KServe InferenceService: 1x L40S GPU |
| `manifests/05-serving-runtime-bf16.yaml` | **BF16** | vLLM config: BF16 full precision, TP=4 |
| `manifests/06-inference-service-bf16.yaml` | **BF16** | KServe InferenceService: 4x GPU |
| `manifests/07-route.yaml` | Both | OpenShift Route template |

---

## Adapting for Your Hardware

### Different GPU Type

Update the InferenceService manifest for your variant:

```bash
# Find your GPU node's product label and taints
oc get nodes -l nvidia.com/gpu.present=true \
  -o custom-columns='NAME:.metadata.name,GPU:.metadata.labels.nvidia\.com/gpu\.product'
oc describe node <gpu-node> | grep -A5 Taints
```

Then edit the `nodeSelector` and `tolerations` in the appropriate InferenceService YAML:

```yaml
nodeSelector:
  nvidia.com/gpu.product: NVIDIA-H100-80GB-HBM3    # match your GPU label
tolerations:
- key: nvidia.com/gpu
  operator: Equal
  value: h100-gpu                                    # match your node taint
  effect: NoSchedule
```

### Different Storage Class

Edit `manifests/02-model-pvc.yaml`:

```yaml
storageClassName: your-storage-class    # default: gp3-csi
```

### Tensor Parallelism

For BF16 on multi-GPU nodes, adjust `--tensor-parallel-size` in `manifests/05-serving-runtime-bf16.yaml` and the GPU count in `manifests/06-inference-service-bf16.yaml`:

```yaml
# ServingRuntime args
- --tensor-parallel-size=2    # match your GPU count per node

# InferenceService resources
nvidia.com/gpu: "2"           # same number
```

---

## Troubleshooting

### Pod stuck in Pending

```bash
oc describe pod -n nemotron-deploy -l serving.kserve.io/inferenceservice
```

- **Untolerated taint**: Add matching `tolerations` — see [Adapting for Your Hardware](#adapting-for-your-hardware)
- **No GPU available**: Check `oc get pods -A` for other GPU workloads
- **PVC not bound**: Check `oc get sc` and update `storageClassName` in the PVC manifest

### FP8: Compute Capability Error

```
ValidationError: The quantization method modelopt is not supported for
the current GPU. Minimum capability: 89. Current capability: 86.
```

Your GPU is SM86 or older. FP8 needs SM89+. Either use BF16 on a bigger GPU, or get an L40S/H100/H200 node.

### CUDA Out of Memory

```
torch.OutOfMemoryError: CUDA out of memory.
```

The model doesn't fit. Options:
1. **Switch variant**: Use FP8 instead of BF16 (half the memory)
2. **Add GPUs**: Use tensor parallelism to split across multiple GPUs
3. **Reduce context**: Lower `--max-model-len` (try 2048 or 1024)
4. **Reduce utilization**: Lower `--gpu-memory-utilization` (try 0.85)

### Image Pull Fails

```bash
export RH_REGISTRY_USER="your-rh-username"
export RH_REGISTRY_PASSWORD="your-rh-password"
./scripts/02-deploy.sh    # will create pull secret automatically
```

### Model Download Timeout

Default is 30 minutes. For slow connections:

```bash
oc patch servingruntime -n nemotron-deploy <runtime-name> --type=merge \
  -p '{"spec":{"builtInAdapter":{"modelLoadingTimeoutMillis":3600000}}}'
```

---

## Cleanup

```bash
./scripts/05-cleanup.sh
```

Deletes the entire `nemotron-deploy` namespace and all resources within it.

---

## Verified Deployment (FP8 on L40S)

The FP8 variant was tested end-to-end on a live cluster:

| Metric | Value |
|---|---|
| Cluster | OpenShift 4.20.0 on AWS (g6e.2xlarge) |
| GPU | NVIDIA L40S, 46 GiB, SM89, Ada Lovelace |
| RHOAI | 3.2.0, GPU Operator 25.3.4 |
| vLLM | 0.11.3+rhai3 (RHAIIS Preview) |
| Model GPU memory | 30.52 GiB |
| Weight download | ~35 GiB in 154 seconds |
| Weight loading | 96 seconds (9 safetensors shards) |
| CUDA graph capture | ~10 seconds |
| Total startup | ~6 minutes |
| Attention backend | FLASHINFER |

---

## Reference Links

- [NVIDIA Nemotron v3 Collection](https://huggingface.co/collections/nvidia/nvidia-nemotron-v3)
- [BF16 Model Card](https://huggingface.co/nvidia/NVIDIA-Nemotron-3-Nano-30B-A3B-BF16)
- [FP8 Model Card](https://huggingface.co/nvidia/NVIDIA-Nemotron-3-Nano-30B-A3B-FP8)
- [RHAIIS Preview Quick Start](https://developers.redhat.com/articles/2025/12/02/run-mistral-large-3-ministral-3-vllm-red-hat-ai)
- [NVIDIA Open Model License](https://www.nvidia.com/en-us/agreements/enterprise-software/nvidia-nemotron-open-model-license/)

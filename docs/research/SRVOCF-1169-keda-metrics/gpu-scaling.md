# SRVOCF-1169: GPU scaling routes and GPU telemetry

Spike: research doc. Companion to [keda-telemetry-sources.md](keda-telemetry-sources.md), covering the GPU TODO items there (GPU workload offering, GPU metrics, GPU node deployment feasibility). Feeds SRVOCF-1171 (MVP metrics validation and gap analysis).

- Jira: https://redhat.atlassian.net/browse/SRVOCF-1169
- Status: in progress (web/doc research done, live PoC pending)
- Scope: KEDA/CMA GPU scaling routes, DCGM GPU metrics for function workloads, GPU node feasibility on OCP 4.22, dev-cluster testing without GPU hardware
- Method: documentation and source research via curl only, no cluster access. Every claim carries its source link in [Sources](#sources). All source URLs verified HTTP 200 on 2026-11-17.

## Summary

1. No GPU scaler exists in upstream KEDA 2.21 [S1], and upstream has rejected a native one for now: reading GPU state needs NVML, i.e. CGO (KEDA builds with `CGO_ENABLED=0`) and node-local access, so the community consensus is an external gRPC scaler [S2].
2. On OCP 4.22 with CMA 2.19.0-4, the only Red Hat-documented GPU-capable route is the **Prometheus trigger against DCGM exporter metrics**. The CMA docs list six triggers (Prometheus, CPU, memory, Kafka, cron, kubernetes-workload) and omit `external` and `metrics-api` [S13], which keeps the external-scaler ecosystem, including [pmady/keda-gpu-scaler](https://github.com/pmady/keda-gpu-scaler), outside the supported surface here.
3. GPU telemetry for function workloads comes from the node-level **DCGM exporter**. Deployed by the GPU Operator it runs with `DCGM_EXPORTER_KUBERNETES=true` [S23], so its series carry `pod`/`namespace`/`container` labels out of the box. Per-function attribution additionally needs opt-in pod-label enrichment (`enablePodLabels`, off by default) [S24][S25] or a kube-state-metrics join.
4. Nothing above requires changes to CMA or KEDA; the requirements are cluster-side (GPU hardware, NFD and GPU Operators [S20][S21], a ClusterPolicy change for pod labels). On our GPU-less dev cluster the full scaling and dashboard logic is testable with a **fake DCGM exporter** serving real series names and label sets [S26][S27][S28].

## 1. GPU scaling routes

### 1.1 Overview

| Route | Signal it scales on | Maturity | Fit on OCP 4.22 + CMA 2.19.0-4 |
|---|---|---|---|
| Prometheus trigger + DCGM | Any PromQL over DCGM series, e.g. `avg(DCGM_FI_DEV_GPU_UTIL{namespace=...})`; `threshold` scales up, `activationThreshold` gates scale-to-zero [S7] | KEDA core, community-maintained; documented by Red Hat for CMA [S13] | **Yes, the only supported route.** CMA docs use OCP monitoring (Thanos querier) as the source; `namespace` parameter mandatory [S13] |
| External gRPC scaler (pmady/keda-gpu-scaler) | KEDA `ExternalScaler` gRPC contract; reads NVML on GPU nodes (utilization, memory, temperature, power, plus vLLM/Triton engine metrics) [S3] | v1.0.2 (2026-10-12), 136 stars, single maintainer; see 1.3 | **No, unsupported.** `external` trigger not documented for CMA [S13]; untested on OpenShift [S4] |
| metrics-api trigger | Any REST endpoint returning a scalar (json/xml/yaml/prometheus), can aggregate across endpoints [S8] | KEDA core since v2.0 [S8] | **No, not documented by CMA** [S13] |
| kubernetes-workload trigger | Count of matching non-terminated pods (or nodes); no GPU signal [S9] | KEDA core since v2.4 [S9] | **Yes, documented** [S13], but coarse presence-based scaling only |
| Native KEDA GPU scaler | n/a | Does not exist; KEDA issue #7538 open (`needs-discussion`), proposer pivoted to an external scaler [S1][S2] | n/a |

NVIDIA ships no KEDA external scaler: the kedacore/external-scalers repo and Artifact Hub have no GPU entries [S12]; pmady/keda-gpu-scaler is the only substantial one found [S3].

### 1.2 Prometheus trigger + DCGM (the reference route)

Microsoft's AKS doc is the clearest end-to-end reference: a ScaledObject with a `prometheus` trigger averaging `DCGM_FI_DEV_GPU_UTIL`, `threshold: '5'`, `activationThreshold: '2'` [S6]. The pattern translates directly to CMA: same trigger, with the OCP Thanos querier as `serverAddress` and `namespace` mandatory [S13]. Two caveats:

- The AKS example filters `{deployment="my-gpu-workload"}` [S6], but `deployment` is not a DCGM label (see 2.3); the portable selectors are `pod`, `namespace`, `container`.
- The CMA docs warn that `minReplicaCount: 0` breaks signals scraped from the scaled app itself [S13]. DCGM is node-level, so GPU series persist at zero replicas, making DCGM a reliable 0->1 activation signal.

Cost: 15-30s path latency (scrape interval 15s [S24] plus `pollingInterval`) [S3][S5].

### 1.3 External scalers

KEDA supports `type: external` triggers over a gRPC contract [S10][S11]; kedacore/external-scalers lists community scalers (none GPU) [S12]. **pmady/keda-gpu-scaler** [S3] is real, current, and substantial:

- DaemonSet on `nvidia.com/gpu.present=true` nodes, reads NVML via `go-nvml`, serves the KEDA gRPC contract; ScaledObject picks `scalerAddress`, a metric or profile (vllm-inference, triton-inference, training, batch, ...), `targetValue`, `activationThreshold` [S3].
- Metrics: `gpu_utilization`, `memory_utilization`, `memory_used_mib`/`_percent`, `temperature`, `power_draw`, PCIe/NVLink throughput, plus vLLM queue depth/KV cache and Triton queue metrics [S3].
- Maintenance: active since 2026-03, v1.0.2 released 2026-10-12, pushed 2026-11-11, 136 stars, Apache-2.0, e2e-tested on real cloud GPU clusters; single-maintainer, community-grade [S3]. The CNCF blog post from the starting points [S5] is by the same author, a design write-up rather than independent validation.

Why it cannot be the answer on OCP 4.22 + CMA 2.19.0-4:

1. **The `external` trigger is outside CMA's documented surface** [S13]. CMA is built on KEDA 2.19, which ships the external scaler, so it plausibly works, but it would be an unsupported configuration. Live verification is the only way to know (PoC candidate, flagged as unsupported).
2. It needs NVML, the NVIDIA runtime/host device mounts and hostPath volumes [S3], i.e. SCC work on OpenShift, and is untested there (supported: OKE, EKS, GKE, AKS, kubeadm) [S4].
3. No multi-node aggregation yet: each scaler pod reports its node only (open issue #142) [S3].
4. Pointless without GPU nodes: the scaler exits on NVML init failure [S4]. Its own tests use an in-repo mock GPU collector for hardware-free development [S4][S5], not a deployable fixture.

## 2. DCGM/GPU metrics inventory

### 2.1 What DCGM exporter is

DCGM exporter exposes NVIDIA DCGM fields in Prometheus text format [S16][S30]; the emitted metrics are chosen by a collector CSV/ConfigMap [S14][S17], default port 9400 [S23]. Name drift: the repo's default CSV now uses canonical names/units (`DCGM_FI_DEV_GPU_UTIL_RATIO`, `DCGM_FI_DEV_FB_USED_BYTES`) [S17], while the docs, vendor examples (Microsoft [S6]) and fake exporters use the legacy percent/MiB names [S14]. What a given version emits must be verified live against `/metrics`; this affects both scaling queries and dashboards.

### 2.2 Metrics relevant to function workloads

From the shipped default set [S14][S17] (legacy names):

| Metric | Meaning | Dashboard use |
|---|---|---|
| `DCGM_FI_DEV_GPU_UTIL` | GPU (SM) utilization, percent | Core utilization |
| `DCGM_FI_DEV_MEM_COPY_UTIL` | Memory controller utilization, percent | Memory pressure |
| `DCGM_FI_DEV_FB_USED` / `_FREE` / `_RESERVED` | Framebuffer used/free/reserved | VRAM |
| `DCGM_FI_DEV_GPU_TEMP` / `DCGM_FI_DEV_MEMORY_TEMP` | Temperatures | Thermal |
| `DCGM_FI_DEV_POWER_USAGE` | Power draw (W) | Power |
| `DCGM_FI_DEV_TOTAL_ENERGY_CONSUMPTION` | Cumulative energy counter | Energy/cost |
| `DCGM_FI_DEV_SM_CLOCK` / `DCGM_FI_DEV_MEM_CLOCK` | Clock frequencies | Clocks |
| `DCGM_FI_PROF_PIPE_TENSOR_ACTIVE`, `DCGM_FI_PROF_GR_ENGINE_ACTIVE`, `DCGM_FI_PROF_DRAM_ACTIVE` | Profiling ratios | AI-workload utilization |
| `DCGM_FI_DEV_NVLINK_BANDWIDTH_TOTAL` | NVLink throughput | Multi-GPU jobs |
| `DCGM_FI_DEV_XID_ERRORS` | Last XID error | Errors |

### 2.3 Labels and per-workload attribution

Label sets from the metrics and command references [S14][S15]:

| Label set | Labels | When present |
|---|---|---|
| GPU entity | `gpu`, `UUID` (or `uuid`), `pci_bus_id`, `device`, `modelName` | Always on GPU samples |
| MIG | `GPU_I_PROFILE`, `GPU_I_ID`, `GPU_CI_ID` | MIG instances |
| Hostname | `hostname` | When hostname collection enabled |
| Pod mapping | `pod`, `namespace`, `container` | With `--kubernetes` / `DCGM_EXPORTER_KUBERNETES=true`; legacy `pod_name`/`pod_namespace`/`container_name` with `--use-old-namespace` |
| Pod UID | `pod_uid` | Opt-in (`--kubernetes-enable-pod-uid`) |
| Pod labels | `pod_label_*` | Opt-in (`--kubernetes-enable-pod-labels`), bounded by allowlist regex |
| DRA | `dra_claim_name`, `dra_claim_namespace`, etc. | With DRA mapping enabled |
| vGPU / HPC | `vgpu`, `hpc_job` | vGPU sharing / HPC job mapping |
| CSV label rows | e.g. `DCGM_FI_DRIVER_VERSION` | Configured as `label` rows in the collector CSV |

Semantics that matter for the functions dashboards:

- The pod mapping comes from the kubelet pod-resources socket, so it reflects device-plugin assignments and exists only while a pod holds that GPU. Time-sliced or MPS-shared GPUs need `--kubernetes-virtual-gpus` [S15].
- Nothing in the default labels identifies a function: `pod` is a pod name. Per-function views need `pod_label_*` enrichment (2.4) or a PromQL join with `kube_pod_labels` on namespace+pod.
- Node attribution (`gpu`, `UUID`, `hostname`, `modelName`) is always present, so a cluster-wide GPU fleet view needs no configuration.

### 2.4 Deployment on OpenShift

DCGM exporter is a GPU Operator operand, enabled by default [S24]. The operator-rendered DaemonSet runs with `DCGM_EXPORTER_KUBERNETES=true` and listens on :9400 [S23], mounts the kubelet pod-resources socket, ships a ServiceMonitor (15s) when the Prometheus Operator CRDs are served, and keeps `enablePodLabels`/`enablePodUID` off by default (enabling either makes the operator create a cluster-scoped pod-read ClusterRole; `podLabelAllowlistRegex` bounds cardinality) [S24]. Standalone Helm deployment exists [S16][S30], but on OpenShift the GPU Operator path is the supported one.

## 3. OpenShift GPU monitoring setup

What the GPU Operator provides on OCP 4.22 [S18][S19][S21]:

- The full GPU stack as operands: driver containers, container toolkit, device plugin, DCGM + exporter, GPU Feature Discovery, MIG manager, validators [S18]; the `nvidia-dcgm-exporter-*` DaemonSet lands on GPU nodes by default [S21].
- Install: NFD Operator first (labels GPU nodes `feature.node.kubernetes.io/pci-10de.present=true`) [S20], then the certified `gpu-operator-certified` operator from the Red Hat catalog, then a ClusterPolicy; defaults suffice, `ready` in 10-20 minutes [S21].
- Support: GPU Operator 26.7.x on RHCOS 4.18-4.22 [S18]; GPUs T4, V100, L4, L40s, A10, A100, H100, H200 on AWS/Azure/GCP/OCI or bare metal [S18].
- Collection: the operator namespace needs `openshift.io/cluster-monitoring=true` (auto-set in the suggested `nvidia-gpu-operator` namespace) [S21]; series then appear under Observe -> Metrics [S13].
- Dashboards: NVIDIA's Grafana-format DCGM dashboard loads into the OCP console as a ConfigMap in `openshift-config-managed` (temperature, power, clocks, utilization, memory, tensor-core panels) [S22][S31].

So GPU telemetry on OCP is solved once there is a data center GPU in a worker node and the two certified operators are installed; the functions dashboards would query the same DCGM series, restricted by namespace/pod as per 2.3.

## 4. Dev-cluster feasibility (no GPU hardware)

A GPU is required for the real stack, not for testing the scaling logic, queries and dashboards:

1. **Fake DCGM exporter** ([crazytaxii/fake-dcgm-exporter](https://github.com/crazytaxii/fake-dcgm-exporter)): simulates 8 GPUs, serves legacy `DCGM_FI_*` series on :9400 with the full label set, maps GPUs to pods via config (`workloads: [{podName, namespace, gpus}]`); assigned GPUs report `DCGM_FI_DEV_GPU_UTIL` 25, unassigned 0, enough to exercise activation and scale-to-zero [S26][S27]. Ship as Deployment+Service, scrape via user-workload monitoring or point the CMA Prometheus trigger at it directly [S7]. Small, low-activity project: a dev fixture, not a product.
2. **DCGM injection framework** ([saiakhil2012/dcgm-fake-gpu-exporter](https://github.com/saiakhil2012/dcgm-fake-gpu-exporter)): 1-16 fake GPUs with 7 behavior profiles (stable, spike, degrading, faulty, chaos, wave) using DCGM's injection APIs [S28], gated by `DCGM_ENABLE_INJECTION_APIS=1` [S29] and dcgm-exporter's `--fake-gpus` [S15]. Heavier, useful when behavior over time matters.
3. **pmady mock collector**: in-repo Go mock for that scaler's own tests, not a cluster fixture [S4].

Recommended dev plan (no GPU Operator needed; it would sit idle with its DaemonSets at 0/0 since NFD finds no `pci-10de` nodes [S20]): deploy the fake exporter attributing GPUs to our sample function pods; add a dummy GPU-function Deployment (no real `nvidia.com/gpu` limit, which would strand it Pending [S6]) plus a ScaledObject with a `prometheus` trigger on `DCGM_FI_DEV_GPU_UTIL` and an `activationThreshold`; drive the fake utilization up/down and observe CMA scaling, `keda_scaler_metrics_value`, external metrics reads, and dashboard queries.

Not validated this way: real metric names/units of the operator-shipped dcgm-exporter (2.1 drift), GPU Operator integration on OpenShift, and GPU scheduling. Those need one real GPU node.

## 5. Gaps and limitations

1. **No supported GPU-aware scaler on OCP.** Only the Prometheus trigger over DCGM is CMA-documented [S13], and it adds 15-30s scrape latency to the scaling path [S3]. Purpose-built external scalers need the undocumented `external` trigger; upstream has no native scaler [S1][S2].
2. **Per-function GPU attribution is opt-in.** Default labels give `pod`/`namespace`/`container` [S14][S23]; identifying a series as function X needs `enablePodLabels` + allowlist on the ClusterPolicy (off by default, cluster-scoped pod read [S24][S25]) or a query-side join with kube-state-metrics. The ClusterPolicy change is a deployment-level change outside the functions plugin.
3. **Attribution only exists while a pod holds the GPU** (device-plugin assignment); shared GPUs need `--kubernetes-virtual-gpus` [S15]. At scale-to-zero the pods vanish, so GPU series persist but lose their `pod` label; dashboards must read "GPU idle, unattributed" as the zero-replica state, not as missing data.
4. **Scale-to-zero works, cold start is the cost.** A DCGM-backed `activationThreshold` survives zero replicas (unlike app-served metrics [S13]), but a GPU function's 0->1 includes scheduling, CUDA/driver init and (for model serving) model load; `cooldownPeriod`/`idleReplicaCount` tuning matters more than for CPU functions.
5. **Function deployment changes for GPU functions**: `nvidia.com/gpu` limits, GPU-node scheduling (selectors/tolerations), and function-identifying pod labels for the DCGM enrichment or the kube-state-metrics join.
6. **Metric-name drift** between dcgm-exporter versions [S6][S14][S17]; dashboards and ScaledObject queries must pin to what the running exporter emits.
7. **pmady/keda-gpu-scaler specifics**: no multi-node aggregation [S3], OpenShift untested [S4], single maintainer.

## Sources

All URLs verified HTTP 200 on 2026-11-17.

- [S1] KEDA docs 2.21, scaler list (no GPU scaler, no `nvidia`/`gpu` entries): https://keda.sh/docs/2.21/scalers/
- [S2] KEDA issue #7538, *Suggest a new scaler: NVIDIA GPU / AI Inference Metrics* (open, needs-discussion; maintainer discussion of CGO/node-locality constraints; pivot to external scaler): https://github.com/kedacore/keda/issues/7538
- [S3] pmady/keda-gpu-scaler README (architecture, metrics, profiles, prerequisites, multi-node limitation #142, comparison table; repo stats: v1.0.2 2026-10-12, 136 stars): https://github.com/pmady/keda-gpu-scaler and https://github.com/pmady/keda-gpu-scaler/releases/latest
- [S4] pmady/keda-gpu-scaler FAQ (NVML/libnvidia-ml.so requirement, mock collector for GPU-less development, scale-to-zero, tested distributions): https://github.com/pmady/keda-gpu-scaler/blob/main/docs/FAQ.md
- [S5] CNCF blog, *GPU autoscaling on Kubernetes with KEDA: Building an external scaler* (Pavan Madduri, 2026-05-27; design rationale, mock-collector e2e testing without GPUs): https://www.cncf.io/blog/2026/05/27/gpu-autoscaling-on-kubernetes-with-keda-building-an-external-scaler/
- [S6] Microsoft Learn, *Autoscale GPU workloads on AKS using DCGM metrics and KEDA* (Prometheus trigger on `DCGM_FI_DEV_GPU_UTIL`, threshold/activationThreshold, sample workload, cluster-autoscaler interplay): https://learn.microsoft.com/en-us/azure/aks/autoscale-gpu-workloads-with-keda
- [S7] KEDA docs 2.21, Prometheus scaler (query/threshold/activationThreshold, OCP monitoring usage): https://keda.sh/docs/2.21/scalers/prometheus/
- [S8] KEDA docs 2.21, Metrics API scaler (formats incl. prometheus, endpoint aggregation): https://keda.sh/docs/2.21/scalers/metrics-api/
- [S9] KEDA docs 2.21, Kubernetes Workload scaler (podSelector, value, groupByNode): https://keda.sh/docs/2.21/scalers/kubernetes-workload/
- [S10] KEDA docs 2.21, External trigger (scalerAddress, TLS): https://keda.sh/docs/2.21/scalers/external/
- [S11] KEDA docs 2.21, External Scalers concept (gRPC contract, Scaler/PushScaler interfaces, community pointer): https://keda.sh/docs/2.21/concepts/external-scalers/
- [S12] kedacore/external-scalers, external scaler community repo (no GPU scaler listed; Artifact Hub pointer): https://github.com/kedacore/external-scalers
- [S13] Red Hat, *Automatically scaling pods with the Custom Metrics Autoscaler Operator*, OCP 4.22 (CMA 2.19.0-4): trigger list ("currently supports the Prometheus, CPU, memory, Apache Kafka, and cron triggers", plus kubernetes-workload section 3.4.6), Prometheus trigger with OCP monitoring, min-replicas-0 warning for app-served metrics, Operator metrics: https://docs.redhat.com/en/documentation/openshift_container_platform/4.22/html/nodes/automatically-scaling-pods-with-the-custom-metrics-autoscaler-operator
- [S14] NVIDIA DCGM docs, *DCGM Exporter Metrics* (shipped default/optional metrics with legacy-to-canonical name mapping, exporter labels incl. pod mapping, pod_label_*, DRA): https://docs.nvidia.com/datacenter/dcgm/latest/reference/dcgm-exporter-metrics.html
- [S15] NVIDIA DCGM docs, *dcgm-exporter command reference* (Kubernetes settings: `-k/--kubernetes`, `--kubernetes-virtual-gpus`, `--kubernetes-enable-pod-labels`, allowlist regex; `--fake-gpus`): https://docs.nvidia.com/datacenter/dcgm/latest/reference/command-line-reference/dcgm-exporter.html
- [S16] NVIDIA/dcgm-exporter repo (Helm deployment, default metric definitions pointer): https://github.com/NVIDIA/dcgm-exporter
- [S17] NVIDIA/dcgm-exporter, default collector CSV on main (canonical names: `DCGM_FI_DEV_GPU_UTIL_RATIO`, `DCGM_FI_DEV_FB_USED_BYTES`, etc.): https://github.com/NVIDIA/dcgm-exporter/blob/main/etc/default-counters.csv
- [S18] NVIDIA GPU Operator docs, *Platform Support* (26.7.x supported, RHCOS 4.18-4.22, OpenShift GPUs T4/V100/L4/L40s/A10/A100/H100/H200, component matrix incl. DCGM Exporter v4.6.x-4.8.x, NFD v0.19.0): https://docs.nvidia.com/datacenter/cloud-native/gpu-operator/latest/platform-support.html
- [S19] NVIDIA GPU Operator on Red Hat OpenShift Container Platform, docs index: https://docs.nvidia.com/datacenter/cloud-native/openshift/latest/index.html
- [S20] NVIDIA OCP docs, *Installing the Node Feature Discovery Operator on OpenShift* (prerequisite, `feature.node.kubernetes.io/pci-10de.present=true` labeling): https://docs.nvidia.com/datacenter/cloud-native/openshift/latest/install-nfd.html
- [S21] NVIDIA OCP docs, *Installing the NVIDIA GPU Operator on OpenShift* (certified operator `gpu-operator-certified`, ClusterPolicy, default operand pods incl. `nvidia-dcgm-exporter-*`, cluster-monitoring label requirement): https://docs.nvidia.com/datacenter/cloud-native/openshift/latest/install-gpu-ocp.html
- [S22] NVIDIA OCP docs, *Enabling the GPU Monitoring Dashboard* (DCGM exporter as GPU Operator telemetry source, ConfigMap dashboard in `openshift-config-managed`, default graphs): https://docs.nvidia.com/datacenter/cloud-native/openshift/latest/enable-gpu-monitoring-dashboard.html
- [S23] NVIDIA/gpu-operator, dcgm-exporter DaemonSet asset (`DCGM_EXPORTER_KUBERNETES=true`, `DCGM_EXPORTER_LISTEN=:9400`, kubelet pod-resources socket mount, privileged): https://github.com/NVIDIA/gpu-operator/blob/main/assets/state-dcgm-exporter/0800_daemonset.yaml
- [S24] NVIDIA/gpu-operator, Helm values (dcgmExporter enabled by default, ServiceMonitor enabled 15s, enablePodLabels/enablePodUID opt-in with ClusterRole creation, podLabelAllowlistRegex): https://github.com/NVIDIA/gpu-operator/blob/main/deployments/gpu-operator/values.yaml
- [S25] NVIDIA/gpu-operator, ClusterPolicy CRD (`dcgmExporter.args`, `config.name`, `enablePodLabels`, `enablePodUID`): https://github.com/NVIDIA/gpu-operator/blob/main/deployments/gpu-operator/crds/nvidia.com_clusterpolicies.yaml
- [S26] crazytaxii/fake-dcgm-exporter (simulated DCGM exporter, 8 GPUs, config-driven pod/namespace attribution, port 9400): https://github.com/crazytaxii/fake-dcgm-exporter
- [S27] crazytaxii/fake-dcgm-exporter, metrics template (legacy `DCGM_FI_*` series with gpu/UUID/device/modelName/Hostname/pod/namespace/container labels, GPU_UTIL 0/25 by assignment): https://github.com/crazytaxii/fake-dcgm-exporter/blob/main/pkg/dcgm/metrics.go
- [S28] saiakhil2012/dcgm-fake-gpu-exporter (DCGM injection framework, 1-16 GPUs, 7 behavior profiles): https://github.com/saiakhil2012/dcgm-fake-gpu-exporter
- [S29] NVIDIA DCGM docs, *nv-hostengine command reference* (`DCGM_ENABLE_INJECTION_APIS` env var gating cache injection and fake-entity creation): https://docs.nvidia.com/datacenter/dcgm/latest/reference/command-line-reference/nv-hostengine.html
- [S30] NVIDIA DCGM docs, *Install DCGM Exporter* (deployment, configuration, verification): https://docs.nvidia.com/datacenter/dcgm/latest/installation/install-dcgm-exporter.html
- [S31] NVIDIA/dcgm-exporter, checked-in Grafana dashboard JSON (referenced by the OCP dashboard procedure): https://github.com/NVIDIA/dcgm-exporter/raw/main/grafana/dcgm-exporter-dashboard.json

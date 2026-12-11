# SRVOCF-1169: GPU scaling routes and GPU telemetry

Spike: research doc. Companion to [keda-telemetry-sources.md](keda-telemetry-sources.md), covering the GPU TODO items there (GPU workload offering, GPU metrics, GPU node deployment feasibility). Feeds SRVOCF-1171 (MVP metrics validation and gap analysis).

- Jira: https://redhat.atlassian.net/browse/SRVOCF-1169
- Status: in progress (web/doc research done, live PoC pending)
- Scope: KEDA/CMA GPU scaling routes, DCGM GPU metrics for function workloads, GPU node feasibility on OCP 4.22, dev-cluster testing without GPU hardware
- Method: documentation and source research via curl only, no cluster access. Every claim carries its source link in [Sources](#sources). All source URLs verified HTTP 200 on 2026-11-17.

## Summary

1. There is no GPU scaler in upstream KEDA 2.21 [S1], and upstream has rejected adding a native one for now: reading GPU state requires NVML, which needs CGO (KEDA builds with `CGO_ENABLED=0`) and node-local hardware access, so the community consensus is an external gRPC scaler instead [S2].
2. On OCP 4.22 with CMA 2.19.0-4, the only Red Hat-documented GPU-capable route is the **Prometheus trigger against DCGM exporter metrics**. The CMA docs list exactly six triggers (Prometheus, CPU, memory, Kafka, cron, kubernetes-workload) and do not document the `external` (or `metrics-api`) trigger types [S13], which blocks the external-scaler ecosystem, including the starting-point [pmady/keda-gpu-scaler](https://github.com/pmady/keda-gpu-scaler), from being more than an unsupported experiment here.
3. GPU telemetry for function workloads comes from the node-level **DCGM exporter**. When deployed by the NVIDIA GPU Operator it runs with `DCGM_EXPORTER_KUBERNETES=true` by default [S23], so its Prometheus series carry `pod`, `namespace`, and `container` labels out of the box. Per-function attribution (joining a DCGM series to a specific function) additionally needs opt-in pod-label enrichment (`enablePodLabels`, off by default) [S24][S25] or a join through kube-state-metrics.
4. None of this requires changes to CMA or KEDA. What it requires is cluster-side: NVIDIA GPU hardware, the NFD and GPU Operators [S20][S21], and, for per-function labeling, a ClusterPolicy change. On our GPU-less dev cluster, the full scaling and dashboard logic can be tested with a **fake DCGM exporter** that serves real series names and label sets [S26][S27][S28].

## 1. GPU scaling routes

### 1.1 Overview

| Route | Signal it scales on | Maturity / maintenance | Fit on OCP 4.22 + CMA 2.19.0-4 |
|---|---|---|---|
| Prometheus trigger + DCGM metrics | Any PromQL over DCGM series, e.g. `avg(DCGM_FI_DEV_GPU_UTIL{namespace=...})`; `threshold` scales up, `activationThreshold` gates scale-to-zero [S7] | KEDA core scaler since v1.0, maintained by the KEDA community; documented and supported by Red Hat for CMA [S13] | **Yes, the only supported route.** CMA docs use OCP monitoring (Thanos querier) as the Prometheus source; `namespace` parameter is mandatory with OCP monitoring [S13] |
| External gRPC scaler (e.g. pmady/keda-gpu-scaler) | Metric served over KEDA's `ExternalScaler` gRPC contract; the pmady scaler reads NVML directly on GPU nodes (SM utilization, memory, temperature, power, plus vLLM/Triton engine metrics) [S3] | pmady/keda-gpu-scaler: v1.0.2 (2026-10-12), 136 stars, single maintainer, active since 2026-03, Apache-2.0 [S3]; see 1.3 | **No, not supported.** CMA does not document the `external` trigger type [S13]; also untested on OpenShift (tested on OKE/EKS/GKE/AKS/kubeadm) [S4] |
| metrics-api trigger | Any REST endpoint returning a scalar (json/xml/yaml/prometheus formats), e.g. a service that computes a GPU-derived value; can aggregate across service endpoints [S8] | KEDA core scaler since v2.0, community-maintained [S8] | **No, not documented by CMA** (not in the CMA trigger list [S13]) |
| kubernetes-workload trigger | Count of matching non-terminated pods (or distinct nodes hosting them); no GPU signal, scales on workload presence [S9] | KEDA core scaler since v2.4, community-maintained [S9] | **Yes, documented** (CMA docs section 3.4.6 [S13]). Coarse: only useful for indirect, presence-based scaling |
| Native KEDA GPU scaler | n/a | Does not exist in 2.21 [S1]; proposal in KEDA issue #7538 is open (`needs-discussion`), and the proposer pivoted to an external scaler because of the CGO and node-locality constraints [S2] | n/a, and CMA lags upstream by ~2 minors anyway |

NVIDIA itself ships no KEDA external scaler: the kedacore external-scalers community repo [S12] and an Artifact Hub search for GPU scalers both come up empty; the only substantial GPU external scaler found is pmady/keda-gpu-scaler [S3].

### 1.2 Prometheus trigger + DCGM (the reference route)

Microsoft's AKS documentation is the clearest end-to-end reference for this pattern: a ScaledObject with a `prometheus` trigger whose `query` averages `DCGM_FI_DEV_GPU_UTIL` for the workload, `threshold: '5'` and `activationThreshold: '2'` [S6]. The pattern translates directly to CMA: the CMA docs document the same trigger with the OCP monitoring stack (Thanos querier at `https://thanos-querier.openshift-monitoring.svc.cluster.local:9092`) as `serverAddress`, with `namespace` mandatory for namespaced queries [S13].

Two caveats from that reference:

- The AKS example filters with `{deployment="my-gpu-workload"}` [S6]. A `deployment` label is not one of the labels DCGM exporter emits (see 2.2); the portable selectors are `pod`, `namespace`, `container`. On our cluster the query would be e.g. `avg(DCGM_FI_DEV_GPU_UTIL{namespace="<fn-ns>"})`, or pod-based and joined downstream.
- The CMA docs warn that if Prometheus collects metrics from the scaled application itself, `minReplicaCount: 0` breaks the signal (no pods, no metrics) [S13]. DCGM does not have this problem: it is a node-level exporter, so GPU series persist while the workload is at zero replicas. This makes DCGM a reliable 0->1 activation signal.

Path latency is the known cost of this route: metric freshness is bounded by the scrape interval (GPU Operator ServiceMonitor default 15s [S24]) plus the trigger's `pollingInterval`, roughly 15-30s end to end [S3][S5].

### 1.3 External scalers, incl. the pmady starting point

KEDA (and therefore, in principle, any KEDA-based build) supports `type: external` triggers: KEDA acts as gRPC client and calls `IsActive`, `GetMetricSpec`, `GetMetrics` on any service implementing the `externalscaler.proto` contract [S10][S11]. The kedacore/external-scalers repo lists community scalers (none GPU-related) and points to Artifact Hub for the rest [S12].

**pmady/keda-gpu-scaler** [S3] is real, current, and more substantial than a typical blog toy:

- A DaemonSet on nodes labeled `nvidia.com/gpu.present=true` reads GPU metrics via NVML (`go-nvml`) and serves the KEDA external-scaler gRPC interface; the ScaledObject picks `scalerAddress`, a metric or a profile (vllm-inference, triton-inference, training, batch, ...), `targetValue`, and `activationThreshold` for scale-to-zero [S3].
- Metrics: `gpu_utilization`, `memory_utilization`, `memory_used_mib`/`_percent`, `temperature`, `power_draw`, PCIe/NVLink throughput, plus vLLM queue depth and KV cache usage and Triton queue metrics from the engines' own `/metrics` endpoints [S3].
- Maintenance: created 2026-03, latest release v1.0.2 on 2026-10-12, pushed 2026-11-11, 136 stars, 35 forks, Apache-2.0, DOI-registered, e2e tests on real cloud GPU clusters (Terratest, manual and billed) [S3]. Single-maintainer project; treat as community-grade despite the polish.
- The CNCF blog post from the starting points [S5] is by the same author (Pavan Madduri) and is effectively the project's design write-up, not independent validation.

Why it cannot be the answer on OCP 4.22 + CMA 2.19.0-4:

1. **The `external` trigger is not documented for CMA.** The CMA 4.22 docs state "The custom metrics autoscaler currently supports the Prometheus, CPU, memory, Apache Kafka, and cron triggers" and additionally document the kubernetes-workload trigger; there is no external-scaler section anywhere on the page [S13]. CMA is built on upstream KEDA 2.19, which ships the external scaler, so the trigger plausibly works at runtime, but it is outside Red Hat's documented and supported surface. Using it would be an unsupported configuration; live verification is the only way to know (PoC candidate, flagged as unsupported).
2. It is a DaemonSet needing NVML (`libnvidia-ml.so`), the NVIDIA runtime class or host device mounts, and hostPath volumes [S3]; on OpenShift that also means SCC work. Untested on OpenShift (supported list: OKE, EKS, GKE, AKS, vanilla kubeadm) [S4].
3. Multi-node clusters are not aggregated yet: each scaler pod reports its node only, so you need one ScaledObject per node or node selectors (open issue #142) [S3].
4. It is pointless without GPU nodes anyway: the scaler exits immediately when NVML initialization fails [S4].

Its own tests use a mock GPU collector (`pkg/gpu/mock.go`) so the gRPC path can be developed without hardware [S4][S5]; that mock is in-repo for its unit/e2e suites, not a deployable dev-cluster fixture.

## 2. DCGM/GPU metrics inventory

### 2.1 What DCGM exporter is

DCGM exporter exposes NVIDIA Data Center GPU Manager (DCGM) fields in Prometheus text format [S16][S30]. The metrics it emits are chosen by a collector CSV/ConfigMap; the shipped default set plus optional rows are documented in the NVIDIA DCGM reference [S14], and the default CSV lives in the repo [S17]. Default listen port is 9400 [S23].

Note on names: the current default CSV in the repo uses canonical field names (`DCGM_FI_DEV_GPU_UTIL_RATIO`, `DCGM_FI_DEV_FB_USED_BYTES`, ratio/bytes units) [S17], while the NVIDIA docs' "shipped default metrics" table lists the legacy configured names (`DCGM_FI_DEV_GPU_UTIL`, `DCGM_FI_DEV_FB_USED`) mapped to canonical fields [S14], and vendor examples (Microsoft [S6], Grafana dashboards) still use the legacy names. Which names and units a given dcgm-exporter version emits must be verified live against `/metrics`; this affects both scaling queries and dashboards.

### 2.2 Metrics relevant to function workloads

From the shipped default set [S14][S17] (legacy names, most commonly referenced):

| Metric | Meaning | Dashboard use |
|---|---|---|
| `DCGM_FI_DEV_GPU_UTIL` | GPU (SM) utilization, percent | Core utilization panel |
| `DCGM_FI_DEV_MEM_COPY_UTIL` | Memory controller utilization, percent | Memory pressure panel |
| `DCGM_FI_DEV_FB_USED` / `DCGM_FI_DEV_FB_FREE` / `DCGM_FI_DEV_FB_RESERVED` | Framebuffer memory used/free/reserved | VRAM panel |
| `DCGM_FI_DEV_GPU_TEMP` / `DCGM_FI_DEV_MEMORY_TEMP` | GPU/memory temperature | Thermal panel |
| `DCGM_FI_DEV_POWER_USAGE` | Power draw in W | Power panel |
| `DCGM_FI_DEV_TOTAL_ENERGY_CONSUMPTION` | Cumulative energy counter | Energy/cost accounting |
| `DCGM_FI_DEV_SM_CLOCK` / `DCGM_FI_DEV_MEM_CLOCK` | Clock frequencies | Clock panel |
| `DCGM_FI_PROF_PIPE_TENSOR_ACTIVE`, `DCGM_FI_PROF_GR_ENGINE_ACTIVE`, `DCGM_FI_PROF_DRAM_ACTIVE` | Profiling ratios (tensor pipe, graphics engine, DRAM) | AI-workload utilization |
| `DCGM_FI_DEV_NVLINK_BANDWIDTH_TOTAL` | NVLink throughput | Multi-GPU jobs |
| `DCGM_FI_DEV_XID_ERRORS` | Last XID error | Error panel |

### 2.3 Labels and per-workload attribution

DCGM series labels, from the metrics reference [S14] and command reference [S15]:

| Label set | Labels | When present |
|---|---|---|
| GPU entity labels | `gpu`, `UUID` (or `uuid`), `pci_bus_id`, `device`, `modelName` | Always on GPU samples |
| MIG labels | `GPU_I_PROFILE`, `GPU_I_ID`, `GPU_CI_ID` | MIG instances |
| Hostname | `hostname` | When hostname collection enabled (omit with `--no-hostname`) |
| Kubernetes pod mapping | `pod`, `namespace`, `container` | With `--kubernetes` / `DCGM_EXPORTER_KUBERNETES=true`, when kubelet pod-resources mapping succeeds; legacy names `pod_name`/`pod_namespace`/`container_name` with `--use-old-namespace` |
| Pod UID | `pod_uid` | Opt-in (`--kubernetes-enable-pod-uid`) |
| Pod labels | `pod_label_*` | Opt-in (`--kubernetes-enable-pod-labels`), filtered by `--kubernetes-pod-label-allowlist-regex` |
| DRA | `dra_claim_name`, `dra_claim_namespace`, `dra_driver_name`, `dra_pool_name`, `dra_device_name`, `dra_mig_profile`, `dra_mig_device_uuid` | With DRA mapping enabled |
| vGPU / HPC | `vgpu`, `hpc_job` | vGPU sharing paths / HPC job mapping dir |
| CSV label rows | e.g. `DCGM_FI_DRIVER_VERSION` | Configured as `label` type rows in the collector CSV |

Attribution semantics that matter for the functions dashboards:

- The pod mapping is built from the kubelet pod-resources socket, i.e. it reflects device-plugin GPU assignments. A series carries `pod`/`namespace`/`container` only while a pod currently holds that GPU. For time-sliced or MPS-shared GPUs, attribution needs `--kubernetes-virtual-gpus` [S15].
- Nothing in the default label set identifies a function: `pod` is a pod name, not a function name or the func-CLI labels. Per-function views therefore need either opt-in `pod_label_*` enrichment (see 2.4) or a PromQL join with kube-state-metrics (`kube_pod_labels`) on namespace+pod.
- Node-level attribution (`gpu`, `UUID`, `Hostname`, `modelName`) is always present, so a cluster-wide GPU fleet view works with zero extra configuration.

### 2.4 Deployment on OpenShift: how DCGM exporter gets there

DCGM exporter is an operand of the NVIDIA GPU Operator, enabled by default (`dcgmExporter.enabled: true`) [S24]. The operator-rendered DaemonSet runs with:

- `DCGM_EXPORTER_KUBERNETES=true` (pod mapping on by default) and `DCGM_EXPORTER_LISTEN=:9400` [S23],
- the kubelet pod-resources socket mounted read-only at `/var/lib/kubelet/pod-resources` [S23],
- a ServiceMonitor enabled by default (15s interval, 10s timeout) when the Prometheus Operator CRDs are served [S24],
- `enablePodLabels`/`enablePodUID` off by default; enabling either makes the operator create a cluster-scoped ClusterRole for pods get/list/watch, and `podLabelAllowlistRegex` bounds cardinality [S24].

Standalone deployment (Helm chart in the dcgm-exporter repo, without the GPU Operator) is also documented [S16][S30], but on OpenShift the GPU Operator path is the supported one (section 3).

## 3. OpenShift GPU monitoring setup

What the NVIDIA GPU Operator provides on OCP 4.22 [S18][S19][S21]:

- Full GPU stack as operands: NVIDIA driver containers, container toolkit, device plugin, DCGM + DCGM exporter, GPU Feature Discovery, MIG manager, validators [S18]. DCGM exporter is deployed by default on GPU nodes (verified by the install output: `nvidia-dcgm-exporter-*` DaemonSet, node label `nvidia.com/gpu.deploy.dcgm-exporter=true`) [S21].
- Installation on OpenShift: NFD Operator first (Red Hat-provided, labels GPU nodes `feature.node.kubernetes.io/pci-10de.present=true`) [S20], then the NVIDIA GPU Operator from the Red Hat Software Catalog / certified-operators source (`gpu-operator-certified`), then a ClusterPolicy; defaults are sufficient, state becomes `ready` in 10-20 minutes [S21].
- Platform support: RHCOS 4.18 through 4.22 with GPU Operator 26.7.x (current supported release) [S18]. Supported GPUs on OpenShift (AWS/Azure/GCP/OCI VM or bare metal): T4, V100, L4, L40s, A10, A100, H100, H200 [S18].
- Metrics collection: the namespace hosting the GPU Operator needs `openshift.io/cluster-monitoring=true` for platform Prometheus to scrape DCGM and node-status metrics; auto-set when installed in the suggested `nvidia-gpu-operator` namespace [S21]. Metrics are then queryable in the OCP console under Observe -> Metrics [S13].
- Console dashboards: NVIDIA ships a Grafana-format DCGM dashboard that can be loaded into the OCP console as a ConfigMap in `openshift-config-managed` with the `console.openshift.io/dashboard=true` label; default panels: GPU temperature, power, SM clocks, utilization, framebuffer memory, tensor-core utilization [S22][S31]. OCP 4.10+ [S22].

So: GPU telemetry on OCP is a solved problem once you have (a) an NVIDIA data center GPU in a worker node and (b) two certified operators installed. The functions dashboards would query the same DCGM series the NVIDIA dashboard uses, restricted by namespace/pod labels as per 2.3.

## 4. Dev-cluster feasibility (no GPU hardware)

A GPU is required to run the real stack, but not to test the scaling logic, queries, and dashboards. Established test approaches:

1. **Fake DCGM exporter serving real series names.** [crazytaxii/fake-dcgm-exporter](https://github.com/crazytaxii/fake-dcgm-exporter) simulates 8 GPUs (A100 default, RTX 4090, A800), serves the legacy `DCGM_FI_*` series on port 9400 with the full label set (`gpu`, `UUID`, `device`, `modelName`, `Hostname`, `DCGM_FI_DRIVER_VERSION`, `container`, `namespace`, `pod`), and maps GPUs to pods via config (`workloads: [{podName, namespace, gpus}]`) [S26][S27]. Unassigned GPUs report `DCGM_FI_DEV_GPU_UTIL` 0, assigned ones 25 [S27], which is enough to exercise activation and scale-to-zero. Ship it as a Deployment+Service in a dev namespace, scrape it with user-workload monitoring (or point the CMA Prometheus trigger's `serverAddress` straight at it [S7]), and the whole CMA -> Prometheus -> ScaledObject -> HPA chain runs without hardware. Small project, low maintenance (last activity 2024-2025); it is a dev fixture, not a product.
2. **DCGM injection framework.** [saiakhil2012/dcgm-fake-gpu-exporter](https://github.com/saiakhil2012/dcgm-fake-gpu-exporter) simulates 1-16 GPUs with 7 behavior profiles (stable, spike, degrading, faulty, chaos, wave) using DCGM's own injection APIs [S28]. DCGM's host engine gates injection and fake-entity creation behind `DCGM_ENABLE_INJECTION_APIS=1` [S29], and dcgm-exporter itself accepts fake entities with `--fake-gpus` [S15]. Heavier than option 1, useful if behavior over time matters.
3. **pmady scaler mock collector.** Only for developing that scaler itself; in-repo Go mock, not a cluster fixture [S4].

Recommended dev-cluster plan (no GPU Operator needed; it would just sit idle with all GPU daemonsets at 0/0 since NFD finds no `pci-10de` nodes [S20]):

- Deploy the fake DCGM exporter with a config that attributes GPUs to our sample function pods (namespaces, pod names, one "function" per workload).
- Deploy a dummy GPU-function Deployment (no real `nvidia.com/gpu` limit; that would strand it Pending [S6]) plus a ScaledObject with a `prometheus` trigger querying `DCGM_FI_DEV_GPU_UTIL` from the fake exporter, with an `activationThreshold` to demo scale-to-zero.
- Edit the fake exporter's config (or values) to drive utilization up/down and observe CMA scaling, `keda_scaler_metrics_value`, external metrics API reads, and the dashboard queries.

What this does not validate: real metric names/units of the dcgm-exporter version the GPU Operator ships (see 2.1 name drift), GPU Operator integration on OpenShift, and actual GPU scheduling (device plugin, node selectors). Those need one real GPU node.

## 5. Gaps and limitations

1. **No supported GPU-aware scaler on OCP.** The only CMA-documented route is the Prometheus trigger over DCGM [S13], which is signal-agnostic and adds 15-30s of scrape latency to the scaling path [S3]. The purpose-built ecosystem (external scalers like pmady/keda-gpu-scaler) needs the `external` trigger, which CMA does not document [S13]; upstream has no native GPU scaler and has not accepted one [S1][S2].
2. **Per-function GPU attribution is opt-in.** Default DCGM labels give `pod`/`namespace`/`container` [S14][S23]; identifying a series as belonging to function X requires either `enablePodLabels` + a pod-label allowlist on the GPU Operator ClusterPolicy (off by default, needs cluster-scoped pod read [S24][S25]) or a query-side join with kube-state-metrics. The ClusterPolicy change is a deployment-level change outside the functions plugin, for the gap analysis.
3. **Attribution is only as good as the assignment.** Pod labels exist only while a pod holds the GPU via the device plugin; shared/time-sliced GPUs need `--kubernetes-virtual-gpus` [S15]. At scale-to-zero, the workload's pods vanish, so the GPU series persist (node-level exporter) but lose their `pod` label. Dashboards must treat "GPU idle, unattributed" as the zero-replica state, not as missing data.
4. **Scale-to-zero works, cold start is the cost.** `activationThreshold` on a DCGM-backed Prometheus trigger gives 0->1 activation on a signal that survives zero replicas (unlike app-served metrics [S13]). But a GPU function's 0->1 includes node scheduling, CUDA/driver init, and (for model-serving functions) model load; `cooldownPeriod`/`idleReplicaCount` tuning will matter more than for CPU functions. The pmady profiles treat this the same way (activation thresholds of 1-10%) [S3].
5. **Function deployment/runtime changes needed for GPU functions**: `nvidia.com/gpu` resource limits, scheduling onto GPU nodes (node selectors/tolerations for `nvidia.com/gpu.present`), and the deploy pipeline (func CLI / our scaffold) setting the function-identifying pod labels that DCGM enrichment or the kube-state-metrics join picks up.
6. **Metric-name drift.** dcgm-exporter's default CSV now uses canonical names/units (`DCGM_FI_DEV_GPU_UTIL_RATIO` as ratio, `DCGM_FI_DEV_FB_USED_BYTES` in bytes) [S17] while docs, vendor examples, and fake exporters still use legacy percent/MiB names [S6][S14][S26]. Dashboards and ScaledObject queries must pin to whatever the running exporter emits; verify live.
7. **pmady/keda-gpu-scaler specifics** (if it ever became relevant): no multi-node aggregation yet [S3], OpenShift untested [S4], single maintainer.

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

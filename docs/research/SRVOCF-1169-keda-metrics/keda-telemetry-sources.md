# SRVOCF-1169: Validate KEDA telemetry sources and function-level filtering

Spike: research doc. Feeds SRVOCF-1171 (MVP metrics validation and gap analysis).

- Jira: https://redhat.atlassian.net/browse/SRVOCF-1169
- Status: phase 1 (docs/source recon) and phase 2 (live PoC on the dev cluster) complete. GPU research in [gpu-scaling.md](gpu-scaling.md)
- Target: KEDA as shipped for OCP 4.22, i.e. CMA 2.19.0-4 (based on upstream KEDA 2.19). Knative telemetry out of scope, confirmed with Finn 2026-11-10
- Cluster: dev cluster (OCP 4.22.22, ROSA), cluster admin, operated via `oc`
- Sample workloads: deployed with the `func` CLI v0.51.0 (`--builder host`, `--deployer keda`), no plugin deploy flow. Reproduction scripts and function sources in [assets/](assets/)

## TODO

- [x] Enumerate metrics KEDA exposes relevant to function workloads, with metric name and producing component (operator, metrics-adapter, HPA, etc.) (docs in 2.x, live verification in 10)
- [x] Enumerate metrics exposed by the KEDA HTTP add-on (3, live in 11)
- [x] Investigate whether an event add-on (or similar) exists for KEDA, and if so what telemetry it exposes (no event add-on exists; closest is KEDA core CloudEventSource, which CMA does not ship, see Findings 4)
- [x] Document how each metric is collected (scrape setup: service, port, ServiceMonitor/user-workload monitoring) and how it is queried (6, live in 9)
- [x] Cover differences between HTTP- and Kafka-triggered functions, including scale-to-zero behavior and its metrics (5, live in 12)
- [x] Survey KEDA's offering for GPU workloads: GPU-related scalers and scaling signals, and the GPU metrics available for function workloads (see [gpu-scaling.md](gpu-scaling.md))
- [ ] GPU node deployment: find out if and how a GPU node can be deployed on the cluster (feasibility researched in gpu-scaling.md; no GPU hardware on the dev cluster, decision pending)
- [x] Identify the labels, selectors, or queries needed to restrict monitoring data to Serverless Function workloads on three levels: functions overview (all functions, cluster-wide), a selected function, and a selected namespace (7, live in 13)
- [x] Prove each filtering level with a proof-of-concept query against sample workloads (13, scripts in assets/query-poc.sh)
- [x] Install CMA (latest available for OCP 4.22) and Kafka on the cluster via `oc` (assets/install-cma.sh, assets/install-kafka.sh)
- [x] Document missing labels and attribution limitations (8, 14)
- [x] Identify capabilities that require deployment or runtime changes to expose a given metric (8, 14)
- [x] Write up the metric inventory table: metric name, producing component, collection setup, query access (2, 10)
- [x] Write up HTTP vs Kafka differences and scale-to-zero behavior (5, 12)
- [x] Write up GPU workload offering: available scalers and signals, available GPU metrics, limitations as gaps (gpu-scaling.md)
- [x] Fill in the Findings section with all results, every claim linked to its source

## Findings

Phase 1 (documentation and source recon). Live PoC validation on the cluster follows. Every claim carries its source link in [Sources](#sources).

### 1. Target version: CMA 2.19.0-4 on OCP 4.22

The Custom Metrics Autoscaler (CMA) Operator for OCP 4.22 is **2.19.0-4** (issued 2026-09-22) [S1]. CMA "uses KEDA and is built on top of the OCP HPA" [S1]; its version prefix tracks the upstream KEDA minor it is based on (2.19.x here). For reference, the latest upstream KEDA release at the time of writing is 2.21.1, with 2.22 planned for January 2027 [S2], so CMA lags upstream by roughly two minors.

Consequences for this survey:

- Metric inventories below are taken from upstream KEDA 2.21 docs [S3] and cross-checked against the CMA 2.19.0-4 docs [S1]. Where they disagree (they do, see 2.3), the live cluster decides.
- CMA installs into the `openshift-keda` namespace and requires a `KedaController` CR (the operator pod is `custom-metrics-autoscaler-operator-*`, the operand pods are the `keda-operator` and `keda-metrics-apiserver` deployments) [S1].

### 2. Metric inventory (from docs; live verification pending)

KEDA telemetry comes from four distinct surfaces. Producing components run in `openshift-keda` on OCP.

#### 2.1 KEDA Operator (`keda-operator` deployment)

Prometheus endpoint on port `8080`, path `/metrics` [S3]. Metrics relevant to function workloads:

| Metric | Meaning |
|---|---|
| `keda_build_info` | Version/commit info; the only metric present with no scalers deployed |
| `keda_scaler_active` | 1/0 whether a scaler is active |
| `keda_scaled_object_paused` | 1/0 whether a ScaledObject is paused |
| `keda_scaler_metrics_value` | Current value of each scaler's metric as used by the HPA |
| `keda_scaler_metrics_latency_seconds` | Latency of retrieving each scaler's metric |
| `keda_scaler_detail_errors_total` | Errors per scaler |
| `keda_scaler_empty_upstream_responses_total` | Empty upstream responses per scaler |
| `keda_scaled_object_errors_total` | Errors per ScaledObject |
| `keda_scaled_job_errors_total` | Errors per ScaledJob |
| `keda_resource_registered_total` | KEDA custom resources per namespace and CRD type |
| `keda_trigger_registered_total` | Triggers per trigger type |
| `keda_internal_scale_loop_latency_seconds` | Scaling loop deviation (internal) |
| `keda_cloudeventsource_events_emitted_total` / `keda_cloudeventsource_events_queued` | CloudEvent emission (eventing.keda.sh, not in CMA) |
| `keda_scaler_http_requests_total` / `keda_scaler_http_request_duration_seconds` | Outbound HTTP requests during metric collection |
| `keda_grpc_client_*`, `keda_internal_metricsservice_grpc_server_*` | gRPC metrics service and external scaler client metrics |

Plus Operator SDK framework metrics and (on the adapter) `apiserver_*` metrics [S3]. `keda_scaler_metrics_value` and `keda_scaler_active` are the ones a functions dashboard most directly consumes (per-trigger metric value, e.g. Kafka lag). High-cardinality labels (`namespace`, `scaled_resource`, `trigger_name`, `metric_name`) on scaler HTTP/gRPC metrics exist behind `--enable-high-cardinality-metrics-labels=true` [S3]; need to check whether CMA's `KedaController` CR exposes that flag.

#### 2.2 KEDA Metrics Adapter (`keda-metrics-apiserver` deployment)

Prometheus endpoint on port `8080`, path `/metrics`: the `keda_internal_metricsservice_grpc_client_*` family, Operator SDK metrics, and Kubernetes apiserver metrics [S3].

The adapter also serves the **external metrics API** (`external.metrics.k8s.io/v1beta1`), which is not Prometheus but is queryable per ScaledObject via `kubectl` [S4]:

```sh
kubectl get --raw "/apis/external.metrics.k8s.io/v1beta1/namespaces/<ns>/<metric-name>?labelSelector=scaledobject.keda.sh%2Fname%3D<scaledobject-name>"
```

Metric names per ScaledObject are listed in `.status.externalMetricNames` of the ScaledObject [S4]. This is a per-function, synchronous metric read path that needs no Prometheus at all. `cpu`/`memory` triggers are the exception: they resolve through the standard `metrics.k8s.io` Metrics Server [S4].

#### 2.3 CMA-documented metric list (diverges from upstream docs)

The Red Hat CMA docs list these Operator metrics [S1]: `keda_scaler_activity`, `keda_scaler_metrics_value`, `keda_scaler_metrics_latency`, `keda_scaler_errors`, `keda_scaler_errors_total`, `keda_scaled_object_errors`, `keda_resource_totals`, `keda_trigger_totals`, plus admission webhook metrics `keda_scaled_object_validation_total` / `keda_scaled_object_validation_errors`.

Several names differ from the upstream 2.19+ names in 2.1 (`keda_scaler_activity` vs `keda_scaler_active`, `keda_scaler_errors` vs `keda_scaler_detail_errors_total`, `keda_resource_totals` vs `keda_resource_registered_total`). Either Red Hat's docs lag upstream renames or CMA 2.19.0-4 carries forked names.

**Resolved live (10.1): CMA 2.19.0-4 exposes the upstream names.** The Red Hat docs are stale; dashboards must use the upstream metric names.

#### 2.4 Admission webhooks

Upstream: `keda_webhook_scaled_object_validation_total`, `keda_webhook_scaled_object_validation_errors` on port 8080 `/metrics` [S3]. CMA docs list the same pair without the `webhook` infix [S1].

#### 2.5 Kubernetes events

KEDA emits K8s events including scale-to-zero lifecycle events: `KEDAScaleTargetActivated` (scaled to 1, with the triggering scalers listed), `KEDAScaleTargetDeactivated` (scaled to 0), `KEDAScaleTargetActivationFailed`/`DeactivationFailed` (warnings), `ScaledObjectReady`, `ScaledObjectFallbackActivated`/`Deactivated`, `KEDAScalersStarted`/`Stopped`, `KEDAScalerFailed`, plus ScaledJob lifecycle events [S5]. Events are not Prometheus series but are a per-function activity signal; OCP console already surfaces them per resource.

#### 2.6 Collection setup

CMA ships a ServiceMonitor for `keda-metrics-apiserver` (a 2.11-era bug fix corrected its metrics port name to `metrics` [S1]), and the CMA docs instruct viewing CMA metrics through the OCP console, Observe -> Metrics, with PromQL [S1], which implies the platform Prometheus scrapes CMA components. Exact ServiceMonitor/PodMonitor set and whether user namespaces can query these metrics: verify live.

### 3. HTTP add-on telemetry

The KEDA HTTP add-on (separate project, `kedacore/http-add-on`) scales workloads on in-flight HTTP requests via an interceptor queue. Upstream docs are 1.0 [S6]. Both the interceptor and the external scaler expose OpenTelemetry metrics with a Prometheus-compatible endpoint (port `2223`, path `/metrics`, enabled by default) [S6]:

| Metric | Component | Meaning | Function-attribution labels |
|---|---|---|---|
| `interceptor_request_count_total` | interceptor | Total requests proxied | `route_name`, `route_namespace`, `code`, `method`, `cold_start` |
| `interceptor_request_concurrency` | interceptor | In-flight requests (gauge) | `route_name`, `route_namespace` |
| `interceptor_request_duration_seconds` | interceptor | Request duration histogram (buckets up to 300s for cold starts) | `route_name`, `route_namespace`, `code`, `method`, `cold_start` |
| `interceptor_cold_start_duration_seconds` | interceptor | Time waiting for a cold backend to become ready, labels `outcome` (ready/timeout/cancelled) | `route_name`, `route_namespace` |
| `interceptor_cold_start_rejections_total` | interceptor | Requests rejected at the pending-request limit | `route_name`, `route_namespace` |
| `scaler_pinger_fetch_duration_seconds` | scaler | Queue pinger cycle duration | (none) |
| `scaler_pinger_fetch_errors_total` | scaler | Failed pinger cycles | (none) |
| `scaler_pinger_endpoints` | scaler | Number of interceptor endpoints polled | (none) |

The `route_name`/`route_namespace` labels are exactly the per-function attribution we need for HTTP-triggered functions, and `cold_start`/`interceptor_cold_start_duration_seconds` directly measure scale-to-zero cold starts.

**CMA ships the HTTP add-on, opt-in** (correcting the phase-1 doc reading): the CMA operator installs the `httpscaledobjects.http.keda.sh` and `interceptorroutes.http.keda.sh` CRDs by default, and `KedaController.spec.httpAddon.enabled: true` deploys the operator, interceptor and scaler (`keda-add-ons-http-*` deployments, images from `registry.redhat.io/custom-metrics-autoscaler/custom-metrics-autoscaler-http-add-on-*`). The 4.22 CMA docs do not mention any of this; it is only discoverable in the KedaController CRD schema. Verified live in 11. Note the CMA-shipped interceptor is a pre-1.0 version: it exposes the three request metrics with `route_name`/`route_namespace` labels, but not the 1.0 cold-start metrics (`cold_start` label, `interceptor_cold_start_duration_seconds`, `interceptor_cold_start_rejections_total`) [S6]. Without the add-on, HTTP-triggered functions would fall back to the Prometheus trigger against ingress or application metrics, losing queue-based scaling and the interceptor metrics.

### 4. Event add-on: does not exist

The kedacore org hosts only `keda`, `keda-docs`, `http-add-on`, and sample repos [S7]; there is no event add-on. The closest capability is KEDA core's `CloudEventSource` CRD (`eventing.keda.sh/v1alpha1`, experimental) [S8], which subscribes to KEDA-emitted events (scale-to-zero, fallback, ready) and forwards them as CloudEvents to HTTP or Azure Event Grid sinks. It is telemetry egress (events out of the cluster), not a scaling trigger. **CMA does not ship it**: its CRD list has no `cloudeventsources` [S1]. If we need function events pushed to an external sink, that is a gap on OCP; K8s events remain queryable in-cluster.

### 5. HTTP vs Kafka triggers, scale-to-zero behavior (from docs)

**Kafka** (shipped by CMA [S1]): scales on consumer-group offset lag. Key parameters: `lagThreshold` (target average lag, default 5), `activationLagThreshold`, `topic`, `consumerGroup`, `allowIdleConsumers`, `scaleToZeroOnInvalidOffset`, `excludePersistentLag`, `partitionLimitation`. Replicas do not exceed partition count by default. The scaler's lag value is visible as `keda_scaler_metrics_value` [S3] with per-trigger labels, and as an external metric via the labelSelector query [S4].

**HTTP**: as above, the upstream path is the http add-on (queue depth/concurrency), absent from CMA; the OCP path is the Prometheus trigger (e.g. `rate(http_requests_total[2m])` from the app or router) or the CPU/memory triggers [S1].

**Scale-to-zero mechanics** [S9]: KEDA owns 0->1 scaling, the HPA owns 1->N. `minReplicaCount` (default 0), `idleReplicaCount`, `cooldownPeriod` (default 300s, applies only when scaling to 0), `initialCooldownPeriod`. While at 0 replicas, KEDA polls the trigger every `pollingInterval` (default 30s). Lifecycle events `KEDAScaleTargetActivated`/`Deactivated` mark the transitions [S5].

**Monitoring consequence**: at zero replicas there are no pods, so pod-level series (CPU, memory, request metrics scraped per pod) disappear entirely. A functions overview must therefore join workload-level series (deployments, ScaledObject status, `keda_scaler_metrics_value`) rather than pod-level series, or the function vanishes from the dashboard when idle. This is a core finding for the dashboards and will be demonstrated in the PoC.

### 6. GPU workloads

Moved to the companion doc [gpu-scaling.md](gpu-scaling.md), which covers scaling routes (Prometheus trigger against DCGM metrics is the only CMA-supported one), the DCGM exporter metric inventory and its pod/namespace attribution labels, GPU node feasibility on OCP 4.22, and how to test the full chain on a GPU-less dev cluster with a fake DCGM exporter.

### 7. Function-level filtering (design; proven in 13)

Three attribution mechanisms identified:

1. **External metrics API**: metrics are namespaced and selected with `labelSelector=scaledobject.keda.sh/name=<so-name>` [S4], i.e. per-function lookup by ScaledObject name, already per-namespace.
2. **HPA labels**: the HPA KEDA creates for each ScaledObject carries `app.kubernetes.io/managed-by: keda-operator`, `app.kubernetes.io/name: keda-hpa-<so-name>`, `app.kubernetes.io/part-of: <so-name>` [S12], and **propagates every label from the ScaledObject to the HPA** (minus labels excluded via the `ScaledObjectExcludedLabels` annotation) [S12]. So any function-identifying label we put on a ScaledObject shows up on the HPA and its metrics.
3. **Workload metrics**: KEDA does not label the scale target (the Deployment); pod/deployment attribution depends on the labels the deployer sets. This is where func CLI / our scaffold matter; verify live what labels a `func`-deployed workload carries.

Namespace-level filtering is trivially available on all kube-state-metrics and platform series via the `namespace` label; the functions-overview level needs a selector that distinguishes function workloads from everything else (candidate: a shared label applied by our deploy pipeline, e.g. on ScaledObject, Deployment, or both, plus namespace naming conventions). Proven with PoC queries in 13.

### 8. Gaps identified so far (updated by phase 2)

1. ~~**HTTP add-on not in CMA**~~ **Corrected**: CMA ships it opt-in (`httpAddon.enabled`), but it is undocumented, off by default, and pre-1.0 (no cold-start metrics). Remaining gaps: no ServiceMonitor for the interceptor (9.2), docs absence.
2. **CloudEventSource not in CMA**: no CloudEvent egress for scale events.
3. ~~**CMA metric-name drift vs upstream docs**~~ **Resolved**: live CMA uses upstream names (10.1); the Red Hat docs list stale names.
4. **Scale target not labeled by KEDA, and func does not label the ScaledObject**: the kafka-path ScaledObject carries only `scaledobject.keda.sh/name`, so KEDA's per-scaler series cannot be joined to the function identity except by name convention (`<fn>-kafka`). The HTTPScaledObject does carry the function labels. A deployment change (label the ScaledObject, as func already does for HTTPScaledObject) would close this; KEDA then propagates the labels to the HPA [S12].
5. **No GPU scaler in KEDA**: GPU scaling only via the Prometheus trigger against DCGM metrics; requires GPU Operator + DCGM exporter + hardware (details in gpu-scaling.md).
6. **Scale-to-zero makes pod metrics disappear**: demonstrated live (13): the pod-label join drops functions at zero replicas; dashboards must use ScaledObject/HPA/keda_* series as the always-present backbone.
7. **High-cardinality labels behind a flag**: moot for the core scaler series, which carry `namespace`/`scaledObject` labels by default (10.2); only scaler HTTP/gRPC request metrics need the flag.
8. **CMA telemetry is not wired into cluster monitoring out of the box** (9.1): requires the `openshift.io/cluster-monitoring=true` namespace label plus a `prometheus-k8s` Role/RoleBinding in `openshift-keda`, none of which CMA or its docs provide.
9. **KEDA's own `namespace` label collides with the scrape target's**: Prometheus renames it to `exported_namespace` (10.2). Dashboards must query `exported_namespace`, and any console UI surfacing the raw label list will show the wrong name.
10. **OCP's kube-state-metrics exposes no `kube_deployment_labels`** (13): function-restriction joins must run over `kube_pod_labels` (which vanish at zero) or over the HPA/ScaledObject name convention.
11. **User-workload monitoring off on the dev cluster**: user namespaces' own metrics (e.g. a function exposing Prometheus metrics) would need UWM enabled, or platform-monitoring wiring per namespace. Not exercised in this spike.

## Phase 2: live validation on the dev cluster

Environment: OCP 4.22.22 (ROSA), cluster admin. CMA 2.19.0-4 installed via OLM (assets/install-cma.sh), Streams for Apache Kafka 3.2.2-7 with a single-broker KRaft cluster in `faas-kafka` (assets/install-kafka.sh), sample functions in `faas-demo` (kafka-fn) and `faas-demo-2` (http-fn) deployed with `func deploy --builder host --deployer keda` (assets/functions/). All reproduction steps are in the assets scripts.

### 9. Collection setup, verified live

#### 9.1 CMA's ServiceMonitors are orphaned out of the box

CMA creates ServiceMonitors for `keda-operator`, `keda-metrics-apiserver` and `keda-admission-webhooks` (each selecting the service's `metrics` port, 8080; scrape interval 60s), owned by the KedaController CR. But out of the box, **none of them are scraped by the platform Prometheus**, for two reasons, both verified live:

1. The platform Prometheus selects ServiceMonitors only in namespaces labeled `openshift.io/cluster-monitoring=true` (its `serviceMonitorNamespaceSelector`); `openshift-keda` does not carry the label.
2. Even with the label, the `prometheus-k8s` service account has no Role in `openshift-keda`, so service discovery fails with `cannot list services/endpoints/pods in the namespace "openshift-keda"` (visible in the prometheus-k8s pod logs).

The fix, mirroring what CMO does in the namespaces it manages (compare Role `prometheus-k8s` in `openshift-console`), is in assets/enable-cma-monitoring.sh: label the namespace and create Role+RoleBinding for the `prometheus-k8s` SA. After that, all three CMA jobs appear as targets and their series are queryable through thanos-querier, i.e. exactly what the console's Observe -> Metrics uses. The CMA docs' claim that you can "view CMA metrics via the web console" is therefore only true after this cluster-side wiring, which neither CMA nor its docs perform.

#### 9.2 No ServiceMonitor for the HTTP add-on

Enabling `httpAddon` creates the `keda-add-ons-http-interceptor-metrics` service (port 2223) but no ServiceMonitor for it. assets/enable-cma-monitoring.sh adds one (selector `app.kubernetes.io/name: http-add-on`, `component: interceptor`); after that the interceptor series are in the platform Prometheus with full `route_name`/`route_namespace` labels.

### 10. Live metric inventory (CMA 2.19.0-4)

#### 10.1 Upstream names confirmed

Scraped directly from the pods (`curl localhost:8080/metrics`):

- `keda_build_info{version="2.19.0"}` confirms CMA runs upstream KEDA 2.19.0.
- With one kafka ScaledObject and one HTTP add-on ScaledObject deployed, `keda-operator` exposes: `keda_scaler_active`, `keda_scaled_object_paused`, `keda_scaler_metrics_value`, `keda_scaler_metrics_latency_seconds`, `keda_scaler_detail_errors_total`, `keda_scaled_object_errors_total`, `keda_resource_registered_total`, `keda_trigger_registered_total`, `keda_internal_scale_loop_latency_seconds` (plus `keda_build_info`).

All are the **upstream** names from 2.1. None of the Red-Hat-documented names from 2.3 (`keda_scaler_activity`, `keda_scaler_errors`, `keda_resource_totals`, ...) exist on the wire. The CMA doc's metric table is stale; the inventory table for SRVOCF-1171 must use the upstream names.

#### 10.2 Attribution labels on the scaler series (verified sample)

```
keda_scaler_metrics_value{metric="s0-kafka-demo-topic",namespace="faas-demo",scaledObject="kafka-fn-kafka",scaler="kafkaScaler",triggerIndex="0",type="scaledobject"} 2
keda_scaler_active{metric="s0-kafka-demo-topic",namespace="faas-demo",scaledObject="kafka-fn-kafka",...} 1
keda_resource_registered_total{namespace="faas-demo",type="scaled_object"} 1
```

The core scaler series carry `namespace`, `scaledObject`, `scaler`, `metric`, `triggerIndex` **by default**, no flag needed, so per-function and per-namespace filtering on the KEDA series needs no extra setup. Two caveats:

- In the platform Prometheus the KEDA-side `namespace` label collides with the scrape target's own `namespace` and is renamed to **`exported_namespace`**; dashboards must match on that.
- The `scaledObject` name is not the function name on the Kafka path: func names the ScaledObject `<fn>-kafka`, so the join from a function to its KEDA series is by convention, not by label (see gap 8.4).

#### 10.3 External metrics API (verified)

```
$ oc get --raw "/apis/external.metrics.k8s.io/v1beta1/namespaces/faas-demo/s0-kafka-demo-topic?labelSelector=scaledobject.keda.sh%2Fname%3Dkafka-fn-kafka"
{"items":[{"metricName":"s0-kafka-demo-topic","value":"2"}]}
```

Works as documented [S4], namespaced and per-ScaledObject, no Prometheus involved. `.status.externalMetricNames` lists `s0-kafka-demo-topic` as expected.

### 11. HTTP add-on on CMA, verified live

- `oc patch kedacontroller keda -n openshift-keda --type=merge -p '{"spec":{"httpAddon":{"enabled":true}}}'` brings up `keda-add-ons-http-operator`, `keda-add-ons-http-interceptor` and `keda-add-ons-http-scaler` (Red Hat images `custom-metrics-autoscaler-http-add-on-*-rhel9`).
- `func deploy --deployer keda` with an `http` trigger creates an `HTTPScaledObject` named after the function, carrying the full function identity labels (`boson.dev/function`, `function.knative.dev/name`, `function.knative.dev/runtime`), plus an interceptor-bridge Service (ExternalName to the interceptor proxy in `openshift-keda`) and a ScaledObject with an `external-push` trigger.
- A request to the bridge cold-started the function from 0 to 1 replica and answered 200 in 2.9s; the interceptor recorded it as:

```
interceptor_request_count_total{code="200",method="GET",route_name="http-fn",route_namespace="faas-demo-2"} 1
interceptor_request_concurrency{route_name="http-fn",route_namespace="faas-demo-2"} 0
interceptor_request_duration_seconds_sum{code="200",method="GET",route_name="http-fn",route_namespace="faas-demo-2"} 2.915
```

So per-function HTTP telemetry (rate, concurrency, duration incl. cold-start time) is available in Prometheus with `route_name` = function name and `route_namespace`. This CMA build is pre-1.0: no `cold_start` label and no separate cold-start metrics yet.

### 12. Kafka path and scale-to-zero, verified live

`func deploy --deployer keda` with a kafka trigger creates: Deployment `kafka-fn` (labels `boson.dev/function=true`, `function.knative.dev/name=kafka-fn`, `function.knative.dev/runtime=go`, on both the Deployment and the pod template), ScaledObject `kafka-fn-kafka` (min 0, max 5, kafka trigger, only label `scaledobject.keda.sh/name`), HPA `keda-hpa-kafka-fn-kafka` (upstream KEDA label set [S12], no function labels since the ScaledObject has none), and a `kafka-runtime` sidecar container in the Deployment that consumes Kafka and delivers messages to the user container as CloudEvents.

Observed cycle after producing 300 messages (assets/make-kafka-traffic.sh):

```
KEDAScaleTargetActivated   Scaled apps/v1.Deployment faas-demo/kafka-fn from 0 to 1, triggered by s0-kafka-demo-topic
KEDAScaleTargetDeactivated Deactivated apps/v1.Deployment faas-demo/kafka-fn from 1 to 0
```

with `keda_scaler_metrics_value` showing the lag (2 after consumption settled) and `keda_scaler_active` flipping 0->1->0. The external metrics API and both scale directions behaved exactly as the docs describe [S4][S5][S9].

### 13. Filtering PoC (three levels, verified)

Script: assets/query-poc.sh (queries through thanos-querier, the same path the console uses). Results with kafka-fn (faas-demo, running) and http-fn (faas-demo-2, scaled to zero):

1. **Functions overview, cluster-wide**: `keda_scaler_metrics_value{type="scaledobject"}` returns all ScaledObjects cluster-wide with `exported_namespace` and `scaledObject` labels, but includes non-function ScaledObjects (e.g. KEDA's own `keda-add-ons-http-interceptor`). Restricting to functions works by joining with `kube_pod_labels{label_boson_dev_function="true"}` (label_renamed `namespace` -> `exported_namespace`), which correctly dropped the KEDA-internal series, but also dropped http-fn because its pods were scaled to zero, proving gap 8.6. The always-present function backbone is `kube_horizontalpodautoscaler_*{horizontalpodautoscaler=~"keda-hpa-.*"}` (3 series, all states).
2. **Selected function**: `keda_scaler_metrics_value{scaledObject="kafka-fn-kafka", exported_namespace="faas-demo"}` (lag), `keda_scaler_active{...}` (active/idle), `sum(rate(interceptor_request_count_total{route_name="http-fn"}[5m]))`, `interceptor_request_concurrency{route_name="http-fn"}`, p95 duration via `histogram_quantile(0.95, sum(rate(interceptor_request_duration_seconds_bucket{route_name="http-fn"}[5m])) by (le))`, and pod-level series via `kube_pod_labels{label_function_knative_dev_name="..."}` while pods run. All return exactly the selected function's series.
3. **Selected namespace**: `keda_scaler_metrics_value{exported_namespace="faas-demo"}`, `rate(interceptor_request_count_total{route_namespace="faas-demo-2"}[5m])`, `kube_pod_labels{namespace="faas-demo",label_boson_dev_function="true"}`. All return exactly the namespace's functions.

Attribution labels that make this work, by series family:

| Series family | Function attribution | Namespace attribution | Present at zero replicas |
|---|---|---|---|
| `keda_scaler_*` | `scaledObject` (name convention on Kafka path) | `exported_namespace` | yes |
| `keda_resource_registered_total` | (per CRD type, not per function) | `exported_namespace` | yes |
| `interceptor_request_*` | `route_name` (function name) | `route_namespace` | yes (interceptor always runs) |
| `kube_pod_labels` / pod metrics | `label_function_knative_dev_name`, `label_boson_dev_function` | `namespace` | **no** |
| `kube_horizontalpodautoscaler_*` | `horizontalpodautoscaler=keda-hpa-<so>` | `namespace` | yes |
| external metrics API | `labelSelector=scaledobject.keda.sh/name` | path | yes |

### 14. Capabilities requiring deployment or runtime changes

1. **Label the Kafka-path ScaledObject with function identity** (func CLI change or plugin scaffold): would let KEDA propagate the labels to the HPA and make the functions-overview query label-based instead of name-convention-based. The HTTPScaledObject already does this.
2. **Enable `httpAddon` in the KedaController CR** (cluster/deployment change): without it, HTTP functions cannot use queue-based scaling at all.
3. **Wire CMA and HTTP add-on telemetry into cluster monitoring** (cluster change, assets/enable-cma-monitoring.sh): namespace label + prometheus-k8s Role/RoleBinding + interceptor ServiceMonitor. Could be shipped by the plugin's operator/chart instead of by hand.
4. **Enable user-workload monitoring** if functions expose their own Prometheus metrics and per-namespace dashboards must query them as non-admin users.
5. **GPU telemetry** requires the GPU Operator/NFD/DCGM and hardware, or a fake DCGM exporter for development (gpu-scaling.md).

## Sources

- [S1] Red Hat, *Automatically scaling pods with the Custom Metrics Autoscaler Operator*, OCP 4.22 docs (CMA 2.19.0-4 release notes, supported-versions table, install, triggers incl. Kafka/Prometheus, provided Operator metrics, uninstall/CRD list): https://docs.redhat.com/en/documentation/openshift_container_platform/4.22/html/nodes/automatically-scaling-pods-with-the-custom-metrics-autoscaler-operator (also reachable via https://docs.openshift.com/container-platform/4.22/nodes/pods/nodes-pods-autoscaling-custom.html)
- [S2] KEDA ROADMAP (release schedule; v2.20 released Jun 2026, v2.21 Sep 2026, v2.22 planned Jan 2027): https://github.com/kedacore/keda/blob/main/ROADMAP.md, latest release v2.21.1 per https://github.com/kedacore/keda/releases/latest
- [S3] KEDA docs, *Integrate with Prometheus* (operator/webhook/adapter metric lists, ports, high-cardinality flag): https://keda.sh/docs/2.21/integrations/prometheus/ (raw source: https://raw.githubusercontent.com/kedacore/keda-docs/main/content/docs/2.21/integrations/prometheus.md, 2.22 version checked for deltas)
- [S4] KEDA docs, *KEDA Metrics Server* (external metrics API query, `status.externalMetricNames`, cpu/memory exception): https://keda.sh/docs/2.21/operate/metrics-server/
- [S5] KEDA docs, *Events reference* (KEDAScaleTargetActivated/Deactivated etc.): https://keda.sh/docs/2.21/reference/events/
- [S6] KEDA HTTP add-on 1.0 docs, *Metrics* (interceptor/scaler OTel metrics, cold-start metrics, labels): https://keda.sh/http-add-on/1.0/reference/metrics/
- [S7] kedacore org repositories (only keda, keda-docs, http-add-on exist; no event add-on): https://github.com/orgs/kedacore/repositories
- [S8] KEDA docs, *CloudEvent Support* (CloudEventSource CRD, eventing.keda.sh/v1alpha1): https://keda.sh/docs/2.21/operate/cloud-events/
- [S9] KEDA docs, *ScaledObject specification* (minReplicaCount, idleReplicaCount, cooldownPeriod, pollingInterval, 0->1 vs 1->N): https://keda.sh/docs/2.21/reference/scaledobject-spec/
- [S10] KEDA docs 2.21 scaler list (no GPU scaler): https://keda.sh/docs/2.21/scalers/
- [S11] KEDA docs, *Prometheus scaler*: https://keda.sh/docs/2.21/scalers/prometheus/
- [S12] KEDA source, `controllers/keda/hpa.go` at v2.19.0 (HPA labels, ScaledObject label propagation, excluded-labels annotation): https://github.com/kedacore/keda/blob/v2.19.0/controllers/keda/hpa.go
- [S13] knative/func v0.51.0 source, `pkg/keda/deployer.go` (keda deployer: Deployment + per-trigger scaler resources, http/kafka trigger split): https://github.com/knative/func/blob/v0.51.0/pkg/keda/deployer.go
- [S14] knative/func v0.51.0 source, `pkg/keda/kafka_scaling.go` (ScaledObject named `<fn>-kafka`, kafka sidecar, TriggerAuthentication for SASL/TLS): https://github.com/knative/func/blob/v0.51.0/pkg/keda/kafka_scaling.go
- [S15] knative/func v0.51.0 source, `pkg/k8s/labels/labels.go` (function identity labels: `function.knative.dev/name|runtime|namespace`, `boson.dev/function`): https://github.com/knative/func/blob/v0.51.0/pkg/k8s/labels/labels.go
- [S16] knative/func v0.51.0 source, `pkg/deployer/common.go` (GenerateCommonLabels/SelectorLabels: identity labels on Deployment and pod template): https://github.com/knative/func/blob/v0.51.0/pkg/deployer/common.go
- [S17] knative/func v0.51.0, `func_yaml-schema.json` (scale.keda triggers, run.kafka config, invoke: cloudevent requirement): https://github.com/knative/func/blob/v0.51.0/schema/func_yaml-schema.json
- [S18] knative/func v0.51.0, `func deploy --help` (deployer flag: knative | raw | keda; builder host; expose route): local `func deploy --help`, CLI docs at https://github.com/knative/func/tree/v0.51.0/docs/reference
- [S19] Live verification on the dev cluster (OCP 4.22.22, CMA 2.19.0-4), 2026-11-17: all Phase 2 findings, reproduction via the scripts in [assets/](assets/)

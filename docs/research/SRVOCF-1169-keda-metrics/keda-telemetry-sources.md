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

### 1. Target version: CMA 2.19.0-4 on OCP 4.22

CMA for OCP 4.22 is **2.19.0-4** (issued 2026-09-22), Red Hat's build of upstream KEDA on top of the OCP HPA [S1]; the version prefix tracks the upstream minor (2.19.x here). Upstream KEDA is at 2.21.1, with 2.22 planned for January 2027 [S2], so CMA lags upstream by roughly two minors. Inventories below come from the upstream 2.21 docs [S3], cross-checked against the CMA docs [S1]; where they disagree, the live cluster decided (10.1, 11). CMA installs into `openshift-keda` as a `KedaController` CR, its operands being the `keda-operator`, `keda-metrics-apiserver` and `keda-admission` deployments [S1].

### 2. Metric inventory (upstream docs; names confirmed live in 10.1)

KEDA telemetry comes from four surfaces, all produced in `openshift-keda`.

#### 2.1 KEDA Operator (`keda-operator` deployment)

Prometheus endpoint on port `8080`, path `/metrics` [S3]:

| Metric | Meaning |
|---|---|
| `keda_build_info` | Version/commit info; the only metric present with no scalers deployed |
| `keda_scaler_active` | 1/0 whether a scaler is active |
| `keda_scaled_object_paused` | 1/0 whether a ScaledObject is paused |
| `keda_scaler_metrics_value` | Current value of each scaler's metric as used by the HPA |
| `keda_scaler_metrics_latency_seconds` | Latency of retrieving each scaler's metric |
| `keda_scaler_detail_errors_total` | Errors per scaler |
| `keda_scaler_empty_upstream_responses_total` | Empty upstream responses per scaler |
| `keda_scaled_object_errors_total` / `keda_scaled_job_errors_total` | Errors per ScaledObject / ScaledJob |
| `keda_resource_registered_total` | KEDA custom resources per namespace and CRD type |
| `keda_trigger_registered_total` | Triggers per trigger type |
| `keda_internal_scale_loop_latency_seconds` | Scaling loop deviation (internal) |
| `keda_cloudeventsource_events_emitted_total` / `_queued` | CloudEvent emission (eventing.keda.sh, not in CMA) |
| `keda_scaler_http_requests_total` / `_duration_seconds` | Outbound HTTP requests during metric collection |
| `keda_grpc_client_*`, `keda_internal_metricsservice_grpc_server_*` | gRPC metrics service and external scaler client metrics |

Plus Operator SDK framework metrics [S3]. `keda_scaler_metrics_value` and `keda_scaler_active` are the ones a functions dashboard consumes most directly (per-trigger value, e.g. Kafka lag). Scaler HTTP/gRPC request metrics only get high-cardinality labels (`namespace`, `scaled_resource`, `trigger_name`, `metric_name`) behind `--enable-high-cardinality-metrics-labels=true` [S3], which the KedaController CR does not expose (moot for the core series, see 10.2).

#### 2.2 KEDA Metrics Adapter (`keda-metrics-apiserver` deployment)

Prometheus endpoint on port `8080`: the `keda_internal_metricsservice_grpc_client_*` family, Operator SDK and `apiserver_*` metrics [S3]. The adapter also serves the **external metrics API** (`external.metrics.k8s.io/v1beta1`), not Prometheus but queryable per ScaledObject [S4]:

```sh
kubectl get --raw "/apis/external.metrics.k8s.io/v1beta1/namespaces/<ns>/<metric-name>?labelSelector=scaledobject.keda.sh%2Fname%3D<scaledobject-name>"
```

Metric names per ScaledObject are in `.status.externalMetricNames` [S4]; verified live in 10.3. This is a per-function, synchronous read path needing no Prometheus. `cpu`/`memory` triggers are the exception: they resolve through the standard `metrics.k8s.io` Metrics Server [S4].

#### 2.3 CMA-documented metric list (stale)

The Red Hat CMA docs list `keda_scaler_activity`, `keda_scaler_metrics_latency`, `keda_scaler_errors`, `keda_scaled_object_errors`, `keda_resource_totals`, `keda_trigger_totals`, and webhook metrics without the `webhook` infix: several names differ from the upstream 2.19+ names in 2.1 [S1]. **Resolved live (10.1): CMA 2.19.0-4 exposes the upstream names.** The Red Hat docs are stale; dashboards must use the upstream names.

#### 2.4 Admission webhooks

Upstream: `keda_webhook_scaled_object_validation_total` and `_errors` on port 8080 `/metrics` [S3]; the CMA docs list the same pair without the `webhook` infix [S1] (same staleness as 2.3).

#### 2.5 Kubernetes events

KEDA emits per-function lifecycle events [S5]: `KEDAScaleTargetActivated` (scaled to 1, naming the triggering scaler), `KEDAScaleTargetDeactivated` (scaled to 0), `...Failed` warnings, `ScaledObjectReady`, `ScaledObjectFallbackActivated`/`Deactivated`, `KEDAScalersStarted`/`Stopped`, `KEDAScalerFailed`, plus ScaledJob events. Not Prometheus series, but a per-function activity signal the OCP console already surfaces per resource.

#### 2.6 Collection setup

CMA creates ServiceMonitors for `keda-metrics-apiserver` (metrics port name fixed to `metrics` in a 2.11-era bug fix [S1]), `keda-operator` and `keda-admission-webhooks`, and its docs point to the console's Observe -> Metrics for viewing [S1]. Verified live: none of that works out of the box, see 9.

### 3. HTTP add-on telemetry

The KEDA HTTP add-on (`kedacore/http-add-on`) scales workloads on in-flight HTTP requests via an interceptor queue. Upstream docs are 1.0 [S6]; interceptor and scaler expose OpenTelemetry metrics with a Prometheus endpoint (port `2223`, `/metrics`, on by default) [S6]:

| Metric | Component | Meaning | Function-attribution labels |
|---|---|---|---|
| `interceptor_request_count_total` | interceptor | Total requests proxied | `route_name`, `route_namespace`, `code`, `method`, `cold_start` |
| `interceptor_request_concurrency` | interceptor | In-flight requests (gauge) | `route_name`, `route_namespace` |
| `interceptor_request_duration_seconds` | interceptor | Request duration histogram (buckets up to 300s for cold starts) | `route_name`, `route_namespace`, `code`, `method`, `cold_start` |
| `interceptor_cold_start_duration_seconds` | interceptor | Time waiting for a cold backend, label `outcome` (ready/timeout/cancelled) | `route_name`, `route_namespace` |
| `interceptor_cold_start_rejections_total` | interceptor | Requests rejected at the pending-request limit | `route_name`, `route_namespace` |
| `scaler_pinger_fetch_duration_seconds` / `_errors_total` / `_endpoints` | scaler | Pinger cycle duration / failures / endpoint count | (none) |

`route_name`/`route_namespace` give per-function attribution, and the cold-start metrics directly measure scale-to-zero (11).

**CMA ships the HTTP add-on, opt-in** (correcting the phase-1 doc reading): the operator installs the `httpscaledobjects.http.keda.sh` and `interceptorroutes.http.keda.sh` CRDs by default, and `KedaController.spec.httpAddon.enabled: true` deploys the add-on operator, interceptor and scaler (verified live, 11). None of this appears in the 4.22 CMA docs; it is only discoverable in the KedaController CRD schema. The CMA-shipped interceptor is pre-1.0: it has the three request metrics with `route_name`/`route_namespace` labels but not the 1.0 cold-start metrics listed above [S6]. Without the add-on, HTTP functions would fall back to the Prometheus trigger against ingress or app metrics, losing queue-based scaling and these series.

### 4. Event add-on: does not exist

The kedacore org hosts only `keda`, `keda-docs`, `http-add-on` and samples [S7]; there is no event add-on. The closest capability is KEDA core's experimental `CloudEventSource` CRD (`eventing.keda.sh/v1alpha1`), which forwards KEDA's scale/fallback/ready events as CloudEvents to HTTP or Azure Event Grid sinks [S8]. It is event egress, not a trigger, and **CMA does not ship it** (no `cloudeventsources` CRD) [S1]. Function events pushed to an external sink are therefore a gap on OCP; K8s events remain queryable in-cluster (2.5).

### 5. HTTP vs Kafka triggers, scale-to-zero (docs; verified in 12)

**Kafka** (CMA-documented [S1]): scales on consumer-group offset lag. Parameters: `lagThreshold` (default 5), `activationLagThreshold`, `topic`, `consumerGroup`, `allowIdleConsumers`, `scaleToZeroOnInvalidOffset`, `excludePersistentLag`, `partitionLimitation`; replicas do not exceed partition count by default. The lag value is visible as `keda_scaler_metrics_value` [S3] and as an external metric [S4].

**HTTP**: queue depth/concurrency via the http add-on (see 3). The Prometheus trigger (`rate(http_requests_total[2m])` from app or router) is the fallback [S1][S11].

**Scale-to-zero** [S9]: KEDA owns 0->1, the HPA owns 1->N. `minReplicaCount` (default 0), `idleReplicaCount`, `cooldownPeriod` (default 300s, only when scaling to 0), `initialCooldownPeriod`, `pollingInterval` (default 30s while at 0). `KEDAScaleTargetActivated`/`Deactivated` events mark the transitions [S5].

**Monitoring consequence**: at zero replicas pod-level series (CPU, memory, per-pod request metrics) disappear, so an overview must join workload-level series (ScaledObject/HPA/`keda_scaler_*`) or functions vanish when idle; demonstrated in 13.

### 6. GPU workloads

Moved to [gpu-scaling.md](gpu-scaling.md): scaling routes (the Prometheus trigger against DCGM metrics is the only CMA-supported one), the DCGM exporter inventory with its pod/namespace attribution labels, GPU node feasibility on OCP 4.22, and testing the full chain on a GPU-less dev cluster with a fake DCGM exporter.

### 7. Function-level filtering (design; proven in 13)

Three attribution mechanisms:

1. **External metrics API**: namespaced, selected with `labelSelector=scaledobject.keda.sh/name=<so-name>` [S4], i.e. per-function lookup by ScaledObject name.
2. **HPA labels**: KEDA labels the HPA it creates with `app.kubernetes.io/managed-by: keda-operator`, `app.kubernetes.io/name: keda-hpa-<so-name>`, `app.kubernetes.io/part-of: <so-name>`, and **propagates every ScaledObject label to the HPA** (minus those excluded via the `ScaledObjectExcludedLabels` annotation) [S12]. Function-identifying labels on a ScaledObject therefore reach the HPA.
3. **Workload metrics**: KEDA does not label the scale target; attribution depends on deployer-set labels. func sets `function.knative.dev/name` and `boson.dev/function` on the Deployment and pod template (verified in 12) [S15][S16].

Namespace-level filtering is free via the `namespace` label on kube-state-metrics and platform series. The functions-overview level needs a selector distinguishing function workloads from everything else: a shared label from our deploy pipeline (on ScaledObject, Deployment, or both), since the pod-label join vanishes at zero replicas. Proven in 13.

### 8. Gaps (updated by phase 2)

1. **HTTP add-on in CMA**: shipped opt-in (`httpAddon.enabled`), but undocumented, off by default, pre-1.0 (no cold-start metrics), and without an interceptor ServiceMonitor (9.2).
2. **CloudEventSource not in CMA**: no CloudEvent egress for scale events.
3. **Kafka-path ScaledObject carries no function labels** (only `scaledobject.keda.sh/name`), so KEDA's per-scaler series join to the function by name convention only (`<fn>-kafka`). The HTTPScaledObject does carry the function labels. Labeling the ScaledObject, as func already does for HTTPScaledObject, would close this and (via [S12] propagation) put the labels on the HPA.
4. **No GPU scaler in KEDA**: GPU scaling only via the Prometheus trigger against DCGM metrics; requires GPU Operator + DCGM exporter + hardware (gpu-scaling.md).
5. **Scale-to-zero makes pod metrics disappear**: demonstrated live (13): the pod-label join drops zero-scaled functions; dashboards must use ScaledObject/HPA/keda_* series as the always-present backbone.
6. **CMA telemetry is not wired into cluster monitoring out of the box** (9.1): needs the `openshift.io/cluster-monitoring=true` namespace label plus a `prometheus-k8s` Role/RoleBinding in `openshift-keda`, provided by neither CMA nor its docs.
7. **KEDA's own `namespace` label collides** with the scrape target's; Prometheus renames it to `exported_namespace` (10.2). Dashboards must match on that, and a UI surfacing raw label lists shows the wrong name.
8. **OCP's kube-state-metrics exposes no `kube_deployment_labels`** (13): function-restriction joins must use `kube_pod_labels` (vanishes at zero) or the HPA/ScaledObject name convention.
9. **Scaler high-cardinality labels behind a flag**: moot for the core scaler series (labeled by default, 10.2); only scaler HTTP/gRPC request metrics need the flag.
10. **User-workload monitoring off on the dev cluster**: user namespaces' own metrics (e.g. a function exposing Prometheus metrics) would need UWM. Not exercised in this spike.
11. **Red Hat CMA docs are stale** (10.1): wrong metric names (2.3), no HTTP add-on documentation (3).

## Phase 2: live validation on the dev cluster

OCP 4.22.22 (ROSA), cluster admin. CMA 2.19.0-4 via OLM (assets/install-cma.sh), Streams for Apache Kafka 3.2.2-7 with a single-broker KRaft cluster in `faas-kafka` (assets/install-kafka.sh), sample functions kafka-fn (`faas-demo`) and http-fn (`faas-demo-2`) via `func deploy --builder host --deployer keda` (assets/functions/).

### 9. Collection setup, verified live

#### 9.1 CMA's ServiceMonitors are orphaned out of the box

CMA creates ServiceMonitors for `keda-operator`, `keda-metrics-apiserver` and `keda-admission-webhooks` (service `metrics` port 8080, 60s interval), but out of the box **none are scraped by the platform Prometheus**, for two reasons:

1. The platform Prometheus only selects ServiceMonitors in namespaces labeled `openshift.io/cluster-monitoring=true` (its `serviceMonitorNamespaceSelector`); `openshift-keda` lacks the label.
2. Even labeled, the `prometheus-k8s` SA has no Role in `openshift-keda`, so service discovery fails with `cannot list services/endpoints/pods in the namespace "openshift-keda"` (prometheus-k8s pod logs).

The fix mirrors what CMO does in the namespaces it manages (compare Role `prometheus-k8s` in `openshift-console`): assets/enable-cma-monitoring.sh labels the namespace and creates the Role/RoleBinding. Afterwards all three CMA jobs are targets and their series are queryable through thanos-querier, the same path the console's Observe -> Metrics uses. The CMA docs' "view CMA metrics via the web console" only holds after this wiring, which neither CMA nor its docs perform.

#### 9.2 No ServiceMonitor for the HTTP add-on

Enabling `httpAddon` creates the `keda-add-ons-http-interceptor-metrics` service (port 2223) but no ServiceMonitor. assets/enable-cma-monitoring.sh adds one (selector `app.kubernetes.io/name: http-add-on`, `component: interceptor`); the interceptor series then flow into the platform Prometheus with full `route_name`/`route_namespace` labels.

### 10. Live metric inventory (CMA 2.19.0-4)

#### 10.1 Upstream names confirmed

Scraped from the pods (`curl localhost:8080/metrics`): `keda_build_info{version="2.19.0"}` confirms upstream KEDA 2.19.0, and with the two sample functions deployed, `keda-operator` exposes `keda_scaler_active`, `keda_scaled_object_paused`, `keda_scaler_metrics_value`, `keda_scaler_metrics_latency_seconds`, `keda_scaler_detail_errors_total`, `keda_scaled_object_errors_total`, `keda_resource_registered_total`, `keda_trigger_registered_total`, `keda_internal_scale_loop_latency_seconds`. All are the **upstream** names from 2.1; none of the Red-Hat-documented names from 2.3 exist on the wire. The SRVOCF-1171 inventory must use the upstream names.

#### 10.2 Attribution labels on the scaler series (verified sample)

```
keda_scaler_metrics_value{metric="s0-kafka-demo-topic",namespace="faas-demo",scaledObject="kafka-fn-kafka",scaler="kafkaScaler",triggerIndex="0",type="scaledobject"} 2
keda_scaler_active{metric="s0-kafka-demo-topic",namespace="faas-demo",scaledObject="kafka-fn-kafka",...} 1
keda_resource_registered_total{namespace="faas-demo",type="scaled_object"} 1
```

The core scaler series carry `namespace`, `scaledObject`, `scaler`, `metric`, `triggerIndex` **by default**: per-function and per-namespace filtering on the KEDA series needs no extra setup. Two caveats: the platform Prometheus renames the KEDA-side `namespace` to **`exported_namespace`** (collision with the scrape target's label), and on the Kafka path `scaledObject` is `<fn>-kafka`, so the function join is by name convention (gap 8.3).

#### 10.3 External metrics API (verified)

```
$ oc get --raw "/apis/external.metrics.k8s.io/v1beta1/namespaces/faas-demo/s0-kafka-demo-topic?labelSelector=scaledobject.keda.sh%2Fname%3Dkafka-fn-kafka"
{"items":[{"metricName":"s0-kafka-demo-topic","value":"2"}]}
```

Works as documented [S4]: namespaced, per-ScaledObject, no Prometheus involved.

### 11. HTTP add-on on CMA, verified live

- `oc patch kedacontroller keda -n openshift-keda --type=merge -p '{"spec":{"httpAddon":{"enabled":true}}}'` brings up `keda-add-ons-http-{operator,interceptor,scaler}` (Red Hat images `custom-metrics-autoscaler-http-add-on-*-rhel9`).
- `func deploy --deployer keda` with an `http` trigger creates an `HTTPScaledObject` named for the function, carrying the full function identity labels (`boson.dev/function`, `function.knative.dev/name`, `function.knative.dev/runtime`), an interceptor-bridge Service (ExternalName to the interceptor proxy in `openshift-keda`), and a ScaledObject with an `external-push` trigger.
- A request to the bridge cold-started the function from 0 to 1 and answered 200 in 2.9s, recorded as:

```
interceptor_request_count_total{code="200",method="GET",route_name="http-fn",route_namespace="faas-demo-2"} 1
interceptor_request_concurrency{route_name="http-fn",route_namespace="faas-demo-2"} 0
interceptor_request_duration_seconds_sum{code="200",method="GET",route_name="http-fn",route_namespace="faas-demo-2"} 2.915
```

Per-function HTTP telemetry (rate, concurrency, duration including cold-start time) is therefore in Prometheus with `route_name` = function name and `route_namespace` = namespace. This CMA build is pre-1.0: no `cold_start` label, no separate cold-start metrics.

### 12. Kafka path and scale-to-zero, verified live

`func deploy --deployer keda` with a kafka trigger creates: Deployment `kafka-fn` (labels `boson.dev/function=true`, `function.knative.dev/name=kafka-fn`, `function.knative.dev/runtime=go`, on Deployment and pod template), ScaledObject `kafka-fn-kafka` (min 0, max 5, kafka trigger, only label `scaledobject.keda.sh/name`), HPA `keda-hpa-kafka-fn-kafka` (upstream KEDA labels [S12], no function labels because the ScaledObject has none), and a `kafka-runtime` sidecar that consumes Kafka and delivers messages to the user container as CloudEvents.

Observed cycle after producing 300 messages (assets/make-kafka-traffic.sh):

```
KEDAScaleTargetActivated   Scaled apps/v1.Deployment faas-demo/kafka-fn from 0 to 1, triggered by s0-kafka-demo-topic
KEDAScaleTargetDeactivated Deactivated apps/v1.Deployment faas-demo/kafka-fn from 1 to 0
```

`keda_scaler_metrics_value` showed the lag (2 after consumption settled) and `keda_scaler_active` flipped 0->1->0. Both scale directions and the external metrics API behaved exactly as the docs describe [S4][S5][S9].

### 13. Filtering PoC (three levels, verified)

Script: assets/query-poc.sh (queries thanos-querier, the console's own path). Results with kafka-fn (faas-demo, running) and http-fn (faas-demo-2, at zero replicas):

1. **Functions overview, cluster-wide**: `keda_scaler_metrics_value{type="scaledobject"}` returns every ScaledObject with `exported_namespace` and `scaledObject` labels, including non-function ones (KEDA's own `keda-add-ons-http-interceptor`). Restricting to functions works by joining with `kube_pod_labels{label_boson_dev_function="true"}` (`namespace` label_renamed to `exported_namespace`): the KEDA-internal series was dropped, and so was http-fn, because its pods were scaled to zero, proving gap 8.5. The always-present backbone is `kube_horizontalpodautoscaler_*{horizontalpodautoscaler=~"keda-hpa-.*"}`.
2. **Selected function**: `keda_scaler_metrics_value{scaledObject="kafka-fn-kafka", exported_namespace="faas-demo"}` (lag), `keda_scaler_active{...}` (active/idle), `sum(rate(interceptor_request_count_total{route_name="http-fn"}[5m]))`, `interceptor_request_concurrency{route_name="http-fn"}`, p95 via `histogram_quantile(0.95, sum(rate(interceptor_request_duration_seconds_bucket{route_name="http-fn"}[5m])) by (le))`, and `kube_pod_labels{label_function_knative_dev_name="..."}` while pods run. All return exactly the selected function.
3. **Selected namespace**: `keda_scaler_metrics_value{exported_namespace="faas-demo"}`, `rate(interceptor_request_count_total{route_namespace="faas-demo-2"}[5m])`, `kube_pod_labels{namespace="faas-demo",label_boson_dev_function="true"}`. All return exactly the namespace's functions.

Attribution labels that make this work:

| Series family | Function attribution | Namespace attribution | Present at zero replicas |
|---|---|---|---|
| `keda_scaler_*` | `scaledObject` (name convention on Kafka path) | `exported_namespace` | yes |
| `keda_resource_registered_total` | (per CRD type, not per function) | `exported_namespace` | yes |
| `interceptor_request_*` | `route_name` (function name) | `route_namespace` | yes (interceptor always runs) |
| `kube_pod_labels` / pod metrics | `label_function_knative_dev_name`, `label_boson_dev_function` | `namespace` | **no** |
| `kube_horizontalpodautoscaler_*` | `horizontalpodautoscaler=keda-hpa-<so>` | `namespace` | yes |
| external metrics API | `labelSelector=scaledobject.keda.sh/name` | path | yes |

### 14. Capabilities requiring deployment or runtime changes

1. **Label the Kafka-path ScaledObject with function identity** (func CLI or plugin scaffold): makes the functions-overview query label-based instead of name-convention-based; KEDA then propagates the labels to the HPA [S12]. The HTTPScaledObject already does this.
2. **Enable `httpAddon` on the KedaController**: without it, HTTP functions cannot use queue-based scaling at all.
3. **Wire CMA and HTTP add-on telemetry into cluster monitoring** (assets/enable-cma-monitoring.sh): namespace label + prometheus-k8s Role/RoleBinding + interceptor ServiceMonitor; could be shipped by the plugin's operator/chart instead of by hand.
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

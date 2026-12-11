# CONTEXT.md: SRVOCF-1169 KEDA telemetry spike, handover to rework session

> **Update 2026-12-11:** the rework is tracked in [REWORK-PLAN.md](REWORK-PLAN.md), which wins where the two disagree. Out of date below: "nothing committed" (commit `10c78e7` has the earlier long doc version; the working tree has the condensed version the review was made on), and "TODO and Sources untouched" (both sections stay, but their content may now be updated, see the plan). The cluster is now OCP v4.22.25.

This file summarizes the SRVOCF-1169 research session (2026-11-17) so a new session can start the document rework (see section 5, Review feedback, and section 7, Next steps) without re-doing the research.

## 1. Task

- Jira: SRVOCF-1169, "Validate KEDA telemetry sources and function-level filtering", spike, Major, assignee Stanislav Jakuschevskij. Feeds SRVOCF-1171 (MVP metrics validation and gap analysis).
- Goal: metric inventory for KEDA (as shipped for OCP 4.22), how each metric is collected and queried, HTTP vs Kafka trigger differences incl. scale-to-zero, GPU offering survey, and proof that metrics can be filtered to functions on three levels (cluster-wide overview, single function, namespace), plus gap documentation.
- Branch: `SRVOCF-1169-validate-keda-telemetry-sources`. Nothing committed yet; all outputs are under untracked `docs/research/SRVOCF-1169-keda-metrics/`.
- Out of scope: Knative-deployed functions telemetry, requirement-to-metric matrix, console UI integration, implementing gaps.
- Writing style: no em dashes anywhere. Every claim in the docs carries a numbered source link.

## 2. Research outputs (all under `docs/research/SRVOCF-1169-keda-metrics/`)

Documents:

- `docs/research/SRVOCF-1169-keda-metrics/keda-telemetry-sources.md`: main research doc. Phase 1 (docs/source recon) in Findings 1-8, phase 2 (live PoC) in sections 9-14, 19 sources (S1-S19). TODO checklist at top tracks the spike's acceptance criteria; TODO and Sources sections must stay untouched during rework.
- `docs/research/SRVOCF-1169-keda-metrics/gpu-scaling.md`: GPU companion doc (written by a research subagent), 31 verified sources (S1-S31). Covers GPU scaling routes, DCGM exporter metrics and label attribution, OpenShift GPU monitoring setup, dev-cluster testing without GPUs.

Reproducible assets (`docs/research/SRVOCF-1169-keda-metrics/assets/`):

- `install-cma.sh`: installs CMA 2.19.0-4 via OLM into openshift-keda (Subscription + KedaController CR).
- `install-kafka.sh`: installs Streams for Apache Kafka 3.2.2-7 (amq-streams) + single-broker KRaft Kafka cluster `demo-cluster` in namespace `faas-kafka`, topic `demo-topic` is created via KafkaTopic (note: the topic creation step is in the session transcript, currently NOT in the script; the script only installs operator + Kafka CR using kafka.strimzi.io/v1 KRaft + KafkaNodePool).
- `enable-cma-monitoring.sh`: wires CMA + HTTP add-on telemetry into cluster monitoring: labels openshift-keda with `openshift.io/cluster-monitoring=true`, creates `prometheus-k8s` Role/RoleBinding in openshift-keda, adds a ServiceMonitor for the HTTP add-on interceptor (selector `app.kubernetes.io/name: http-add-on`, `component: interceptor`).
- `query-prom.sh '<promql>'`: runs a PromQL query via `oc exec` into the thanos-querier pod (the console's Observe -> Metrics path).
- `query-poc.sh [1|2|3]`: the three-level filtering PoC queries (1 = cluster-wide overview, 2 = selected function, 3 = selected namespace).
- `make-kafka-traffic.sh [n]`: produces messages to demo-topic from a Strimzi-image pod to generate consumer lag.
- `functions/kafka-fn/`: Go function, `func.yaml` with `deployer: keda`, `invoke: cloudevent`, kafka trigger (lagThreshold 5), `run.kafka` config pointing at demo-cluster. Handler signature is CloudEvents-style (the default http template crashes with `invoke: cloudevent`; function.go was rewritten accordingly).
- `functions/http-fn/`: Go function, `func.yaml` with `deployer: keda`, http trigger (targetValue 5).

## 3. Environment facts and quirks (needed to redeploy)

Cluster state NOW: the dev cluster was recreated after phase 2, it is EMPTY (OCP 4.22 ROSA, we are cluster admin, `oc` works). CMA, Kafka, namespaces, functions from phase 2 are gone. Redeployment takes ~10 min with the assets scripts.

Deployment quirks discovered (all worked around in the session):

- Internal registry: expose the default route first: `oc patch configs.imageregistry.operator.openshift.io/cluster --patch '{"spec":{"defaultRoute":true}}' --type=merge`. Registry host was saved to /tmp on the old host; get it fresh via `oc get route default-route -n openshift-image-registry`.
- Pushing images: `~/.docker` and `~/.config/func` are not writable in this environment (sandbox deny). `func deploy` needs credentials via env vars: `export FUNC_USERNAME=$(oc whoami) FUNC_PASSWORD=$(oc whoami -t)` (the viper-based credential loader); `XDG_CONFIG_HOME=/tmp/...` + `creds auth.json` also works but the env vars are simpler.
- Pulling images: functions deployed via the external registry route URL need an image pull secret per namespace: `oc create secret docker-registry registry-route-creds -n <ns> --docker-server=<route> --docker-username=$(oc whoami) --docker-password=$(oc whoami -t)`, then `func deploy ... --image-pull-secret registry-route-creds`.
- Go build cache: `export GOPATH=/tmp/... GOCACHE=/tmp/...` (home paths not writable).
- Full working deploy command pattern (from session):
  ```
  REGISTRY=$(oc get route default-route -n openshift-image-registry --template='{{.spec.host}}')
  export DOCKER_CONFIG=/tmp/docker FUNC_USERNAME=$(oc whoami) FUNC_PASSWORD=$(oc whoami -t) GOPATH=/tmp/go GOCACHE=/tmp/gocache
  func deploy -p <fn> --builder host --registry "$REGISTRY/<ns>" --registry-insecure --image-pull-secret registry-route-creds
  ```
- func CLI v0.51.0 has a native KEDA deployer: `--deployer keda` (knative | raw | keda). Kafka trigger creates ScaledObject `<fn>-kafka` + a `kafka-runtime` sidecar consuming Kafka and delivering CloudEvents to the user container. HTTP trigger creates an `HTTPScaledObject` + interceptor-bridge Service + ScaledObject with `external-push` trigger; requires the HTTP add-on on the cluster (see 4.3).
- The KafkaTopic `demo-topic` (3 partitions, strimzi.io/cluster: demo-cluster) was applied ad hoc; the Kafka producer pod image to use: `registry.redhat.io/amq-streams/kafka-42-rhel9@sha256:f688be965783079c330d8c5a89b85ea6dfed6a92850f2a0c1338cb188c3cf4d8` (same image as the broker pods; producer script at `assets/make-kafka-traffic.sh`).
- `kubectl port-forward` from this environment is unreliable (processes get killed); use `oc exec` into monitoring pods instead (pattern in `query-prom.sh`).
- Occasional transient `error: open ~/.kube/config: permission denied` from `oc`: retry, it resolves itself.
- Brave search skill has no API key; web research was done with curl against GitHub raw content, keda.sh (hugo-rendered, prefer raw markdown in `kedacore/keda-docs`), and docs.redhat.com (SPA; fetch the single-page book HTML and strip tags).

## 4. Key research findings (facts to carry into the rework)

1. Versions: OCP 4.22 ships CMA 2.19.0-4 = Red Hat build of upstream KEDA 2.19.0 (verified live: CSV `custom-metrics-autoscaler.v2.19.0-4`, `keda_build_info{version="2.19.0"}`). Upstream KEDA is at 2.21.1. IMPORTANT for rework: use upstream KEDA **2.19** docs as inventory source (https://keda.sh/docs/2.19/integrations/prometheus/, raw at https://raw.githubusercontent.com/kedacore/keda-docs/main/content/docs/2.19/integrations/prometheus.md), not 2.21. The live scrape matched the 2.19 docs exactly: `keda_build_info`, `keda_scaler_active`, `keda_scaled_object_paused`, `keda_scaler_metrics_value`, `keda_scaler_metrics_latency_seconds`, `keda_scaler_detail_errors_total`, `keda_scaled_object_errors_total`, `keda_trigger_registered_total`, `keda_resource_registered_total`, `keda_internal_scale_loop_latency_seconds`. The 2.1 table rows `keda_scaler_empty_upstream_responses_total` and `keda_scaler_http_*` and the `--enable-high-cardinality-metrics-labels` sentence in the current doc are 2.20+/2.21 features and must be removed or marked.
2. Red Hat CMA docs metric names are STALE: they list `keda_scaler_activity`, `keda_scaler_errors`, `keda_resource_totals` etc.; the live 2.19.0-4 exposes the upstream names only.
3. HTTP add-on IS shipped by CMA, opt-in and undocumented: `oc patch kedacontroller keda -n openshift-keda --type=merge -p '{"spec":{"httpAddon":{"enabled":true}}}'` brings up `keda-add-ons-http-{operator,interceptor,scaler}`. CRDs httpscaledobjects/interceptorroutes are installed by default. The CMA-shipped interceptor is pre-1.0: it exposes `interceptor_request_count_total`, `interceptor_request_concurrency`, `interceptor_request_duration_seconds` (labels code, method, route_name, route_namespace) but NOT the upstream-1.0 cold-start metrics (cold_start label, interceptor_cold_start_duration_seconds, interceptor_cold_start_rejections_total).
4. CMA telemetry is NOT scraped by the platform Prometheus out of the box: (a) openshift-keda lacks the `openshift.io/cluster-monitoring=true` label required by the platform Prometheus serviceMonitorNamespaceSelector, (b) the `prometheus-k8s` SA has no Role in openshift-keda (SD fails with "cannot list services/endpoints/pods"). Fix scripted in enable-cma-monitoring.sh (mirrors CMO's pattern, compare Role prometheus-k8s in openshift-console). Also no ServiceMonitor exists for the HTTP add-on interceptor (port 2223); the script adds one.
5. Attribution labels: `keda_scaler_*` series carry `namespace`, `scaledObject`, `scaler`, `metric`, `triggerIndex` by default. In the platform Prometheus the KEDA-side `namespace` becomes `exported_namespace` (label collision with the scrape target). On the Kafka path the ScaledObject is named `<fn>-kafka` (func convention), so function attribution is by name convention; func does NOT label the ScaledObject with function identity labels, but DOES label the Deployment and pod template with `boson.dev/function=true`, `function.knative.dev/name`, `function.knative.dev/runtime`. The HTTPScaledObject carries the function labels. KEDA propagates all ScaledObject labels to the HPA it creates (HPA labels: app.kubernetes.io/managed-by=keda-operator, name=keda-hpa-<so>, part-of=<so>, scaledobject.keda.sh/name=<so>).
6. External metrics API works per ScaledObject: `oc get --raw "/apis/external.metrics.k8s.io/v1beta1/namespaces/faas-demo/s0-kafka-demo-topic?labelSelector=scaledobject.keda.sh%2Fname%3Dkafka-fn-kafka"`; names in ScaledObject `.status.externalMetricNames` (kafka-fn: `s0-kafka-demo-topic`; http-fn: `s0-http-faas-demo-2_002Fhttp-fn` per the live scaler label). cpu/memory triggers resolve via the core metrics.k8s.io Metrics Server instead.
7. Scale-to-zero verified end to end: producing 300 messages scaled kafka-fn 0->1 (event `KEDAScaleTargetActivated ... triggered by s0-kafka-demo-topic`), drained the lag, then 0 (`KEDAScaleTargetDeactivated`). HTTP cold start verified: request through the interceptor bridge answered 200 in 2.9s from 0 replicas; duration recorded in `interceptor_request_duration_seconds_sum` = 2.915.
8. Filtering PoC verified on all three levels via thanos-querier. Cluster-wide: `keda_scaler_metrics_value{type="scaledobject"}` lists all ScaledObjects (includes KEDA-internal ones); restricting to functions via join with `kube_pod_labels{label_boson_dev_function="true"}` works but drops functions at zero replicas (pods gone). Always-present backbone: `kube_horizontalpodautoscaler_*` (note: `kube_horizontalpodautoscaler_labels` had 0 series; `kube_horizontalpodautoscaler_spec_min_replicas` existed). OCP's kube-state-metrics exposes NO `kube_deployment_labels` (verified: 0 series).
9. Gaps (current doc section 8 has 11): HTTP add-on undocumented/off/pre-1.0/no ServiceMonitor; no CloudEventSource in CMA; unlabeled Kafka-path ScaledObject; no GPU scaler in KEDA (Prometheus trigger + DCGM only); pod metrics vanish at zero; CMA-to-monitoring wiring missing; exported_namespace rename; no kube_deployment_labels on OCP KSM; high-cardinality flag irrelevant for core series (and not in 2.19); UWM off; stale RH docs.
10. Kafka trigger is a CORE KEDA scaler (no add-on needed). The "event add-on" that does not exist refers to CloudEvent egress (CloudEventSource CRD, eventing.keda.sh, experimental, not in CMA). KEDA's "event-driven autoscaling" marketing term collides with this; the review misread the doc here and the rework must disambiguate explicitly.
11. GPU (companion doc): only CMA-supported route is the Prometheus trigger against DCGM exporter metrics; DCGM series carry pod/namespace/container labels by default, per-function pod-label enrichment opt-in; no GPU hardware on dev cluster; full chain testable with fake DCGM exporters (crazytaxii/fake-dcgm-exporter, saiakhil2012/dcgm-fake-gpu-exporter); pmady/keda-gpu-scaler is real and maintained but relies on the `external` trigger which CMA does not document. GPU node TODO remains open (decision pending).

## 5. Review feedback (verbatim, as submitted 2026-11-17 via Plannotator)

> **Global comments**
>
> In every section where you list multiple metrics you should use a table with columns for the metric name, meaning, brief example.
>
> Very good research. I have a lot of comments. We need to re-work this document step by step.
>
> Lets first agree (or brainstorm) on  a new structure for this document and then go section by section re-working the content incorporating my comments.
>
> **docs/research/SRVOCF-1169-keda-metrics/keda-telemetry-sources.md**
>
> (on "Inventories below come from the upstream 2.21 docs [S3], cross-checked against the CMA docs [S1];")
> We're on a 4.22 cluster with CMA 2.12.0-4 so check the inventories from upstream KEDA 2.19.0 and cross-check them with the CMA docs for the same version.
>
> (on "Errors per scaler")
> What are those? Number of errors from the CMA autoscaling component? Not the Function it scale, right?
>
> (on "Empty upstream responses per scaler")
> What is this? Provide simple example
>
> (on "keda_scaled_object_errors_total / keda_scaled_job_errors_total")
> Whats the difference to keda_scaler_detail_errors_total?
>
> (on "Outbound HTTP requests during metric collection")
> What is this? Give simple example
>
> (on "Plus Operator SDK framework metrics")
> What are those? Are they relevant for Functions?
>
> (on "keda_scaler_metrics_value and keda_scaler_active are the ones a functions dashboard consumes most directly (per-trigger value, e.g. Kafka lag).")
> What is the value for? Provide simple example for 2 example values and the keda_scaler_active.
>
> (on "Scaler HTTP/gRPC request metrics only get high-cardinality labels ... behind --enable-high-cardinality-metrics-labels=true [S3], which the KedaController CR does not expose (moot for the core series, see 10.2).")
> Don't understand this. I had to look into 10.2 to understand how the metrics are supposed to work and to be fetched. The entire section and table assumes the reader knows how metrics are working and how they are fetched. Before the Findings section you need to provide a brief section with how metrics are working and how to they are gathered with real world examples from the components you deployed and tested. The reader should be introduced via practical examples. And then you begin with the Findings.
>
> (on "2.2 KEDA Metrics Adapter (keda-metrics-apiserver deployment)")
> What does that mean? Should one then use this adapter to gather metrics instead of the operator above?
>
> (on "keda_internal_metricsservice_grpc_client_* family, Operator SDK and apiserver_* metrics")
> What does * mean? what are the available metrics which you can get?
>
> (on "The adapter also serves the external metrics API (external.metrics.k8s.io/v1beta1), not Prometheus but queryable per ScaledObject")
> Whats the difference? Which should we use? Why are both offered?
>
> (on "Metric names per ScaledObject are in .status.externalMetricNames")
> List them.
>
> (on "This is a per-function, synchronous read path needing no Prometheus.")
> And what implications does it have for us?
>
> (on "cpu/memory triggers are the exception: they resolve through the standard metrics.k8s.io Metrics Server")
> What standard metrics server? Does it mean not from the KEDA Metrics Adapter? Does it mean if we want cpu / memory metrics we look somewhere else?
>
> (on "2.3 CMA-documented metric list (stale)")
> Best is you list here what the Red Hat docs list, what the live cluster with CMA 2.19.0-4 actually exposes and if its from the upstream docs for 2.19 link to that doc.
>
> (on "webhook metrics")
> What are those webhook metrics, are they relevant for us?
>
> (on "2.5 Kubernetes events")
> Ok, good to list this. But will we use them from the Kuberenetes Events OR will we gather those through some unified API from KEDA metrics Adapter?
>
> (on "2.4 Admission webhooks")
> Do we need anything from here for Functions? If yes, why? if no, why?
>
> (on "Verified live: none of that works out of the box, see 9.")
> You figured it out so say it doesn't work out of the box but works with a fix and briefly summarize the fix in one sentence and reference for more details to the exact section.
>
> (on "The CMA-shipped interceptor is pre-1.0: ... Without the add-on, HTTP functions would fall back to the Prometheus trigger ...")
> Don't understand. Does CMA 2.19.0-4 which we can install on OCP 4.22 provide the metrics listed above or not? List what it provides.
> You have an OCP 4.22 cluster running, where you need to install CMA. Verify.
>
> (on "consumer-group offset lag")
> What is that?
>
> (on "5. HTTP vs Kafka triggers, scale-to-zero")
> From section 4 you say there is no Event add-on for scaling based on events. But here 5 compares HTTP triggers with Kafka. I am confused. Does CMA supports Kafka i.e. event triggers? Is this supported by CMA out of the box without an add on like for HTTP?
>
> (on "HTTP: queue depth/concurrency via the http add-on (see 3)")
> I don't see any entries in 3 which say queue depth or queue concurrency. I see only interceptor_request_concurrency.
>
> (on "The Prometheus trigger (rate(http_requests_total[2m]) from app or router) is the fallback [S1][S11].")
> What is this?
>
> (on "Monitoring consequence: at zero replicas pod-level series ... disappear ...")
> Very good finding.
>
> (on "Scale-to-zero [S9]: KEDA owns 0->1, the HPA owns 1->N. ...")
> What value does this section bring? Explain before changing or removing.
>
> (on "kube-state-metrics and platform series.")
> what are those two?
>
> (on "The functions-overview level needs a selector distinguishing function workloads from everything else ...")
> Devide the current section into two sections, one for function level and one for function overview and put this important detail in the function overview.
>
> (on "OCP's kube-state-metrics exposes no kube_deployment_labels (13) ...")
> Don't understand this. Explain with simple short example.
>
> (on "Scaler high-cardinality labels behind a flag ...")
> Don't understand this (like I didn't above). What does that mean for us? Is it relevant?
>
> (on "CMO")
> What is CMO?
>
> (on "thanos-querier,")
> I read this the first time -> this looks like a central entry point, so we probably need get all the metrics via this central mechanism?
>
> (on "2.3")
> Why 2.3? Isn't 2.19 what we're using?
>
> (on "triggerIndex")
> Whats that?
>
> (on "11. HTTP add-on on CMA, verified live")
> Great section!
> How did you gathered those metrics? provide example command.
>
> (on "12. Kafka path and scale-to-zero, verified live")
> So we have an Event trigger after all! Why didn't you properly say that in the event section above?
> Why aren't you collecting similar metrics here like in the HTTP section? The look differently. Can't you do it the same way and also provide a command for how to do it? Or is it not possible for Event functions? If not, why?
>
> (on "13. Filtering PoC (three levels, verified)")
> Does it make sense to do this section like that? For each of the list items:
> - brief description what it's about
> - then formatted "code section" with the command how to get the metrics you need
> - then another formatted "code section" with the results? Or a table with the results?
>
> (on "The always-present backbone is")
> Can we get the same metrics from the HPA and scaled object which we lose when the pod scales down?
>
> (on "Attribution labels that make this work:")
> What does attribution mean? I don't get this table. Provide example.
>
> (on "could be shipped by the plugin's operator/chart")
> We can tell tha CMA team to add that. We're close.
>
> (on "Enable user-workload monitoring if functions expose their own Prometheus metrics and per-namespace dashboards must query them as non-admin users.")
> Don't understand this.
>
> (on "14. Capabilities requiring deployment or runtime changes")
> Good section but it's points need to go additionally visible as a "Note: ..." or "Info: ..." into each affected sections.

## 6. Verdicts agreed in session (do not silently re-litigate)

- Review pushback (correct as written): "CMA 2.12.0-4" is a typo, it is 2.19.0-4 (live evidence in doc section 10.1); "2.3" is a section number, not a version; Kafka trigger is core and always was, the "event add-on" that does not exist was about CloudEvent egress, the doc's wording caused this misreading.
- Review confirmed (real issues): use upstream 2.19 docs (catches two non-2.19 metric rows and the mis-versioned high-cardinality-flag sentence in current section 2.1); tables with name/meaning/example everywhere; a background section on how metrics work and how they were gathered before Findings; explicit statement of which interceptor metrics CMA 2.19.0-4 actually provides; split section 7 into function-level vs functions-overview; per-level command+result format in the PoC section; Notes cross-links from section 14 into affected sections; glossary items (lag, attribution, triggerIndex, KSM/platform series, CMO, kube-state-metrics, admission/webhook metrics relevance, Operator SDK metrics relevance, adapter role, external metrics API vs Prometheus, cpu/memory via core Metrics Server, events via K8s API only, scale-to-zero section value justification, thanos-querier as the central query entry).
- Section 14 "operator/chart" point becomes: raise the ServiceMonitor/RBAC wiring with the CMA team (their ServiceMonitors are broken out of the box).
- Kafka vs HTTP metrics asymmetry is inherent: no proxy component in the Kafka path, so no per-request metrics; what exists is lag/active signal + events; optional deeper source: Strimzi Kafka Exporter (per topic/consumer-group).

## 7. Next steps for the new session

1. Start from this file. Read `docs/research/SRVOCF-1169-keda-metrics/keda-telemetry-sources.md` and `gpu-scaling.md`.
2. Agree the proposed new structure with the user FIRST (per the review's global comment), then rework section by section. Proposed structure (presented, not yet approved):
   1. Background: how the telemetry works and how we read it (components, two read paths, actual commands, glossary)
   2. Environment (versions, scripts, reproduction)
   3. Metric inventory, live-verified (name | component | meaning | example; stale-RH-docs subsection)
   4. HTTP add-on metrics (CMA-provided vs upstream-1.0-only)
   5. Trigger types: Kafka (core) vs HTTP (add-on), renamed to kill the "event" confusion
   6. Scale-to-zero and what dashboards can still see
   7. Filtering (functions overview / single function / namespace; attribution by example)
   8. Filtering PoC (per level: description, command, result)
   9. Collection setup (broken out of the box + fix)
   10. Gaps and required changes (with Note cross-links)
   11. Sources / TODO (unchanged)
3. TODO and Sources sections stay untouched in the rework.
4. Live re-verification wanted during rework (cluster is empty; use the assets scripts and section 3 quirks to redeploy in ~10 min): exact kube_horizontalpodautoscaler_* series list, http-fn's .status.externalMetricNames, and regenerate the example values for the name/meaning/example tables from the live cluster.
5. GPU node deployment TODO stays open (feasibility researched, decision pending, no hardware).
6. Nothing is committed yet; committing the docs (and Jira ticket update) needs the user's approval.

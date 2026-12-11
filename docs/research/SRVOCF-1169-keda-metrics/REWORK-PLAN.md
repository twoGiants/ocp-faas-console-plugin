# SRVOCF-1169: keda-telemetry-sources.md rework plan

> Execution: inline in this session (superpowers:executing-plans), one doc section per review cycle. Checkboxes track progress.

**Goal:** Rework [keda-telemetry-sources.md](keda-telemetry-sources.md) so a reader who knows OpenShift but not the monitoring stack can follow it. The test setup and a practical background come first, built on the two sample functions. Topic sections follow, each combining doc research with live evidence, and every metric list is a table.

**Approach:** Agree the outline first (below). Then redeploy the dev cluster and capture fresh live evidence. Then rework one section at a time in doc order and stop after each one for the user's review. The Summary and a final consistency pass come last.

**Spec:** review feedback in [CONTEXT.md](CONTEXT.md) section 5 (numbered R1-R44 below) and the feedback rounds on the outline (F1-F15 below).

## Status (resume here)

Paused Friday 2026-12-11. The user reviewed and approved this plan. Nothing is committed: the work files are untracked, and the doc's uncommitted working-tree version is the baseline.

Next: Task 1 (redeploy the dev cluster, capture evidence E1-E11), then Task 2.

Before starting:

- Read this plan, then [CONTEXT.md](CONTEXT.md) section 3 (environment quirks: registry default route, image pull secret, `FUNC_USERNAME`/`FUNC_PASSWORD`, `GOPATH`/`GOCACHE` under /tmp, port-forward unreliable) and section 4 (key facts).
- Clusters live about 8 hours. Monday starts on a new, empty cluster: check `oc whoami` and `oc version`, update the OCP version in the conventions if it differs from v4.22.25, then redeploy from scratch (Task 1).
- Because of the 8-hour lifetime, capture all evidence (E1-E11) in one go and save the raw outputs to `evidence/` right away. The writing tasks work from `evidence/`, not from the live cluster. If a later section needs a re-check, redeploy with the scripts.
- The sample functions' `func.yaml` files still name the old cluster's registry route, so `deploy-functions.sh` must pass the current route via `--registry`.
- Working style: the user reviews messages and sections with Plannotator annotations. Stop after each section for review.

## Decisions

Process:

- Baseline: the working-tree version of keda-telemetry-sources.md (the condensed version the review was made on). Commit `10c78e7` has the earlier long version.
- Doc research and live evidence for a topic sit in the same section. The phase 1 / phase 2 split goes away.
- Work files (this plan, CONTEXT.md, `evidence/`) live in this directory. Commits, pushes and Jira updates only with explicit approval.
- gpu-scaling.md stays as it is (no review comments).

Context from the user (2026-12-11), shapes sections 2, 9 and 10:

- Metrics are not read through the console. The plugin backend queries them and serves them to the plugin frontend through its own API endpoint(s).
- Two metric views: a **functions overview** with all of the user's functions, narrowed by the OCP project filter (all projects or one project), and a **function view** for a single function.
- The role does not matter (cluster admin, project admin, developer). Every user has access to at least one namespace and sees the metrics of all functions in the namespaces they can access, in the overview and per function.
- The spike's three filtering levels map onto the two views: "cluster-wide" is the overview with all projects selected (the whole cluster only for a cluster admin), "selected namespace" is the overview with one project selected, "selected function" is the function view.
- Consequence to verify (E10): per [docs/ARCHITECTURE.md](../../ARCHITECTURE.md) the backend acts with the caller's OCP token and keeps no cluster credentials. Applied to metrics, a namespace user's query goes through the namespace-scoped (tenancy) endpoint of thanos-querier, which only returns series whose `namespace` label matches. KEDA and interceptor series are filed under the namespace of the pod that produced them, for example `keda_scaler_metrics_value{namespace="openshift-keda", exported_namespace="faas-demo", scaledObject="kafka-fn-kafka"}`, so they would be invisible to that user.
- Decision (user, 2026-12-11): option A is the way to go. The doc recommends A and mentions B as a potential fallback.
  - A (recommended): fix the labels at collection time (ServiceMonitor `honorLabels` or `metricRelabelings`), so those series carry the function's namespace in `namespace`. The backend keeps acting as the user. CMA-side change, raise it with the CMA team together with the monitoring wiring.
  - B (potential fallback): the backend queries with its own cluster-wide metrics permission, checks the user's namespace access itself, and filters on `exported_namespace` / `route_namespace`. Works today, but the backend would hold a cluster-wide credential, which the current architecture avoids.
  - The external metrics API (namespaced, normal RBAC, so the user's token works) is a fallback for current values only: no history, so no charts.

Conventions for every section:

- Every list of several metrics is a table: Metric | Meaning | Example (live) | Relevant for functions?
- Cross-references read "section 4.2" and link to the anchor.
- Versions always carry a `v` prefix: CMA v2.19.0-4, KEDA v2.19.0, OCP v4.22.25, func v0.51.0, HTTP add-on v1.0, Streams for Apache Kafka v3.2.2-7.
- Metric inventory source: upstream KEDA v2.19 docs, cross-checked with the Red Hat CMA v2.19.0-4 docs (OCP v4.22) and the live cluster. Features from KEDA v2.20+ are marked as not available.
- Gaps and required changes also appear as `> **Note:** ...` callouts in each affected section.
- New terms get a one-line explanation at first use and an entry in the glossary (section 2).
- No em dashes. Every claim carries a numbered source.
- Sources: the section stays at the end. Entries are updated in place when the cited version changes (for example 2.21 doc links become v2.19 links). New sources are appended.
- TODO: the section stays at the top. Done items stay, new items are added as we go, open items move to the bottom, section references follow the new numbering.

## Target outline

| Section | Content | Replaces |
|---|---|---|
| Header, TODO | Header facts updated (OCP v4.22.25, status). TODO handled per Decisions | header, TODO |
| Summary | Key findings, each linked to its section. Written last | new |
| 1. Test setup | Cluster and versions. The two sample functions. Every command needed to set the cluster up for live testing, in order. The most used live-testing commands. Environment quirks | 1, phase 2 intro, CONTEXT.md section 3 |
| 2. Background | The components. One Kafka and one HTTP signal traced end to end. The four read paths (Prometheus via thanos-querier, external metrics API, core metrics API for cpu/memory, Kubernetes events), each with a command. Which path or paths the plugin backend should use, with which identity, and why (see Context from the user). Glossary | parts of 2.2, 2.5, 10.3 |
| 3. Collection setup | Opens in plain words: after installing CMA, OpenShift monitoring does not collect its metrics. The two missing pieces plus the missing interceptor ServiceMonitor. The one-script fix. Every later PromQL query depends on it. Note: raise with the CMA team | 2.6, 9 |
| 4. Metric inventory | Live-verified tables for keda-operator, keda-metrics-apiserver (Prometheus series and external metric names), admission webhooks, Kubernetes events. Red Hat docs vs live cluster vs upstream v2.19 as a table. KEDA v2.20+ metrics marked as not available | 2.1-2.5, 10 |
| 5. Trigger types | How functions get scaled on CMA: event source (Kafka, built-in scaler) vs HTTP (add-on). Implications of built-in vs add-on. The "event add-on" question (does not exist and is not needed; CloudEventSource is event egress and not in CMA). The Prometheus-trigger fallback explained | 4, 5 |
| 6. HTTP-scaled functions | What is needed (httpAddon, interceptor ServiceMonitor, func http trigger). Request flow through the interceptor. Metrics CMA's build exposes vs upstream v1.0 only, as a table. Commands. "Queue" wording fixed | 3, 11 |
| 7. Event-scaled functions (Kafka) | What is needed (CMA only, a Kafka cluster, func kafka trigger with the kafka-runtime sidecar). Available metrics as a table, with commands. Why fewer than HTTP (nothing in the message path counts requests). How to get more (Strimzi Kafka Exporter, the function's own metrics) | 5, 12 |
| 8. Scale-to-zero | Scale-to-zero mechanics (R28: discuss their value before changing). Series lost at zero vs kept, as a table. Which HPA/ScaledObject series stand in and which cannot | part of 5, 13 |
| 9. Filtering to functions | Attribution explained by example. 9.1 functions overview: all of the user's functions, narrowed by the project filter, shown for both filter states (all projects, one project). 9.2 function view: a single function. Each as description, command, result. Maps the TODO's three levels onto the two views. 9.1 also explains the `namespace` vs `exported_namespace` / `route_namespace` problem with the kafka-fn example, and options A (recommended) and B (fallback). Attribution table | 7, 13 |
| 10. Gaps and required changes | One table: gap, impact, fix and owner, section. Mirrored as Notes in the affected sections | 8, 14 |
| 11. GPU workloads | Pointer to gpu-scaling.md | 6 |
| Sources | Updated in place, new entries appended | Sources |

## Live evidence to capture

Saved under `evidence/` (raw outputs, commit decision later). Feeds the example columns and every "verified live" claim.

- [ ] E1 Versions: OCP, CMA CSV, `keda_build_info`, HTTP add-on images, Streams for Apache Kafka CSV, func
- [ ] E2 Full `/metrics` scrape of keda-operator, keda-metrics-apiserver, keda-admission-webhooks, and the HTTP add-on interceptor, scaler and operator: metric names plus function-related sample lines, including the Operator SDK / controller-runtime families and the webhook metrics
- [ ] E3 Prometheus targets before and after enable-cma-monitoring.sh (`up{namespace="openshift-keda"}`), plus the service discovery error before the fix
- [ ] E4 `.status.externalMetricNames` of both ScaledObjects, and external metrics API reads for both
- [ ] E5 All `kube_horizontalpodautoscaler_*` series for `keda-hpa-*`, at zero and at one or more replicas
- [ ] E6 Pod-level series while running vs at zero (`kube_pod_labels`, container CPU/memory, readiness). `keda_scaler_active` transitions. Scale events for both functions
- [ ] E7 HTTP: a cold-start request through the bridge Service and the resulting interceptor series. Scaler series. Absence of the v1.0 cold-start metrics
- [ ] E8 Kafka: lag over a traffic burst, latency and error series. Whether the kafka-runtime sidecar serves metrics (its container declares only health probes, per func v0.51.0 `pkg/k8s/deployer.go`). Strimzi Kafka Exporter series if enabled
- [ ] E9 Core metrics API: which component serves `metrics.k8s.io` on OCP v4.22.25, plus a pod read
- [ ] E10 Namespace-scoped reads (decides the backend's read path, see Context from the user):
  - (a) With a token that only has `view` in a function namespace, query the thanos-querier tenancy endpoint (port 9092, `namespace=<ns>`). Expected: pod and HPA series come back, KEDA and interceptor series do not
  - (b) Test option A: relabel at collection time so those series carry the function namespace in `namespace`, then repeat (a). Check whether the KedaController reverts edits to its own ServiceMonitors
  - (c) Confirm option B: a cluster-wide token filtering on `exported_namespace` / `route_namespace` (already shown as admin in the old PoC)
  - (d) Overview with all projects for a user with several namespaces: the tenancy endpoint probably takes one namespace per request, so the backend would send one query per namespace and merge the results. Verify, and check for a multi-namespace alternative
- [ ] E11 A real scaler error (deliberately broken ScaledObject in a scratch namespace) to give live examples for `keda_scaler_detail_errors_total` and `keda_scaled_object_errors_total`

## Review comment map

R = review on the doc (CONTEXT.md section 5, in order). F = feedback on the outline (2026-12-11).

| # | Comment (short) | Section | Done |
|---|---|---|---|
| R1 | Table (name, meaning, example) wherever several metrics are listed | all | [ ] |
| R2 | Agree the structure first, then go section by section | process | [x] |
| R3 | Use upstream v2.19 docs, cross-check the CMA docs of the same version (2.12.0-4 was a typo for v2.19.0-4) | 4 | [ ] |
| R4 | "Errors per scaler": errors of the autoscaling component, not of the function? | 4 | [ ] |
| R5 | "Empty upstream responses": what is it, example | 4 (v2.20+ only) | [ ] |
| R6 | `keda_scaled_object_errors_total` vs `keda_scaler_detail_errors_total` | 4 | [ ] |
| R7 | "Outbound HTTP requests during metric collection": what is it, example | 4 (v2.21 only) | [ ] |
| R8 | Operator SDK framework metrics: what are they, relevant for functions? | 4 | [ ] |
| R9 | `keda_scaler_metrics_value` / `keda_scaler_active`: what for, two value examples and an active example | 2, 4 | [ ] |
| R10 | High-cardinality sentence unclear; add a practical background section before Findings | 2, 4 | [ ] |
| R11 | Metrics adapter: what is it, use it instead of the operator? | 2, 4 | [ ] |
| R12 | What `*` means in metric families; list the metrics | 4 | [ ] |
| R13 | External metrics API vs Prometheus: difference, which to use, why both exist | 2 | [ ] |
| R14 | List the `.status.externalMetricNames` | 4 | [ ] |
| R15 | "Per-function synchronous read path": implications for us | 2 | [ ] |
| R16 | cpu/memory via `metrics.k8s.io`: which server, look elsewhere? | 2 | [ ] |
| R17 | Red Hat docs vs live cluster vs upstream v2.19, with links | 4 | [ ] |
| R18 | Webhook metrics: what are they, relevant? | 4 | [ ] |
| R19 | Events via the Kubernetes API or via a unified API from the adapter? | 2, 4 | [ ] |
| R20 | Admission webhooks: needed for functions, why or why not | 4 | [ ] |
| R21 | "Does not work out of the box": say it works with a fix, give the fix in one sentence, link the exact section | 3 | [ ] |
| R22 | Which interceptor metrics does CMA v2.19.0-4 provide? List them, verify live | 6 | [ ] |
| R23 | "Consumer-group offset lag": what is it | 2, 7 | [ ] |
| R24 | Does CMA support Kafka (event) triggers out of the box, without an add-on? | 5 | [ ] |
| R25 | "Queue depth" claim vs only `interceptor_request_concurrency` existing | 6 | [ ] |
| R26 | Prometheus trigger fallback `rate(http_requests_total[2m])`: what is it | 5 | [ ] |
| R27 | Pod series vanish at zero: very good finding, keep | 8 | [ ] |
| R28 | Scale-to-zero mechanics paragraph: what value does it bring? Explain before changing or removing | 8 (discuss first) | [ ] |
| R29 | kube-state-metrics and platform series: what are they | 2 | [ ] |
| R30 | Split filtering into function level and functions overview; the selector detail goes to the overview | 9 | [ ] |
| R31 | No `kube_deployment_labels` on OCP: explain with a short example | 9 | [ ] |
| R32 | High-cardinality flag: what does it mean for us, is it relevant? | 4 | [ ] |
| R33 | What is CMO | 2, 3 | [ ] |
| R34 | thanos-querier as the central entry point for all metrics? | 2 | [ ] |
| R35 | "2.3" read as a version | conventions | [ ] |
| R36 | What is `triggerIndex` | 2, 4 | [ ] |
| R37 | HTTP add-on live section: how were the metrics gathered, example command | 6 | [ ] |
| R38 | Kafka is an event trigger after all; why fewer metrics than HTTP; command; if impossible, why | 5, 7 | [ ] |
| R39 | PoC per level: description, command block, result block or table | 9 | [ ] |
| R40 | Can HPA/ScaledObject series replace what is lost at zero? | 8 | [ ] |
| R41 | What does attribution mean; explain the table with an example | 9 | [ ] |
| R42 | Monitoring wiring: tell the CMA team instead of shipping it ourselves | 3, 10 | [ ] |
| R43 | User-workload monitoring sentence unclear | 2, 10 | [ ] |
| R44 | Section 14 points also as Note/Info in each affected section | 10, all | [ ] |
| F1 | Sources may be updated in place; only the section must stay | conventions | [ ] |
| F2 | TODO: done items stay, new ones are added as we go, open ones go to the bottom | TODO | [ ] |
| F3 | Test setup: all setup commands for live testing plus the most used live-testing commands | 1 | [ ] |
| F4 | Recommend which read path or paths to use, with reasoning | 2 | [ ] |
| F5 | Clarify the collection-setup section (answered in chat; the section opens with the plain explanation) | 3 | [ ] |
| F6 | Red Hat docs vs live vs upstream as a table | 4 | [ ] |
| F7 | Implications of built-in vs add-on, briefly | 5 | [ ] |
| F8 | Section for event-scaled functions: what is needed, how to get the metrics | 7 | [ ] |
| F9 | GPU as the last section | 11 | [x] |
| F10 | Versions always `v`-prefixed | conventions | [ ] |
| F11 | Work files in this directory, CONTEXT.md moved here | process | [x] |
| F12 | Metrics are read by the plugin backend and served through its own API, not through the console. Namespace users must see all metrics of their namespace's workloads | 2, 9, 10 | [ ] |
| F13 | Explain the `namespace` vs `exported_namespace` problem (answered in chat with the kafka-fn example; the doc needs the same example) | 9, 10 | [ ] |
| F14 | Option A is the way to go; mention B as a potential fallback | 2, 9, 10 | [ ] |
| F15 | Two metric views (overview of all the user's functions narrowed by the project filter, and a single-function view), the same for every role | 9 | [ ] |

## Tasks

Each section task ends with the user's review. The next task starts only after approval. Every task applies the conventions, ticks its rows in the comment map, and updates TODO and Sources as needed.

- [x] Task 0: Move CONTEXT.md here, write this plan
- [ ] Task 1: Redeploy and capture evidence
  - Add the KafkaTopic step to `assets/install-kafka.sh`. Add `assets/deploy-functions.sh` (registry route, pull secrets, `func deploy` for both functions) so section 1 can list short, reproducible commands
  - Run the setup in the order section 1 will document, capture E1-E11
  - Report anything that differs from the current doc before writing sections
- [ ] Task 2: Section 1 Test setup (F3)
- [ ] Task 3: Section 2 Background (R9-R11, R13, R15, R16, R19, R23, R29, R33, R34, R36, R43, F4, F12, F14)
- [ ] Task 4: Section 3 Collection setup (R21, R33, R42, F5)
- [ ] Task 5: Section 4 Metric inventory (R3-R12, R14, R17-R20, R32, R36, F6)
- [ ] Task 6: Section 5 Trigger types (R24, R26, R38, F7)
- [ ] Task 7: Section 6 HTTP-scaled functions (R22, R25, R37)
- [ ] Task 8: Section 7 Event-scaled functions (R23, R38, F8)
- [ ] Task 9: Section 8 Scale-to-zero (R27, R28 discussed before changing, R40)
- [ ] Task 10: Section 9 Filtering to functions (R30, R31, R39, R41, F12-F15)
- [ ] Task 11: Section 10 Gaps and required changes, plus Notes in the affected sections (R42-R44, F12-F14)
- [ ] Task 12: Section 11 GPU pointer (F9)
- [ ] Task 13: Summary, header, TODO tidy (F2)
- [ ] Task 14: Final pass: em dash grep, `v` prefix grep, cross-references resolve, every source cited and reachable, every comment-map row ticked. Then ask about committing

## Review focus (final pass)

- Examples copied from the old cluster instead of re-captured (old OCP v4.22.22 values)
- KEDA v2.20+ facts presented as available on CMA v2.19.0-4
- Content dropped while merging duplicated sections (old 3+11, 5+12, 7+13, 2.6+9, 8+14)
- Terms used before they are explained
- Section references broken by the renumbering (including the TODO list)

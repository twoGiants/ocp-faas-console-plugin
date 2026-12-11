#!/usr/bin/env bash
# SRVOCF-1169: PoC queries proving metrics can be filtered to Serverless
# Function workloads on three levels:
#   1. functions overview (all functions, cluster-wide)
#   2. a selected function
#   3. a selected namespace
#
# Preconditions: enable-cma-monitoring.sh applied, CMA + HTTP add-on enabled,
# sample functions deployed (assets/functions/kafka-fn, assets/functions/http-fn).
#
# Run each section: ./query-poc.sh [1|2|3]  (default: all)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
Q="$HERE/query-prom.sh"

section() { printf '\n=========== %s ===========\n' "$1"; }

level1() {
  section "LEVEL 1: functions overview (cluster-wide)"

  echo "-- All KEDA scaler metric values (every ScaledObject, incl. KEDA's own):"
  "$Q" 'keda_scaler_metrics_value{type="scaledobject"}'

  echo "-- Restrict to Serverless Function workloads: join with pod labels."
  echo "   (kube_deployment_labels is not exposed by OCP's kube-state-metrics,"
  echo "    so the join runs over kube_pod_labels; a pod must exist)"
  "$Q" 'keda_scaler_metrics_value{type="scaledobject"}
    * on (exported_namespace) group_left ()
    label_replace(
      count by (namespace) (kube_pod_labels{label_boson_dev_function="true"}),
      "exported_namespace", "$1", "namespace", "(.*)")'

  echo "-- Function workloads known to the cluster (any state), via HPA ownership:"
  "$Q" 'kube_horizontalpodautoscaler_spec_min_replicas{horizontalpodautoscaler=~"keda-hpa-.*"}'
}

level2() {
  section "LEVEL 2: a selected function"

  echo "-- kafka-fn (Kafka trigger): current consumer-group lag seen by KEDA:"
  "$Q" 'keda_scaler_metrics_value{scaledObject="kafka-fn-kafka", exported_namespace="faas-demo"}'

  echo "-- kafka-fn: is the trigger active (1) or idle (0):"
  "$Q" 'keda_scaler_active{scaledObject="kafka-fn-kafka", exported_namespace="faas-demo"}'

  echo "-- http-fn (HTTP trigger): request rate through the interceptor:"
  "$Q" 'sum(rate(interceptor_request_count_total{route_name="http-fn"}[5m]))'

  echo "-- http-fn: in-flight requests and cold-start latency:"
  "$Q" 'interceptor_request_concurrency{route_name="http-fn"}'
  "$Q" 'histogram_quantile(0.95, sum(rate(interceptor_request_duration_seconds_bucket{route_name="http-fn"}[5m])) by (le))'

  echo "-- any function: pod-level metrics while pods run (vanish at zero):"
  "$Q" 'kube_pod_labels{label_function_knative_dev_name=~"kafka-fn|http-fn"}'
}

level3() {
  section "LEVEL 3: a selected namespace"

  echo "-- KEDA scaler values in namespace faas-demo:"
  "$Q" 'keda_scaler_metrics_value{exported_namespace="faas-demo"}'

  echo "-- HTTP request rate in namespace faas-demo-2:"
  "$Q" 'sum by (route_name) (rate(interceptor_request_count_total{route_namespace="faas-demo-2"}[5m]))'

  echo "-- Function pods in namespace faas-demo:"
  "$Q" 'kube_pod_labels{namespace="faas-demo", label_boson_dev_function="true"}'
}

case "${1:-all}" in
  1) level1 ;;
  2) level2 ;;
  3) level3 ;;
  *) level1; level2; level3 ;;
esac

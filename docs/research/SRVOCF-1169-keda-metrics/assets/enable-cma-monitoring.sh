#!/usr/bin/env bash
# SRVOCF-1169: wire CMA's ServiceMonitors into the OpenShift cluster-monitoring stack.
#
# Out of the box, CMA 2.19.0-4 creates ServiceMonitors for keda-operator,
# keda-metrics-apiserver and keda-admission-webhooks in openshift-keda, but:
#   1. the namespace lacks the openshift.io/cluster-monitoring=true label the
#      platform Prometheus requires (serviceMonitorNamespaceSelector), and
#   2. the prometheus-k8s service account has no Role in openshift-keda, so
#      service discovery fails with "cannot list services/endpoints/pods".
#
# This script applies both fixes, mirroring what CMO does in the namespaces it
# manages (compare Role prometheus-k8s in openshift-console).
set -euo pipefail

oc label ns openshift-keda openshift.io/cluster-monitoring=true --overwrite

oc apply -f - <<'EOF'
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: prometheus-k8s
  namespace: openshift-keda
rules:
- apiGroups: [""]
  resources: [services, endpoints, pods]
  verbs: [get, list, watch]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: prometheus-k8s
  namespace: openshift-keda
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: prometheus-k8s
subjects:
- kind: ServiceAccount
  name: prometheus-k8s
  namespace: openshift-monitoring
EOF

# CMA does not create a ServiceMonitor for the HTTP add-on's interceptor
# metrics service (port 2223). Add one so its telemetry is scraped too.
oc apply -f - <<'EOF'
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: keda-add-ons-http-interceptor
  namespace: openshift-keda
  labels:
    app.kubernetes.io/name: keda-add-ons-http-interceptor
spec:
  namespaceSelector:
    any: false
  selector:
    matchLabels:
      app.kubernetes.io/name: http-add-on
      app.kubernetes.io/component: interceptor
  endpoints:
  - port: metrics
    interval: 30s
EOF

echo "Done. Ingestion starts on the next Prometheus config reload (within ~2 min)."
echo "Verify with: ./query-prom.sh 'up{namespace=\"openshift-keda\"}'"

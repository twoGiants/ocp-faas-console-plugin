#!/usr/bin/env bash
# SRVOCF-1169: install the Custom Metrics Autoscaler Operator (CMA 2.19.0-4)
# into openshift-keda via OLM, then create the KedaController CR.
# Docs: https://docs.redhat.com/en/documentation/openshift_container_platform/4.22/html/nodes/automatically-scaling-pods-with-the-custom-metrics-autoscaler-operator
set -euo pipefail

oc apply -f - <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: openshift-keda
---
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata:
  name: openshift-keda
  namespace: openshift-keda
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: openshift-custom-metrics-autoscaler-operator
  namespace: openshift-keda
spec:
  channel: stable
  installPlanApproval: Automatic
  name: openshift-custom-metrics-autoscaler-operator
  source: redhat-operators
  sourceNamespace: openshift-marketplace
EOF

echo "Waiting for CSV to install..."
for i in $(seq 1 60); do
  phase=$(oc get csv -n openshift-keda -o jsonpath='{.items[0].status.phase}' 2>/dev/null || true)
  if [ "$phase" = "Succeeded" ]; then break; fi
  sleep 5
done
oc get csv -n openshift-keda

# KedaController CR, defaults per the CMA docs (watch all namespaces)
oc apply -f - <<'EOF'
apiVersion: keda.sh/v1alpha1
kind: KedaController
metadata:
  name: keda
  namespace: openshift-keda
spec:
  watchNamespace: ""
  operator:
    logLevel: info
    logEncoder: console
  metricsServer:
    logLevel: "0"
EOF

echo "Waiting for KedaController CRD to be established..."
oc wait --for=condition=Established crd/kedacontrollers.keda.sh --timeout=120s

echo "Waiting for KedaController operands..."
oc wait --for=condition=Available deployment/keda-operator -n openshift-keda --timeout=300s
oc wait --for=condition=Available deployment/keda-metrics-apiserver -n openshift-keda --timeout=300s
oc get pods -n openshift-keda
